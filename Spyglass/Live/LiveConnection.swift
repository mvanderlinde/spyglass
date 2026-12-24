import Foundation

/// A camera's live view, delivering frames as they arrive.
struct LiveConnection: Sendable {
    let packets: AsyncThrowingStream<LivePacket, any Error>
    let close: @Sendable () -> Void

    /// Formats the app can play. go2rtc leaves out any track that doesn't match.
    private static let codecs = [
        "avc1.640029", "avc1.64002A", "avc1.640033", "hvc1.1.6.L153.B0", "mp4a.40.2", "mp4a.40.5",
    ]

    private struct Message: Codable {
        let type: String
        let value: String?
    }

    static func open(
        from client: FrigateClient, stream: String
    ) async throws -> LiveConnection {
        if client.server.isDemo {
            // Nothing to close: it ends when nobody is reading.
            return LiveConnection(packets: DemoLive.packets(from: stream), close: {})
        }
        let socket = try await client.liveSocket(for: stream)
        let packets = AsyncThrowingStream<LivePacket, any Error> { continuation in
            let task = Task {
                do {
                    let hello = Message(type: "mse", value: codecs.joined(separator: ","))
                    try await socket.send(.string(
                        String(decoding: JSONEncoder().encode(hello), as: UTF8.self)
                    ))
                    var demuxer = FragmentedMP4Demuxer()
                    var factory = SampleBufferFactory()
                    while !Task.isCancelled {
                        switch try await socket.receive() {
                        case .data(let data):
                            for sample in try demuxer.read(data) {
                                guard let track = demuxer.tracks[sample.trackID] else { continue }
                                continuation.yield(try factory.packet(for: sample, track: track))
                            }
                        case .string(let text):
                            // The message itself can contain the camera's address and password.
                            if try JSONDecoder().decode(Message.self, from: Data(text.utf8))
                                .type == "error" {
                                throw FrigateError.cameraUnavailable
                            }
                        @unknown default:
                            break
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
                socket.cancel(with: .goingAway, reason: nil)
            }
        }
        return LiveConnection(packets: packets) { socket.cancel(with: .goingAway, reason: nil) }
    }
}
