import AVFoundation
import Foundation
import Network
import Testing
@testable import Spyglass

private let description = """
v=0\r
s=go2rtc/1.9.14\r
m=video 0 RTP/AVP 96\r
a=rtpmap:96 H264/90000\r
a=recvonly\r
a=control:trackID=0\r
m=audio 0 RTP/AVP 97\r
a=rtpmap:97 MPEG4-GENERIC/16000\r
a=recvonly\r
a=control:trackID=1\r
m=audio 0 RTP/AVP 0\r
a=rtpmap:0 PCMU/8000\r
a=sendonly\r
a=control:trackID=2\r

"""

struct TalkFormatTests {
    /// Reference values from the G.711 standard.
    @Test func encodesSpeech() {
        #expect([0, 1000, -1000, 32767, -32768].map { VoiceFormat.muLaw($0) } == [0xFF, 0xCE, 0x4E, 0x80, 0x00])
        #expect([0, 1000, -1000, 32767, -32768].map { VoiceFormat.aLaw($0) } == [0xD5, 0xFA, 0x7A, 0xAA, 0x2A])
        let wide = VoiceFormat(coding: .l16, sampleRate: 16000, payloadType: 96)
        #expect(wide.encode([258, -2]) == Data([1, 2, 0xFF, 0xFE]))
    }

    @Test func numbersPacketsAndKeepsLeftovers() {
        let format = VoiceFormat(coding: .pcmu, sampleRate: 8000, payloadType: 0)
        var packetizer = VoicePacketizer(format: format, channel: 4)
        #expect(packetizer.add([Int16](repeating: 0, count: 100)).isEmpty)
        let packets = packetizer.add([Int16](repeating: 0, count: 300)).map { [UInt8]($0) }
        #expect(packets.count == 2)
        #expect(packets.allSatisfy { $0.count == 4 + 12 + 160 && $0[0] == 0x24 && $0[1] == 4 })
        #expect(packets[0][2...5] == [0, 172, 0x80, 0x80])
        func number(_ bytes: ArraySlice<UInt8>) -> UInt32 { bytes.reduce(0) { $0 << 8 | UInt32($1) } }
        #expect(UInt16(number(packets[1][6...7])) == UInt16(number(packets[0][6...7])) &+ 1)
        #expect(number(packets[1][8...11]) == number(packets[0][8...11]) &+ 160)
        #expect(packets[0][12...15] == packets[1][12...15])
        #expect(packetizer.add([Int16](repeating: 0, count: 80)).count == 1)
    }

    @Test func findsWhereToSendSound() throws {
        let track = try TalkTrack(sdp: description)
        #expect(track.format == VoiceFormat(coding: .pcmu, sampleRate: 8000, payloadType: 0))
        #expect(track.address(in: "rtsp://home:8554/yard") == "rtsp://home:8554/yard/trackID=2")
        #expect(track.channel == 4)
        #expect(throws: FrigateError.cannotTalk) {
            try TalkTrack(sdp: description.replacingOccurrences(of: "a=sendonly", with: "a=recvonly"))
        }
        #expect(throws: FrigateError.cannotTalk) {
            try TalkTrack(sdp: description.replacingOccurrences(of: "PCMU/8000", with: "OPUS/48000/2"))
        }
    }

    @Test func knowsWhichCamerasHaveSpeakers() throws {
        func accepts(_ json: String) throws -> Bool {
            try JSONDecoder().decode(StreamStatus.self, from: Data(json.utf8)).acceptsSpeech
        }
        #expect(try accepts(#"{"producers":[{"medias":["audio, sendonly, PCMU/8000, OPUS/48000/2"]}]}"#))
        #expect(try !accepts(#"{"producers":[{"medias":["audio, recvonly, PCMU/8000"]}]}"#))
        #expect(try !accepts(#"{"producers":[{"url":"rtsp://camera"}],"consumers":null}"#))
        #expect(try !accepts(#"{"producers":null}"#))
    }

    @Test func convertsMicrophoneSound() throws {
        let input = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
        let output = try #require(AVAudioFormat(
            commonFormat: .pcmFormatInt16, sampleRate: 8000, channels: 1, interleaved: true
        ))
        let converter = try #require(AVAudioConverter(from: input, to: output))
        var samples: [Int16] = []
        for block in 0 ..< 47 {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: input, frameCapacity: 1024))
            buffer.frameLength = 1024
            for i in 0 ..< 1024 {
                buffer.floatChannelData![0][i] = 0.5 * sin(Float(block * 1024 + i) * 2 * .pi * 440 / 48000)
            }
            samples += Microphone.convert(buffer, with: converter)
        }
        #expect(abs(samples.count - 8021) < 100)
        // Joined smoothly, a 440 Hz tone crosses zero 880 times a second and never clicks.
        let crossings = zip(samples, samples.dropFirst()).count { ($0 < 0) != ($1 < 0) }
        #expect(abs(crossings - 880) < 15)
        let steps = zip(samples.dropFirst(200), samples.dropFirst(201)).map { abs(Int($0) - Int($1)) }
        #expect(steps.max() ?? .max < 6200)
        #expect((15000 ... 17500).contains(samples.max() ?? 0))
    }
}

