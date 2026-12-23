import Foundation
import Testing
@testable import Spyglass

/// Replays packet timings through the player's rules.
private struct Replay {
    struct Packet { let arrival: Double; let isVideo: Bool; let time: Double; let duration: Double }

    var silences: [Double] = []
    var lostAudio = 0
    var worstDelay = 0.0
    /// Share of frames shown over half a second away from their sound.
    var mismatched = 0.0

    init(_ packets: [Packet], audible: Bool) {
        var clock = LiveClock(), timeline = LiveTimeline()
        clock.isAudible = audible
        var base = 0.0, since = 0.0, rate: Float = 0
        var heldSince: Double?
        var newestAudio = 0.0, frames = 0.0, strays = 0.0
        defer { mismatched = strays / max(frames, 1) }

        for packet in packets {
            let now = base + (packet.arrival - since) * Double(rate)
            if packet.isVideo {
                let placed = timeline.place(video: packet.time)
                frames += 1
                if abs(newestAudio - placed) > 0.5 { strays += 1 }
                continue
            }
            timeline.note(audio: packet.time)
            newestAudio = packet.time
            func set(_ time: Double, _ newRate: Float) {
                (base, since, rate) = (time, packet.arrival, newRate)
            }
            switch clock.advance(newest: packet.time, now: now, rate: rate) {
            case .keep: break
            case .setRate(let value): set(now, value)
            case .hold(let time):
                // The clock overran, so silence began before this packet turned up.
                heldSince = packet.arrival - max(0, now - time)
                set(time, 0)
            case .play(let time):
                if let heldSince { silences.append(packet.arrival - heldSince) }
                heldSince = nil
                set(time, 1)
            case .skip(let time):
                lostAudio += 1
                set(time, 1)
            }
            let position = base + (packet.arrival - since) * Double(rate)
            if packet.time + packet.duration < position { lostAudio += 1 }
            worstDelay = max(worstDelay, packet.time - position)
        }
    }

    static func recorded() throws -> [Packet] {
        final class Marker {}
        let url = try #require(
            Bundle(for: Marker.self).url(forResource: "uneven-stream", withExtension: "json"))
        return try JSONDecoder().decode([[Double]].self, from: Data(contentsOf: url)).map {
            Packet(arrival: $0[0], isVideo: $0[1] == 1, time: $0[2], duration: $0[3])
        }
    }
}

struct LiveTimingTests {
    /// 40 seconds from a real camera that stalled for over a second again and again
    /// and lost a fifth or more of its video.
    @Test func ridesOutAnUnevenStream() throws {
        let replay = Replay(try Replay.recorded(), audible: true)
        #expect(replay.lostAudio == 0)
        // The first is the initial buffering.
        #expect(replay.silences.dropFirst().reduce(0, +) < 3)
        #expect(replay.worstDelay < 5)
        #expect(replay.mismatched < 0.06)
    }

    @Test func staysCloseToLiveOnASteadyStream() {
        let packets = (0 ..< 1000).map {
            Replay.Packet(arrival: Double($0) * 0.064, isVideo: false,
                          time: Double($0) * 0.064, duration: 0.064)
        }
        let replay = Replay(packets, audible: true)
        #expect(replay.silences.count == 1)
        #expect(replay.lostAudio == 0)
        #expect(replay.worstDelay < 0.7)
    }

    @Test func waitsWhereItStoppedThenResumes() {
        var clock = LiveClock()
        #expect(clock.advance(newest: 10, now: 0, rate: 0) == .hold(at: 10))
        #expect(clock.advance(newest: 10.4, now: 10, rate: 0) == .keep)
        #expect(clock.advance(newest: 10.6, now: 10, rate: 0) == .play(from: 10))
        #expect(clock.advance(newest: 10.7, now: 11, rate: 1) == .hold(at: 10.6))
        #expect(abs(clock.target - 1) < 0.001)
        #expect(clock.advance(newest: 11.7, now: 10.6, rate: 0) == .play(from: 10.6))
    }

    @Test func catchesUpGentlyAndSkipsOnlyWhenFarBehind() {
        var clock = LiveClock()
        _ = clock.advance(newest: 10, now: 0, rate: 0)
        _ = clock.advance(newest: 10.6, now: 10, rate: 0)
        #expect(clock.advance(newest: 12, now: 10.6, rate: 1) == .setRate(1.1))
        #expect(clock.advance(newest: 12, now: 11.2, rate: 1.1) == .keep)
        #expect(clock.advance(newest: 12, now: 11.6, rate: 1.1) == .setRate(1))
        #expect(clock.advance(newest: 20, now: 12, rate: 1) == .skip(to: 19.5))
    }

    @Test func movesVideoBackAlongsideAudio() {
        var timeline = LiveTimeline()
        var placed = 0.0
        for frame in 0 ..< 200 {
            let time = Double(frame) * 0.04
            timeline.note(audio: time)
            // Halfway through, video times drop 9 seconds behind.
            placed = timeline.place(video: frame < 100 ? time : time - 9)
        }
        #expect(abs(placed - 199 * 0.04) < 0.1)
    }

    @Test func worksWithoutAudio() {
        var timeline = LiveTimeline()
        #expect(timeline.place(video: 3) == 3)
        #expect(!timeline.hasAudio)
    }
}

struct DecodeHealthTests {
    private let start = ContinuousClock.now

    @Test func ignoresDamageThatClearsUp() {
        var health = DecodeHealth()
        health.noteKeyframe(at: start)
        for _ in 0 ..< 40 { health.noteFailure() }
        health.noteKeyframe(at: start + .seconds(2))
        health.noteKeyframe(at: start + .seconds(4))
        #expect(!health.isStuck(showingPicture: true, at: start + .seconds(5)))
    }

    @Test func noticesFailuresThatOutlastKeyframes() {
        var health = DecodeHealth()
        for second in [0, 2, 4] {
            health.noteKeyframe(at: start + .seconds(second))
            for _ in 0 ..< 40 { health.noteFailure() }
        }
        #expect(health.isStuck(showingPicture: true, at: start + .seconds(5)))
    }

    @Test func noticesAPictureThatNeverAppears() {
        var health = DecodeHealth()
        #expect(!health.isStuck(showingPicture: false, at: start + .seconds(60)))
        health.noteKeyframe(at: start)
        #expect(!health.isStuck(showingPicture: false, at: start + .seconds(3)))
        #expect(health.isStuck(showingPicture: false, at: start + .seconds(5)))
    }
}
