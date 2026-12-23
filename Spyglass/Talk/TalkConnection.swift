import Foundation
import Network

/// Sends speech to a camera's speaker.
///
/// Frigate's go2rtc passes sound back to a camera over WebRTC or RTSP. RTSP is by far the
/// simpler of the two, and works on the port Frigate already uses to share its streams.
actor TalkConnection {
    static let defaultPort: UInt16 = 8554

    private let connection: NWConnection
    private let url: String
    private var sequence = 0
    private var session: String?
    private var received = Data()
    private var packetizer: VoicePacketizer?
    private var unsent = 0
    private var failure: NWError?

    private static let timeout = Duration.seconds(6)

    static func open(
        host: String, port: UInt16 = defaultPort, stream: String
    ) async throws -> TalkConnection {
        guard let port = NWEndpoint.Port(rawValue: port) else { throw FrigateError.talkPortClosed }
        let talk = TalkConnection(host: host, port: port, stream: stream)
        do {
            try await talk.start()
            return talk
        } catch {
            await talk.cancel()
            throw error
        }
    }

    private init(host: String, port: NWEndpoint.Port, stream: String) {
        let options = NWProtocolTCP.Options()
        options.noDelay = true
        connection = NWConnection(
            host: .init(host), port: port, using: NWParameters(tls: nil, tcp: options)
        )
        let name = stream.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? stream
        let address = host.contains(":") ? "[\(host)]" : host
        url = "rtsp://\(address):\(port)/\(name)"
    }

    var format: VoiceFormat? { packetizer?.format }

    /// Sends speech, dropping it if the network has fallen too far behind to be worth hearing.
    func send(_ samples: [Int16]) throws {
        if failure != nil { throw FrigateError.connectionLost }
        for packet in packetizer?.add(samples) ?? [] where unsent < 50 {
            unsent += 1
            connection.send(content: packet, completion: .contentProcessed { [weak self] error in
                Task { await self?.sent(error) }
            })
        }
    }

    /// Closes once everything already said has gone.
    func finish() {
        let connection = connection
        connection.send(
            content: nil, contentContext: .finalMessage, isComplete: true,
            completion: .contentProcessed { _ in connection.cancel() }
        )
        // In case the network is gone and that never happens.
        Task {
            try? await Task.sleep(for: .seconds(2))
            connection.cancel()
        }
    }

    private func cancel() { connection.cancel() }

    private func sent(_ error: NWError?) {
        unsent -= 1
        if let error { failure = error }
    }

    // MARK: - Setting up

    private func start() async throws {
        let connection = connection
        let timer = Task {
            try await Task.sleep(for: Self.timeout)
            connection.cancel()
        }
        defer { timer.cancel() }
        try await withTaskCancellationHandler {
            do {
                try await connect()
            } catch {
                try Task.checkCancellation()
                throw FrigateError.talkPortClosed
            }
            do {
                try await setUp()
            } catch let error as FrigateError {
                throw error
            } catch {
                try Task.checkCancellation()
                throw FrigateError.connectionLost
            }
        } onCancel: {
            connection.cancel()
        }
        try Task.checkCancellation()
    }

    private func connect() async throws {
        let connection = connection
        defer { connection.stateUpdateHandler = nil }
        let states = AsyncStream<NWConnection.State> { continuation in
            connection.stateUpdateHandler = { continuation.yield($0) }
        }
        connection.start(queue: .global(qos: .userInitiated))
        for await state in states {
            switch state {
            case .ready: return
            // Waiting means it would retry by itself, but someone is holding a button down.
            case .waiting(let error), .failed(let error): throw error
            case .cancelled: throw CancellationError()
            default: continue
            }
        }
        throw CancellationError()
    }

    private func setUp() async throws {
        // go2rtc won't take sound without also offering some, but what isn't set up isn't sent.
        let stream = url + "?video&audio&backchannel=1"
        let description = try await request(
            "DESCRIBE", stream, headers: ["Accept: application/sdp"]
        )
        let track = try TalkTrack(sdp: String(decoding: description.body, as: UTF8.self))
        let setup = try await request(
            "SETUP", track.address(in: url),
            headers: ["Transport: RTP/AVP/TCP;unicast;interleaved=\(track.channel)-\(track.channel + 1)"]
        )
        let channel = setup.headers["transport"].flatMap(Self.channel) ?? track.channel
        _ = try await request("PLAY", stream)
        packetizer = VoicePacketizer(format: track.format, channel: channel)
    }

    /// The server has the last word on which channel to use.
    private static func channel(in transport: String) -> UInt8? {
        transport.split(separator: ";")
            .first { $0.hasPrefix("interleaved=") }?
            .dropFirst("interleaved=".count)
            .split(separator: "-").first
            .flatMap { UInt8($0) }
    }

    private struct Response {
        var headers: [String: String] = [:]
        var body = Data()
    }

    private func request(
        _ method: String, _ address: String, headers: [String] = []
    ) async throws -> Response {
        sequence += 1
        var lines = ["\(method) \(address) RTSP/1.0", "CSeq: \(sequence)", "User-Agent: Spyglass"]
        if let session { lines.append("Session: \(session)") }
        lines += headers
        try await write(Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8))

        let blank = Data("\r\n\r\n".utf8)
        while received.range(of: blank) == nil { try await readMore() }
        guard let end = received.range(of: blank) else { throw FrigateError.connectionLost }
        let head = String(decoding: received[..<end.lowerBound], as: UTF8.self)
            .components(separatedBy: "\r\n")
        received = Data(received[end.upperBound...])

        var response = Response()
        for line in head.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            response.headers[parts[0].lowercased()] = parts[1].trimmingCharacters(in: .whitespaces)
        }
        let length = response.headers["content-length"].flatMap { Int($0) } ?? 0
        guard (0 ... 1 << 20).contains(length) else { throw FrigateError.cannotTalk }
        while received.count < length { try await readMore() }
        response.body = Data(received.prefix(length))
        received = Data(received.dropFirst(length))

        let status = head[0].split(separator: " ").dropFirst().first
        switch status {
        case "200": break
        case "401": throw FrigateError.talkNeedsLogin
        default: throw FrigateError.cannotTalk
        }
        if let id = response.headers["session"]?.split(separator: ";").first { session = String(id) }
        return response
    }

    private func write(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            })
        }
    }

    private func readMore() async throws {
        let data = try await withCheckedThrowingContinuation {
            (done: CheckedContinuation<Data, any Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, _, error in
                if let data, !data.isEmpty {
                    done.resume(returning: data)
                } else {
                    done.resume(throwing: error ?? NWError.posix(.ECONNRESET))
                }
            }
        }
        received += data
        // Nothing sensible is this long.
        guard received.count < 2 << 20 else { throw FrigateError.cannotTalk }
    }
}

