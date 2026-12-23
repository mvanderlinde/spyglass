import Foundation
import Observation

/// One file Frigate recorded, usually about ten seconds long. Times are seconds since 1970.
struct Recording: Decodable, Equatable, Sendable {
    let start: Double
    let end: Double
    let duration: Double
    let motion: Int

    enum CodingKeys: String, CodingKey {
        case duration, motion
        case start = "start_time"
        case end = "end_time"
    }

    init(start: Double, end: Double, motion: Int = 0) {
        self.start = start
        self.end = end
        duration = end - start
        self.motion = motion
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        start = try container.decode(Double.self, forKey: .start)
        end = try container.decode(Double.self, forKey: .end)
        duration = try container.decodeIfPresent(Double.self, forKey: .duration) ?? end - start
        motion = try container.decodeIfPresent(Int.self, forKey: .motion) ?? 0
    }
}

/// Something Frigate flagged for review.
struct ReviewItem: Decodable, Equatable, Sendable {
    let start: Double
    /// Missing while it's still going on.
    let end: Double?
    let severity: String

    var isAlert: Bool { severity == "alert" }

    enum CodingKeys: String, CodingKey {
        case severity
        case start = "start_time"
        case end = "end_time"
    }
}

/// Converts between the time of day and the position in a recorded stream.
///
/// Frigate joins recordings end to end and leaves out the gaps, so after an outage the
/// two are no longer a fixed distance apart.
struct PlaybackMap: Equatable, Sendable {
    private struct Piece: Equatable {
        var start: Double
        var duration: Double
        var offset: Double
    }

    let start: Double
    let end: Double
    let duration: Double
    /// Video from before `start`, included because playback has to begin on a keyframe.
    private(set) var lead = 0.0
    private let pieces: [Piece]

    init?(_ recordings: [Recording], start: Double, end: Double) {
        var pieces: [Piece] = [], offset = 0.0
        for recording in recordings.sorted(by: { $0.start < $1.start }) {
            let from = max(recording.start, start)
            let length = recording.duration - (from - recording.start) - max(recording.end - end, 0)
            // Frigate leaves out anything shorter.
            guard length >= 0.1 else { continue }
            pieces.append(Piece(start: from, duration: length, offset: offset))
            offset += length
        }
        guard !pieces.isEmpty else { return nil }
        self.pieces = pieces
        self.start = start
        self.end = end
        duration = offset
    }

    /// Corrects for the lead-in once the real length of the stream is known.
    mutating func adjust(actualDuration: Double) {
        guard actualDuration.isFinite else { return }
        lead = min(max(actualDuration - duration, 0), 15)
    }

    func time(at offset: Double) -> Double {
        let offset = max(offset - lead, 0)
        let piece = pieces.last { $0.offset <= offset } ?? pieces[0]
        return piece.start + min(offset - piece.offset, piece.duration)
    }

    /// The position showing `time`, or the next thing recorded after it. Nil if there's nothing.
    func offset(at time: Double) -> Double? {
        // Durations aren't exact, and a sliver left at the end would be nothing to play.
        guard time < end - 0.1 else { return nil }
        if let piece = pieces.last(where: { $0.start <= time }), time < piece.start + piece.duration {
            return piece.offset + time - piece.start + lead
        }
        return pieces.first { $0.start > time }.map { $0.offset + lead }
    }
}

/// An hour of a camera's history, which is how it's fetched and played.
/// Frigate can't play much more than two hours in one go.
struct RecordedHour: Equatable, Sendable {
    static let length = 3600.0
    static let bucketLength = 10.0

    let index: Int
    let recordings: [Recording]
    let reviews: [ReviewItem]
    let loadedAt: Double
    /// How much moved in each ten seconds, from 0 to 1. Nil where nothing was recorded.
    let activity: [Float?]

    init(index: Int, recordings: [Recording], reviews: [ReviewItem], loadedAt: Double) {
        self.index = index
        self.recordings = recordings
        self.reviews = reviews
        self.loadedAt = loadedAt

        let start = Self.start(of: index), count = Int(Self.length / Self.bucketLength)
        var activity = [Float?](repeating: nil, count: count)
        for recording in recordings where recording.duration > 0 {
            let rate = Double(recording.motion) / recording.duration
            let level = Float(rate / (rate + 20))
            // Ignores slivers, so a bucket counts once a good part of it was recorded.
            let first = Int(((recording.start - start) / Self.bucketLength).rounded())
            let last = Int(((recording.end - start) / Self.bucketLength).rounded())
            for bucket in max(first, 0) ..< max(min(last, count), max(first, 0)) {
                activity[bucket] = max(activity[bucket] ?? 0, level)
            }
        }
        self.activity = activity
    }

    static func index(of time: Double) -> Int { Int((time / length).rounded(.down)) }
    static func start(of index: Int) -> Double { Double(index) * length }

    /// Recordings show up a little after they're made, so the latest hour goes out of date.
    func isStale(at now: Double) -> Bool {
        loadedAt < Self.start(of: index + 1) + 60 && now - loadedAt > 10
    }

    var map: PlaybackMap? {
        guard let last = recordings.map(\.end).max() else { return nil }
        let end = min(Self.start(of: index + 1), last.rounded(.down))
        return PlaybackMap(recordings, start: Self.start(of: index), end: end)
    }
}

/// One camera's history, fetched an hour at a time as it's needed.
@MainActor @Observable
final class RecordingStore {
    let camera: Camera
    private(set) var hours: [Int: RecordedHour] = [:]
    /// Midnight at the start of each day with recordings, newest first.
    private(set) var days: [Date] = []

    @ObservationIgnored private let client: FrigateClient
    @ObservationIgnored private var loading: [Int: Task<RecordedHour, any Error>] = [:]

    init(camera: Camera, client: FrigateClient) {
        self.camera = camera
        self.client = client
    }

    func loadDays() async {
        if let days = try? await client.recordedDays(for: camera) { self.days = days }
    }

    @discardableResult
    func hour(_ index: Int) async throws -> RecordedHour {
        if let hour = hours[index], !hour.isStale(at: Date.now.timeIntervalSince1970) { return hour }
        if let task = loading[index] { return try await task.value }
        let task = Task { [client, camera] in
            let start = RecordedHour.start(of: index)
            let range = start ..< start + RecordedHour.length
            let now = Date.now.timeIntervalSince1970
            async let reviews = try? client.reviews(for: camera, in: range)
            let recordings = try await client.recordings(for: camera, in: range)
            return RecordedHour(
                index: index, recordings: recordings, reviews: await reviews ?? [], loadedAt: now
            )
        }
        loading[index] = task
        defer { loading[index] = nil }
        let hour = try await task.value
        hours[index] = hour
        return hour
    }

    /// Fills in the timeline, starting from the middle where the user is looking.
    func load(_ range: ClosedRange<Int>) async {
        let middle = (range.lowerBound + range.upperBound) / 2
        for index in range.sorted(by: { abs($0 - middle) < abs($1 - middle) }) {
            if Task.isCancelled { return }
            _ = try? await hour(index)
        }
    }
}
