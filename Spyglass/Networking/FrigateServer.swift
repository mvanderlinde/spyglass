import Foundation

/// Where a Frigate server lives. Passwords are kept separately, in the Keychain.
struct FrigateServer: Codable, Equatable, Identifiable, Sendable {
    /// What the user calls it, if anything.
    var name: String?
    var baseURL: URL
    var username: String?
    /// SHA-256 of a certificate the user chose to trust, for self-signed servers.
    var trustedFingerprint: String?

    /// Layouts, alarms and passwords are saved under this too.
    var id: String { baseURL.absoluteString }

    /// Made-up cameras, for screenshots and testing. Released versions don't include them.
    var isDemo: Bool {
        #if DEBUG
        baseURL.scheme == "demo"
        #else
        false
        #endif
    }

    /// Accepts what people actually type: `frigate`, `192.168.1.5:8971`, `https://cams.example.com`.
    ///
    /// Without a scheme, Frigate's defaults apply: HTTP on 5000, HTTPS on 8971.
    static func parseAddress(_ input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        let hasScheme = text.contains("://")
        guard var parts = URLComponents(string: hasScheme ? text : "http://\(text)"),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.isEmpty
        else { return nil }

        parts.scheme = scheme
        if !hasScheme {
            if parts.port == nil { parts.port = 5000 }
            if parts.port == 8971 || parts.port == 443 { parts.scheme = "https" }
        }
        parts.user = nil
        parts.password = nil
        parts.query = nil
        parts.fragment = nil
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        return parts.url
    }

    /// Other spellings to try when a single-word host name can't be found.
    ///
    /// iOS often refuses to look up names like `frigate` even when the router knows them.
    /// Bonjour (`frigate.local`) and a fully qualified name (`frigate.`) both get past that.
    var alternatives: [FrigateServer] {
        guard let host = baseURL.host(), !host.contains("."), !host.contains(":"),
              host != "localhost",
              let parts = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        else { return [] }
        return [".local", "."].compactMap { suffix in
            var parts = parts
            parts.host = host + suffix
            guard let url = parts.url else { return nil }
            var server = self
            server.baseURL = url
            return server
        }
    }

    /// Its name, or else its address.
    var displayName: String {
        if let name, !name.isEmpty { return name }
        return isDemo ? "Demo" : address
    }

    /// Short form for display, such as `frigate:5000`.
    var address: String {
        let host = baseURL.host() ?? baseURL.absoluteString
        return baseURL.port.map { "\(host):\($0)" } ?? host
    }
}