/// The part of a stream's description that says how to send it sound.
struct TalkTrack: Equatable {
    let format: VoiceFormat
    let control: String
    let channel: UInt8

    init(sdp: String) throws {
        let sections = sdp.replacingOccurrences(of: "\r", with: "")
            .components(separatedBy: "\nm=").dropFirst()
        for (index, section) in sections.enumerated() {
            let lines = section.components(separatedBy: "\n")
            // "Send only" is from the point of view of whoever is connecting.
            guard lines[0].hasPrefix("audio "), lines.contains("a=sendonly") else { continue }
            func value(_ name: String) -> String? {
                lines.first { $0.hasPrefix("a=\(name):") }.map { String($0.dropFirst(name.count + 3)) }
            }
            guard let type = lines[0].split(separator: " ").last.flatMap({ UInt8($0) }), type < 128,
                  let map = value("rtpmap")?.split(separator: " ").last?.split(separator: "/"),
                  map.count >= 2, map.count == 2 || map[2] == "1",
                  let coding = VoiceFormat.Coding(rawValue: map[0].uppercased()),
                  let rate = Int(map[1]), (8000 ... 48000).contains(rate),
                  let control = value("control")
            else { continue }
            format = VoiceFormat(coding: coding, sampleRate: rate, payloadType: type)
            self.control = control
            channel = UInt8(clamping: index * 2)
            return
        }
        throw FrigateError.cannotTalk
    }

    func address(in stream: String) -> String {
        control.hasPrefix("rtsp://") ? control : "\(stream)/\(control)"
    }
}
