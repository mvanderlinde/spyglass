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
           let server = try? JSONDecoder().decode(FrigateServer.self, from: data),
           server.isDemo || server.baseURL.scheme?.hasPrefix("http") == true {
            client = FrigateClient(
                server: server,
                password: passwords.password(for: Self.account(server))
            )
        }
    }

    /// The password saved for the current server.
    var savedPassword: String? {
        client.flatMap { passwords.password(for: Self.account($0.server)) }
    }

    /// Checks the server answers as Frigate, then remembers it. If there was one already,
    /// this is a change to it, so its layouts and alarms are kept.
    func connect(to server: FrigateServer, password: String?) async throws {
        let candidate = try await FrigateClient.connect(to: server, password: password)
        let server = candidate.server

        try passwords.set(password, for: Self.account(server))
        if let old = client?.server {
            if Self.account(old) != Self.account(server) {
                try? passwords.set(nil, for: Self.account(old))
            }
            WallLayouts.copy(from: old, to: server, in: defaults)
            AlarmSettings.copyAll(from: old, to: server, in: defaults)
        }
        defaults.set(try JSONEncoder().encode(server), forKey: Self.serverKey)
        client = candidate
    }

    #if DEBUG
    /// Shows made-up cameras until the user disconnects.
    func startDemo() {
        client = FrigateClient(server: DemoServer.server, password: nil)
        defaults.set(try? JSONEncoder().encode(DemoServer.server), forKey: Self.serverKey)
    }
    #endif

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
