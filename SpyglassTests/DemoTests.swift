import AVFoundation
import Foundation
import Testing
import UIKit
@testable import Spyglass

@Suite(.serialized) @MainActor
struct DemoTests {
    private let client = FrigateClient(server: DemoServer.server, password: nil)

    @Test func startsRemembersAndLeaves() throws {
        let defaults = try #require(UserDefaults(suiteName: "spyglass.tests.\(UUID().uuidString)"))
        let model = AppModel(defaults: defaults)
        model.startDemo()
        #expect(model.client?.server.isDemo == true)
        #expect(model.client?.server.displayName == "Demo")
        #expect(AppModel(defaults: defaults).client?.server == DemoServer.server)
        model.removeCurrent()
        #expect(AppModel(defaults: defaults).client == nil)
    }

    @Test func camerasHavePicturesAndLoopCleanly() async throws {
        let cameras = try await client.cameras()
        #expect(cameras.map(\.displayName) == ["Front Door", "Driveway", "Garden", "Nursery"])
        for camera in cameras {
            let image = try #require(UIImage(data: try await client.snapshot(of: camera, height: 360).data))
            #expect(image.size == CGSize(width: 640, height: 360))
            let packets = try await DemoLive.load(camera.id)
            let video = packets.filter(\.isVideo), sound = packets.filter { !$0.isVideo }
            #expect(video.count == 600)
            #expect(video.first?.isKeyframe == true)
            #expect(video.filter(\.isKeyframe).count >= 30)
            #expect(sound.reduce(0) { $0 + $1.buffer.numSamples } == 480_000)
        }
    }

    @Test func playsLive() async throws {
        let camera = DemoServer.cameras[0]
        let player = LivePlayer(camera: camera, stream: camera.id, client: client)
        player.isMuted = false
        player.start()
        defer { player.stop() }
        let deadline = ContinuousClock.now + .seconds(10)
        var packets = 0, last = CMTime.negativeInfinity
        let connection = try await LiveConnection.open(from: client, stream: camera.id)
        let opened = ContinuousClock.now
        var began = opened
        for try await packet in connection.packets where packet.isVideo {
            #expect(packet.time > last)
            if packets == 0 { began = .now }
            (packets, last) = (packets + 1, packet.time)
            if packets == 60 { break }
        }
        #expect(began - opened < .seconds(6), "Slow to start")
        // Three seconds of video, less the part since the last keyframe that arrives at once.
        #expect((1.5 ... 4).contains((ContinuousClock.now - began) / .seconds(1)))
        while player.isMissingSound || !player.hasSound, .now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(player.hasSound)
    }

    @Test func recordingsStayTheSame() throws {
        let camera = DemoServer.cameras[1], now = 1_800_001_234.0
        let hour = RecordedHour.start(of: RecordedHour.index(of: now) - 2)
        let range = hour ..< hour + 3600
        let recordings = DemoServer.recordings(for: camera, in: range, now: now)
        #expect(recordings.count == 360)
        #expect(recordings == DemoServer.recordings(for: camera, in: range, now: now + 600))
        let reviews = (0 ..< 24).flatMap {
            DemoServer.reviews(for: camera, in: range.lowerBound - 3600 * Double($0) ..< range.upperBound - 3600 * Double($0), now: now)
        }
        #expect(Set(reviews.map(\.severity)) == ["alert", "detection"])
        // Nothing from the future, or from before it began.
        let current = DemoServer.recordings(for: camera, in: hour + 7200 ..< hour + 10800, now: now)
        let latest = try #require(current.map(\.end).max())
        #expect(latest <= now && latest > now - 20)
        #expect(DemoServer.recordings(for: camera, in: hour - 864_000 ..< hour - 860_400, now: now).isEmpty)
    }

    @Test func playsRecordingsIntoTheNextHour() async throws {
        let hour = RecordedHour.start(of: RecordedHour.index(of: Playback.now) - 1)
        let playback = Playback(camera: DemoServer.cameras[2], client: client, at: hour - 3, isMuted: true)
        defer { playback.end() }
        func wait(_ done: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(15)
            while !done(), .now < deadline { try await Task.sleep(for: .milliseconds(50)) }
            #expect(done(), "\(playback.status) at \(playback.position - hour)")
        }
        try await wait { playback.status == .ready }
        try await wait { playback.position > hour + 2 }
        playback.scrub(to: hour - 1234)
        try await wait { playback.preview != nil }
        playback.seek(to: hour - 1234)
        try await wait { playback.status == .ready && playback.position > hour - 1233 }
        #expect(playback.position < hour - 1220)
    }
}
