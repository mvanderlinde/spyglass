import Foundation
import Testing
@testable import Spyglass

/// Read-only checks against a real server. Skipped unless one is given:
/// `TEST_RUNNER_SPYGLASS_SERVER=frigate xcodebuild test …`
private let liveHost = ProcessInfo.processInfo.environment["SPYGLASS_SERVER"]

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
