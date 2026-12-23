import Foundation
import Testing
@testable import Spyglass

/// Read-only checks against a real server. Skipped unless one is given:
/// `TEST_RUNNER_SPYGLASS_SERVER=frigate xcodebuild test …`
private let liveHost = ProcessInfo.processInfo.environment["SPYGLASS_SERVER"]

/// A server with a login, such as `https://user:password@frigate:8971`.
private let secureServer = ProcessInfo.processInfo.environment["SPYGLASS_SECURE_SERVER"]

/// A camera that may be sent silence, to check talking.
private let talkCamera = ProcessInfo.processInfo.environment["SPYGLASS_TALK_CAMERA"]

/// These share one server and network, so they take turns.
@Suite(.serialized) struct ServerTests {}

extension ServerTests {
/// AVPlayer makes its own connections, so logins and certificates need checking separately.
@MainActor @Suite(.enabled(if: secureServer != nil))
struct SecureServerTests {
    @Test func playsRecordingsAfterTrustAndLogin() async throws {
        let address = try #require(secureServer)
        let parts = try #require(URLComponents(string: address))
        let url = try #require(FrigateServer.parseAddress(address))
        var server = FrigateServer(baseURL: url, username: parts.user)
        do {
            _ = try await FrigateClient.connect(to: server, password: parts.password)
        } catch FrigateError.untrustedCertificate(let fingerprint) {
            server.trustedFingerprint = fingerprint
        }
        let client = try await FrigateClient.connect(to: server, password: parts.password)
        let camera = try #require(try await client.cameras().first)
        let playback = Playback(
            camera: camera, client: client, at: Playback.now - 3600, isMuted: true
        )
        defer { playback.end() }
        let start = playback.position
        let deadline = ContinuousClock.now + .seconds(20)
        while playback.position < start + 3, .now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(playback.status == .ready)
        #expect(playback.position >= start + 3)
    }
}

@Suite(.enabled(if: liveHost != nil))
struct LiveServerTests {
    private func connect(
        _ address: String, trusting fingerprint: String? = nil
    ) async throws -> FrigateClient {
        let url = try #require(FrigateServer.parseAddress(address))
        return try await FrigateClient.connect(
            to: FrigateServer(baseURL: url, trustedFingerprint: fingerprint), password: nil
        )
    }

    @Test func loadsCamerasAndSnapshots() async throws {
        let client = try await connect(#require(liveHost))
        #expect(try await !client.version().isEmpty)
        let cameras = try await client.cameras()
        #expect(!cameras.isEmpty)
        for camera in cameras {
            #expect(!camera.liveStreams.isEmpty, "\(camera.id) has no live stream")
            #expect(try await client.snapshot(of: camera, height: 360).data.count > 1000)
        }
    }

    @Test func streamsLiveVideoAndAudio() async throws {
        let client = try await connect(#require(liveHost))
        let camera = try #require(try await client.cameras().first)
        let stream = try #require(camera.liveStreams.first)
        var video: [LivePacket] = [], audioCount = 0
        let connection = try await LiveConnection.open(from: client, stream: stream)
        for try await packet in connection.packets {
            if packet.isVideo { video.append(packet) } else { audioCount += 1 }
            if video.count >= 60 { break }
        }
        #expect(video.first?.isKeyframe == true)
        #expect(audioCount > 0)
        #expect(zip(video, video.dropFirst()).allSatisfy { $0.time < $1.time })
    }

    /// Sends a second of silence to a camera's speaker, and checks live video carries on.
    /// Only runs for a camera named in `TEST_RUNNER_SPYGLASS_TALK_CAMERA`.
    @Test(.enabled(if: talkCamera != nil))
    func sendsSilenceToASpeaker() async throws {
        let client = try await connect(#require(liveHost))
        let camera = try #require(try await client.cameras().first { $0.id == talkCamera })
        let stream = try #require(camera.liveStreams.first)
        let live = try await LiveConnection.open(from: client, stream: stream)
        defer { live.close() }
        var packets = live.packets.makeAsyncIterator()
        _ = try await packets.next()
        #expect(try await client.canTalk(through: stream))

        let host = try #require(client.server.baseURL.host())
        let talk = try await TalkConnection.open(host: host, stream: stream)
        let format = try #require(await talk.format)
        for _ in 0 ..< 50 {
            try await talk.send([Int16](repeating: 0, count: format.samplesPerPacket))
            try await Task.sleep(for: .milliseconds(20))
        }
        await talk.finish()

        let end = ContinuousClock.now + .seconds(4)
        var last = ContinuousClock.now, longest = Duration.zero
        while .now < end, try await packets.next() != nil {
            longest = max(longest, .now - last)
            last = .now
        }
        #expect(.now >= end, "Live video ended")
        #expect(longest < .seconds(2))
    }

    @MainActor
    private func waitUntil(
        _ limit: Duration = .seconds(20), _ condition: () -> Bool
    ) async throws -> Bool {
        let deadline = ContinuousClock.now + limit
        while !condition() {
            if .now > deadline { return false }
            try await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    @MainActor @Test func playsAndScrubsRecordings() async throws {
        let client = try await connect(#require(liveHost))
        let camera = try #require(try await client.cameras().first)
        #expect(try await !client.recordedDays(for: camera).isEmpty)

        // Just before an hour ends, to check it carries on into the next one.
        let hour = Double(RecordedHour.index(of: Playback.now) - 1) * 3600
        let playback = Playback(camera: camera, client: client, at: hour - 6, isMuted: true)
        defer { playback.end() }
        #expect(try await waitUntil { playback.status == .ready }, "\(playback.status)")
        #expect(abs(playback.position - (hour - 6)) < 4)
        #expect(try await waitUntil { playback.position > hour + 3 }, "Stuck at \(playback.position - hour)")
        #expect(playback.position < hour + 15)

        for time in [hour - 1800, Playback.now - 90] {
            playback.scrub(to: time)
            #expect(try await waitUntil { playback.preview != nil }, "No preview")
            playback.seek(to: time)
            #expect(try await waitUntil { playback.status == .ready }, "\(playback.status)")
            #expect(playback.preview == nil)
        }
        #expect(playback.store.hours.values.contains { $0.activity.contains { $0 != nil } })
    }

    /// Port 8971: refuse the unknown certificate, then accept it once pinned and ask for a login.
    @Test func securePortAsksForTrustThenLogin() async throws {
        let address = try #require(liveHost) + ":8971"
        do {
            _ = try await connect(address)
            Issue.record("Expected the server to refuse")
        } catch FrigateError.untrustedCertificate(let fingerprint) {
            await #expect(throws: FrigateError.loginRequired) {
                _ = try await connect(address, trusting: fingerprint)
            }
        } catch FrigateError.loginRequired {
            // The certificate is already trusted by the system.
        }
    }
}
}
