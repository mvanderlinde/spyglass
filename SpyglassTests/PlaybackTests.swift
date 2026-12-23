import Foundation
import Testing
@testable import Spyglass

struct PlaybackMapTests {
    /// Ten-second recordings with a gap from 1020 to 1060, starting before the range.
    private let recordings = [
        Recording(start: 998, end: 1008), Recording(start: 1008, end: 1020),
        Recording(start: 1060, end: 1070),
    ]

    @Test func skipsGaps() throws {
        let map = try #require(PlaybackMap(recordings, start: 1000, end: 1065))
        #expect(map.duration == 25)
        #expect(map.time(at: 0) == 1000)
        #expect(map.time(at: 19.5) == 1019.5)
        #expect(map.time(at: 21) == 1061)
        #expect(map.offset(at: 1010) == 10)
        #expect(map.offset(at: 1040) == 20, "A gap should lead to the next recording")
        #expect(map.offset(at: 1062) == 22)
        #expect(map.offset(at: 1065) == nil)
        #expect(map.offset(at: 900) == 0)
    }

    @Test func allowsForExtraVideoAtTheStart() throws {
        var map = try #require(PlaybackMap(recordings, start: 1000, end: 1065))
        map.adjust(actualDuration: 27)
        #expect(map.offset(at: 1010) == 12)
        #expect(map.time(at: 12) == 1010)
        #expect(map.time(at: 1) == 1000)
        map.adjust(actualDuration: .nan)
        #expect(map.offset(at: 1010) == 12)
    }

    @Test func roundTripsThroughOverlaps() throws {
        let overlapping = [Recording(start: 0, end: 10), Recording(start: 9, end: 19)]
        let map = try #require(PlaybackMap(overlapping, start: 0, end: 100))
        for time in [0.0, 5, 8.5, 9.5, 18] {
            #expect(map.time(at: try #require(map.offset(at: time))) == time)
        }
    }

    @Test func endsCleanlyDespiteRounding() throws {
        // Frigate's end times and durations disagree by a fraction of a microsecond.
        let json = Data(#"[{"start_time": 0, "end_time": 10.004244, "duration": 10.0042446}]"#.utf8)
        let recordings = try JSONDecoder().decode([Recording].self, from: json)
        let map = try #require(PlaybackMap(recordings, start: 0, end: 10))
        #expect(map.offset(at: 10) == nil)
        #expect(map.offset(at: 9.8) != nil)
    }

    @Test func isMissingWhenNothingWasRecorded() {
        #expect(PlaybackMap([], start: 0, end: 10) == nil)
        #expect(PlaybackMap(recordings, start: 1025, end: 1050) == nil)
    }
}

@MainActor
struct RecordedHourTests {
    @Test func showsActivityAndGaps() {
        let hour = RecordedHour(index: 1, recordings: [
            Recording(start: 3598, end: 3610, motion: 0), Recording(start: 3610, end: 3620, motion: 200),
            Recording(start: 7195, end: 7205, motion: 10),
        ], reviews: [], loadedAt: 0)
        #expect(hour.activity.count == 360)
        #expect(hour.activity[0] == 0)
        #expect(hour.activity[1] == 0.5)
        #expect(hour.activity[2] == nil)
        #expect(RecordingTimeline.activity(from: 3600, to: 3630, in: [1: hour]) == 0.5)
        #expect(RecordingTimeline.activity(from: 3640, to: 3650, in: [1: hour]) == nil)
        #expect(RecordingTimeline.activity(from: 0, to: 10, in: [1: hour]) == nil)
    }

    @Test func onlyTheLatestHourGoesStale() {
        func hour(loadedAt: Double) -> RecordedHour {
            RecordedHour(index: 0, recordings: [], reviews: [], loadedAt: loadedAt)
        }
        #expect(hour(loadedAt: 1000).isStale(at: 1020))
        #expect(!hour(loadedAt: 1000).isStale(at: 1005))
        #expect(!hour(loadedAt: 4000).isStale(at: 9000))
    }

    @Test func readsFrigatesAnswers() throws {
        let recordings = try JSONDecoder().decode([Recording].self, from: Data("""
        [{"id": "1-a", "start_time": 100, "end_time": 110.04, "segment_size": 3.6, "motion": 194,
          "objects": 0, "motion_heatmap": {"118": 35}, "duration": 10.04},
         {"start_time": 110, "end_time": 120, "motion": null}]
        """.utf8))
        #expect(recordings.map(\.motion) == [194, 0])
        #expect(recordings[1].duration == 10)

        let reviews = try JSONDecoder().decode([ReviewItem].self, from: Data("""
        [{"id": "x", "camera": "a", "start_time": 5.5, "end_time": null, "severity": "alert",
          "data": {"objects": ["person"]}},
         {"id": "y", "camera": "a", "start_time": 1, "end_time": 2, "severity": "detection"}]
        """.utf8))
        #expect(reviews.map(\.isAlert) == [true, false])
        #expect(reviews[0].end == nil)
    }

    @Test func readsPreviewFrameTimes() {
        #expect(Previews.time(ofFrame: "preview_front-door-1798034400.30722.webp") == 1798034400.30722)
        #expect(Previews.time(ofFrame: "nonsense") == nil)
        let frames = [(time: 10.0, name: "a"), (time: 20.0, name: "b")]
        #expect(Previews.nearest(to: 19, in: frames) == "a")
        #expect(Previews.nearest(to: 25, in: frames) == "b")
        #expect(Previews.nearest(to: 500, in: frames) == nil)
    }
}

struct TimelineScaleTests {
    @Test func convertsBothWays() {
        let scale = TimelineScale(center: 5000, span: 3600, width: 400)
        #expect(scale.x(of: 5000) == 200)
        #expect(scale.time(at: 0) == 3200)
        #expect(scale.time(at: scale.x(of: 4321)) == 4321)
    }

    @Test func ticksAreRoundLocalTimesWithRoomForLabels() {
        // Half-hour time zones shouldn't end up with labels like 9:30, 10:30.
        let ticks = TimelineScale(center: 1_798_000_000, span: 21600, width: 400)
            .ticks(offsetFromGMT: 19800)
        #expect(ticks.count >= 2)
        #expect(ticks.allSatisfy { ($0 + 19800).truncatingRemainder(dividingBy: 3600) == 0 })
        #expect(zip(ticks, ticks.dropFirst()).allSatisfy { ($1 - $0) / 21600 * 400 >= 70 })
    }
}

struct VideoRelayTests {
    @Test func onlyServesRecordingsToThoseWithTheSecret() {
        #expect(VideoRelay.file(in: "/abc/vod/a/master.m3u8", secret: "abc") == "vod/a/master.m3u8")
        #expect(VideoRelay.file(in: "/wrong/vod/a/master.m3u8", secret: "abc") == nil)
        #expect(VideoRelay.file(in: "/abc/api/config", secret: "abc") == nil)
        #expect(VideoRelay.file(in: "/abc/vod/../api/config", secret: "abc") == nil)
        #expect(VideoRelay.file(in: "/abc/vod/%2e%2e/api/config", secret: "abc") == nil)
    }
}