@MainActor @Suite(.serialized)
struct TalkTests {
    private func makeTalk(_ server: SpeakerServer, _ voice: FakeVoice) async throws -> (Talk, LivePlayer) {
        let port = try await server.port()
        let camera = Camera(
            id: "yard", displayName: "Yard", aspectRatio: 1, liveStreams: ["yard"], wallStream: nil
        )
        let url = try #require(URL(string: "http://127.0.0.1:1"))
        let client = FrigateClient(server: FrigateServer(baseURL: url), password: nil)
        let player = LivePlayer(camera: camera, stream: "yard", client: client)
        return (Talk(player: player, client: client, port: port) { voice }, player)
    }

    private func wait(_ seconds: Double = 5, until done: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !done(), .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(done())
    }

    @Test func talksOnlyWhileHeld() async throws {
        let server = try SpeakerServer(), voice = FakeVoice()
        defer { server.close() }
        let (talk, player) = try await makeTalk(server, voice)
        talk.begin()
        #expect(player.isTalking)
        try await wait { talk.state == .talking }
        #expect(voice.rate == 8000)
        try await Task.sleep(for: .milliseconds(500))
        talk.end()
        try await wait { talk.state == .idle }
        #expect(!player.isTalking)
        #expect(!voice.isRunning)
        #expect(talk.notice == nil)
        try await wait { server.isFinished }
        #expect(server.requests.map { $0.prefix { $0 != " " } } == ["DESCRIBE", "SETUP", "PLAY"])
        #expect(server.requests[0].contains("/yard?video&audio&backchannel=1 "))
        #expect(server.requests[1].contains("/yard/trackID=2 "))
        // Everything that was said arrives, in whole packets on the channel the server chose.
        #expect(server.sound.count > 20 * 176)
        #expect(server.sound.count.isMultiple(of: 176))
        #expect(server.sound.prefix(4) == Data([0x24, 4, 0, 172]))
    }

    @Test func demoUsesTheMicrophoneButSendsNothing() async throws {
        let voice = FakeVoice(), camera = DemoServer.cameras[0]
        let client = FrigateClient(server: DemoServer.server, password: nil)
        let player = LivePlayer(camera: camera, stream: camera.id, client: client)
        let talk = Talk(player: player, client: client) { voice }
        await talk.checkAvailability()
        #expect(talk.isAvailable)
        talk.begin()
        try await wait { talk.state == .talking }
        try await Task.sleep(for: .milliseconds(500))
        talk.end()
        try await wait { talk.state == .idle }
        #expect(!voice.isRunning)
        #expect(talk.notice == "In the demo, nobody hears you")
    }

    @Test func quickTapExplainsAndSendsNothing() async throws {
        let server = try SpeakerServer(), voice = FakeVoice()
        defer { server.close() }
        let (talk, player) = try await makeTalk(server, voice)
        talk.begin()
        talk.end()
        try await wait { talk.state == .idle }
        #expect(talk.notice == "Hold the button to talk")
        #expect(!player.isTalking)
        #expect(server.sound.isEmpty)
        // And it can be used again straight away.
        talk.begin()
        try await wait { talk.state == .talking }
        talk.stop()
        try await wait { talk.state == .idle }
        #expect(!voice.isRunning)
    }

