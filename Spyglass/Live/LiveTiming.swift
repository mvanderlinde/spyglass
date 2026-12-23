import Foundation

/// Places video frames on the audio track's timeline.
///
/// go2rtc numbers each track separately. When video frames go missing on the way from the
/// camera, its video times fall behind the audio, by many seconds if it keeps happening.
/// Sound and picture taken together do arrive together, so arrival order shows the true match.
struct LiveTimeline {
    private var offset = 0.0
    private var newestAudio: Double?
    private var lastVideo = -Double.infinity
    private var strays: [Double] = []
    private var framesSinceAudio = 0

    var hasAudio: Bool { newestAudio != nil }

    mutating func note(audio time: Double) {
        newestAudio = time
        framesSinceAudio = 0
    }

    /// Returns when to show a frame, in seconds on the audio timeline.
    mutating func place(video time: Double) -> Double {
        framesSinceAudio += 1
        if framesSinceAudio > 100 { newestAudio = nil }

        if let newestAudio {
            let drift = newestAudio - (time + offset)
            if abs(drift) > 0.5 {
                // Several in a row means a real shift, not just one late packet.
                strays.append(drift)
                if strays.count == 4 {
                    offset += strays.sorted()[2]
                    strays = []
                }
            } else {
                strays = []
                offset += drift * 0.02
            }
        }
        lastVideo = max(time + offset, lastVideo + 0.001)
        return lastVideo
    }
}

/// Keeps playback far enough behind the newest packet to ride out pauses in the stream.
///
/// When it does run out, it waits where it is and picks up from there, so no sound is lost.
struct LiveClock {
    enum Action: Equatable {
        case keep
        case setRate(Float)
        /// Stop at this point and wait for more.
        case hold(at: Double)
        case play(from: Double)
        /// Too far behind to catch up smoothly.
        case skip(to: Double)
    }

    /// Gaps in sound are more annoying than extra delay, so listening allows more slack.
    var isAudible = false {
        didSet { target = min(target, limit) }
    }

    private(set) var target = Self.minimum
    private(set) var hasStarted = false
    private var heldAt: Double?
    private var newest = 0.0
    private var calmSince = 0.0

    private static let minimum = 0.5
    private var limit: Double { isAudible ? 2.5 : 1 }

    /// `newest` and `now` are positions in the stream, in seconds.
    mutating func advance(newest latest: Double, now: Double, rate: Float) -> Action {
        let previous = newest
        newest = max(latest, newest)

        guard hasStarted else {
            hasStarted = true
            newest = latest
            return hold(at: latest)
        }
        if let heldAt {
            guard newest - heldAt >= target else { return .keep }
            self.heldAt = nil
            calmSince = heldAt
            return .play(from: heldAt)
        }
        // Something outside the app, such as a phone call, stopped playback.
        if rate == 0 { return hold(at: newest) }
        if now > previous {
            target = min(target + (now - previous) + 0.1, limit)
            return hold(at: previous)
        }

        if now - calmSince > 30 {
            calmSince = now
            target = max(target - 0.25, Self.minimum)
        }
        let lead = newest - now
        if lead > limit + 3 {
            calmSince = newest
            return .skip(to: newest - target)
        }
        if rate == 1, lead > target + 0.75 { return .setRate(1.1) }
        if rate > 1, lead <= target { return .setRate(1) }
        return .keep
    }

    private mutating func hold(at time: Double) -> Action {
        heldAt = time
        return .hold(at: time)
    }
}

/// Spots a decoder that has stopped producing pictures, though frames keep arriving.
///
/// A few bad frames are normal on Wi-Fi and clear up at the next keyframe, so only
/// failures that outlast keyframes count.
struct DecodeHealth {
    private var firstKeyframe: ContinuousClock.Instant?
    private var failures = 0
    private var badKeyframes = 0

    mutating func noteFailure() { failures += 1 }

    mutating func noteKeyframe(at time: ContinuousClock.Instant) {
        if firstKeyframe == nil { firstKeyframe = time }
        badKeyframes = failures > 10 ? badKeyframes + 1 : 0
        failures = 0
    }

    func isStuck(showingPicture: Bool, at time: ContinuousClock.Instant) -> Bool {
        if badKeyframes >= 2 { return true }
        guard !showingPicture, let firstKeyframe else { return false }
        return time - firstKeyframe > .seconds(4)
    }
}
