import Foundation
import Observation

@MainActor @Observable
final class AppModel {
    /// Nil until a server has been set up.
    private(set) var client: FrigateClient?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let passwords: PasswordStore
    private static let serverKey = "server"

    init(defaults: UserDefaults = .standard, passwords: PasswordStore = PasswordStore()) {
        self.defaults = defaults
        self.passwords = passwords
        if let data = defaults.data(forKey: Self.serverKey),
           let server = try? JSONDecoder().decode(FrigateServer.self, from: data) {
            client = FrigateClient(
                server: server,
                password: passwords.password(for: Self.account(server))
            )
        }
    }

    /// Checks the server answers as Frigate, then remembers it.
    func connect(to server: FrigateServer, password: String?) async throws {
        let candidate = FrigateClient(server: server, password: password)
        _ = try await candidate.version()
        _ = try await candidate.cameras()

        try passwords.set(password, for: Self.account(server))
        defaults.set(try JSONEncoder().encode(server), forKey: Self.serverKey)
        client = candidate
    }

    func disconnect() {
        if let server = client?.server {
            try? passwords.set(nil, for: Self.account(server))
        }
        defaults.removeObject(forKey: Self.serverKey)
        client = nil
    }

    private static func account(_ server: FrigateServer) -> String {
        server.baseURL.absoluteString
    }
}