    @Test func saysWhenItCannotTalk() async throws {
        let refusing = try SpeakerServer(status: "404 Not Found"), voice = FakeVoice()
        defer { refusing.close() }
        let (talk, player) = try await makeTalk(refusing, voice)
        talk.begin()
        try await wait { talk.state == .idle }
        #expect(talk.notice == FrigateError.cannotTalk.localizedDescription)
        #expect(!player.isTalking)
        #expect(voice.rate == nil)

        await #expect(throws: FrigateError.talkPortClosed) {
            _ = try await TalkConnection.open(host: "127.0.0.1", port: 1, stream: "yard")
        }
    }

    @Test func noticesLostServerAndMicrophone() async throws {
        let server = try SpeakerServer(), voice = FakeVoice()
        let (talk, _) = try await makeTalk(server, voice)
        talk.begin()
        try await wait { talk.state == .talking }
        voice.isSilent = true
        try await wait { talk.state == .idle }
        #expect(talk.notice == FrigateError.microphoneFailed.localizedDescription)

        voice.isSilent = false
        talk.begin()
        try await wait { talk.state == .talking }
        server.close()
        try await wait { talk.state == .idle }
        #expect(talk.notice == FrigateError.connectionLost.localizedDescription)
        #expect(!voice.isRunning)
    }
}

/// Makes 20 ms of sound every 20 ms.
@MainActor
private final class FakeVoice: VoiceSource {
    private(set) var rate: Int?
    var isSilent = false
    private var task: Task<Void, Never>?
    private var continuation: AsyncStream<[Int16]>.Continuation?
    var isRunning: Bool { continuation != nil }

    func start(sampleRate: Int) throws -> AsyncStream<[Int16]> {
        rate = sampleRate
        let (stream, continuation) = AsyncStream<[Int16]>.makeStream()
        self.continuation = continuation
        task = Task { [weak self] in
            while !Task.isCancelled, let self {
                if !isSilent { continuation.yield([Int16](repeating: 500, count: sampleRate / 50)) }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        return stream
    }

    func stop() {
        task?.cancel()
        continuation?.finish()
        continuation = nil
    }
}

/// Answers the way go2rtc does, and keeps what it's sent.
private final class SpeakerServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "speaker")
    private let listener: NWListener
    private let status: String
    private var connections: [NWConnection] = []
    private var state = (requests: [String](), sound: Data(), isFinished: false)

    init(status: String = "200 OK") throws {
        self.status = status
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connections.append(connection)
            connection.start(queue: queue)
            read(connection, Data(), isPlaying: false)
        }
        listener.start(queue: queue)
    }

    var requests: [String] { queue.sync { state.requests } }
    var sound: Data { queue.sync { state.sound } }
    var isFinished: Bool { queue.sync { state.isFinished } }

    func port() async throws -> UInt16 {
        for _ in 0 ..< 200 {
            if let port = listener.port?.rawValue, port != 0 { return port }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw CancellationError()
    }

    func close() {
        listener.cancel()
        queue.sync { connections.forEach { $0.forceCancel() } }
    }

    private func read(_ connection: NWConnection, _ earlier: Data, isPlaying: Bool) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = earlier + (data ?? Data()), isPlaying = isPlaying
            while !isPlaying, let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let request = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
                buffer = Data(buffer[end.upperBound...])
                state.requests.append(request)
                isPlaying = request.hasPrefix("PLAY")
                answer(request, on: connection)
            }
            if isPlaying {
                state.sound += buffer
                buffer = Data()
            }
            if isComplete || error != nil {
                state.isFinished = true
            } else {
                read(connection, buffer, isPlaying: isPlaying)
            }
        }
    }

    private func answer(_ request: String, on connection: NWConnection) {
        var reply = "RTSP/1.0 \(status)\r\nCSeq: \(state.requests.count)\r\n"
        if request.hasPrefix("SETUP") {
            reply += "Session: abc;timeout=60\r\nTransport: RTP/AVP/TCP;unicast;interleaved=4-5\r\n"
        }
        let body = request.hasPrefix("DESCRIBE") && status == "200 OK" ? description : ""
        if !body.isEmpty { reply += "Content-Length: \(body.utf8.count)\r\n" }
        connection.send(content: Data((reply + "\r\n" + body).utf8), completion: .idempotent)
    }
}
