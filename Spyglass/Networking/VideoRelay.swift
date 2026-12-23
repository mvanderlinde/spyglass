import Foundation
import Network

/// Hands recordings to AVPlayer over a connection that never leaves the device.
///
/// AVPlayer makes its own requests, and refuses a self-signed certificate even after the
/// user has approved it. This fetches through the app's own trusted connection instead.
actor VideoRelay {
    private let fetch: @Sendable (String) async throws -> Data
    private var listener: NWListener?
    /// Other apps can reach this too, so requests have to know a secret.
    private let secret = UUID().uuidString
    private let queue = DispatchQueue(label: "ca.brightharbour.spyglass.relay")

    init(fetch: @escaping @Sendable (String) async throws -> Data) {
        self.fetch = fetch
    }

    deinit { listener?.cancel() }

    /// Where to send requests. Starts listening again if iOS closed it in the background.
    func baseURL() async throws -> URL {
        if let listener, case .ready = listener.state, let url = url(for: listener) { return url }
        listener?.cancel()

        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { [weak self, queue] connection in
            connection.start(queue: queue)
            Task {
                await self?.answer(connection)
                connection.cancel()
            }
        }
        let states = AsyncStream<NWListener.State> { continuation in
            listener.stateUpdateHandler = { continuation.yield($0) }
        }
        listener.start(queue: queue)
        for await state in states {
            switch state {
            case .ready:
                if let url = url(for: listener) { return url }
            case .failed, .cancelled:
                throw FrigateError.recordingUnavailable
            default:
                continue
            }
        }
        throw FrigateError.recordingUnavailable
    }

    private func url(for listener: NWListener) -> URL? {
        listener.port.flatMap { URL(string: "http://127.0.0.1:\($0.rawValue)/\(secret)") }
    }

    private func answer(_ connection: NWConnection) async {
        guard let path = await Self.requestedPath(on: connection),
              let file = Self.file(in: path, secret: secret)
        else { return await Self.send("404 Not Found", Data(), type: "text/plain", on: connection) }
        do {
            let type = file.hasSuffix(".m3u8") ? "application/vnd.apple.mpegurl" : "video/mp4"
            await Self.send("200 OK", try await fetch(file), type: type, on: connection)
        } catch {
            await Self.send("502 Bad Gateway", Data(), type: "text/plain", on: connection)
        }
    }

    /// Only recordings can be fetched this way, and only by someone with the secret.
    static func file(in path: String, secret: String) -> String? {
        let prefix = "/\(secret)/"
        guard path.hasPrefix(prefix), !path.contains(".."),
              let file = String(path.dropFirst(prefix.count)).removingPercentEncoding,
              file.hasPrefix("vod/"), !file.contains("..")
        else { return nil }
        return file
    }

    private static func requestedPath(on connection: NWConnection) async -> String? {
        var request = Data()
        while request.count < 16384 {
            let chunk: Data? = await withCheckedContinuation { continuation in
                connection.receive(
                    minimumIncompleteLength: 1, maximumLength: 16384
                ) { data, _, _, _ in continuation.resume(returning: data) }
            }
            guard let chunk else { return nil }
            request.append(chunk)
            guard request.range(of: Data("\r\n\r\n".utf8)) != nil else { continue }
            let line = String(decoding: request, as: UTF8.self).prefix { !$0.isNewline }
            let parts = line.split(separator: " ")
            return parts.count == 3 && parts[0] == "GET" ? String(parts[1]) : nil
        }
        return nil
    }

    private static func send(
        _ status: String, _ body: Data, type: String, on connection: NWConnection
    ) async {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\n"
            + "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        await withCheckedContinuation { continuation in
            connection.send(
                content: Data(header.utf8) + body, isComplete: true,
                completion: .contentProcessed { _ in continuation.resume() }
            )
        }
    }
}
