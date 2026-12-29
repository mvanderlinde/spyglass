import Foundation
import Observation

@MainActor @Observable
final class AppModel {
    /// The server being shown. Nil until one has been set up.
    private(set) var client: FrigateClient?
    /// Every saved server, including the one being shown.
    private(set) var servers: [FrigateServer]

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let passwords: PasswordStore
    /// The server being shown. Before 1.1 this was the only one saved.
    private static let currentKey = "server"
    private static let listKey = "servers"

    init(defaults: UserDefaults = .standard, passwords: PasswordStore = PasswordStore()) {
        self.defaults = defaults
        self.passwords = passwords
        func load<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
            defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
        }
        func isUsable(_ server: FrigateServer) -> Bool {
            server.isDemo || server.baseURL.scheme?.hasPrefix("http") == true
        }
        servers = (load([FrigateServer].self, Self.listKey) ?? []).filter(isUsable)
        let current = load(FrigateServer.self, Self.currentKey).flatMap { isUsable($0) ? $0 : nil }
        if let current, !servers.contains(where: { $0.id == current.id }) {
            servers.insert(current, at: 0)
        }
        if let current = current ?? servers.first { show(current) }
    }

    func password(for server: FrigateServer) -> String? { passwords.password(for: server.id) }

    /// Checks the server answers as Frigate, then saves and shows it. Give the server it
    /// replaces when changing a connection, so that its layouts and alarms are kept.
    func connect(
        to server: FrigateServer, password: String?, replacing old: FrigateServer? = nil
    ) async throws {
        let found = try await FrigateClient.connect(to: server, password: password).server
        try save(found, password: password, replacing: old)
    }

    func save(_ server: FrigateServer, password: String?, replacing old: FrigateServer? = nil) throws {
        try passwords.set(password, for: server.id)
        var server = server
        let existing = servers.firstIndex { $0.id == server.id }
        if let old, old.id != server.id, let index = servers.firstIndex(where: { $0.id == old.id }) {
            try? passwords.set(nil, for: old.id)
            if existing == nil {
                WallLayouts.copy(from: old, to: server, in: defaults)
                AlarmSettings.copyAll(from: old, to: server, in: defaults)
                servers[index] = server
            } else {
                // The new address was saved already, with layouts and alarms of its own.
                servers.removeAll { $0.id == server.id }
                servers[servers.firstIndex { $0.id == old.id }!] = server
            }
        } else if let existing {
            if old == nil, server.name == nil { server.name = servers[existing].name }
            servers[existing] = server
        } else {
            servers.append(server)
        }
        show(server)
    }

    /// Works while the server can't be reached, unlike changing its connection.
    func rename(_ server: FrigateServer, to name: String?) {
        guard let index = servers.firstIndex(where: { $0.id == server.id }) else { return }
        servers[index].name = name
        show(servers[index])
    }

    /// Doesn't check it can be reached. The camera screen says so if it can't.
    func show(_ server: FrigateServer) {
        client = FrigateClient(server: server, password: password(for: server))
        store()
    }

    #if DEBUG
    /// Shows made-up cameras until the user leaves them.
    func startDemo() { try? save(DemoServer.server, password: nil) }
    #endif

    /// Forgets the server being shown, and goes to another if there is one.
    func removeCurrent() {
        guard let current = client?.server else { return }
        try? passwords.set(nil, for: current.id)
        servers.removeAll { $0.id == current.id }
        if let next = servers.first {
            show(next)
        } else {
            client = nil
            store()
        }
    }

    private func store() {
        defaults.set(try? JSONEncoder().encode(servers), forKey: Self.listKey)
        if let server = client?.server {
            defaults.set(try? JSONEncoder().encode(server), forKey: Self.currentKey)
        } else {
            defaults.removeObject(forKey: Self.currentKey)
        }
    }
}
