import AVFoundation
import UIKit

/// A small, low-frame-rate video of about an hour, which Frigate makes for scrubbing.
struct PreviewClip: Decodable, Equatable, Sendable {
    let src: String
    let start: Double
    let end: Double
}

/// Finds the picture to show while the user drags through time.
///
/// Whole preview videos are downloaded first, because dragging has to keep up with a finger.
@MainActor
final class Previews {
    private enum Source: Sendable {
        case video(PreviewVideo, start: Double, end: Double)
        /// The hour in progress has separate pictures until Frigate joins them up.
        case frames([(time: Double, name: String)])
    }

    private struct Entry {
        let task: Task<[Source], Never>
        let loadedAt: Double
    }

    private let camera: Camera
    private let client: FrigateClient
    private var hours: [Int: Entry] = [:]
    private var recentHours: [Int] = []
    private let folder = FileManager.default.temporaryDirectory.appending(path: "previews")

    private static let hoursKept = 8

    init(camera: Camera, client: FrigateClient) {
        self.camera = camera
        self.client = client
        clear()
    }

    /// Removes the downloaded footage.
    func clear() {
        for entry in hours.values { entry.task.cancel() }
        hours = [:]
        recentHours = []
        try? FileManager.default.removeItem(at: folder)
    }

    func image(at time: Double) async -> UIImage? {
        for source in await sources(for: time) {
            switch source {
            case .video(let video, let start, let end):
                guard time >= start - 2, time <= end + 2 else { continue }
                if let image = await video.image(at: max(time - start, 0)) { return image }
            case .frames(let frames):
                guard let frame = Self.nearest(to: time, in: frames),
                      let data = try? await client.previewFrame(named: frame)
                else { continue }
                return await UIImage(data: data)?.byPreparingForDisplay()
            }
        }
        return nil
    }

    private func sources(for time: Double) async -> [Source] {
        let index = RecordedHour.index(of: time), now = Date.now.timeIntervalSince1970
        recentHours.removeAll { $0 == index }
        recentHours.append(index)
        while recentHours.count > Self.hoursKept { hours[recentHours.removeFirst()] = nil }

        if let entry = hours[index] {
            let hasEnded = entry.loadedAt > RecordedHour.start(of: index + 1) + 120
            if hasEnded || now - entry.loadedAt < 15 { return await entry.task.value }
        }
        let task = Task { await load(index) }
        hours[index] = Entry(task: task, loadedAt: now)
        return await task.value
    }

    private func load(_ index: Int) async -> [Source] {
        let start = RecordedHour.start(of: index)
        let range = start ..< start + RecordedHour.length
        var sources: [Source] = []
        for clip in (try? await client.previewClips(for: camera, in: range)) ?? [] {
            // Clips that only touch the edge of this hour belong to its neighbours.
            guard min(clip.end, range.upperBound) - max(clip.start, start) > 30,
                  let data = try? await client.file(at: clip.src), !Task.isCancelled
            else { continue }
            let file = folder.appending(path: "\(UUID().uuidString).mp4")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard (try? data.write(to: file, options: .completeFileProtectionUnlessOpen)) != nil
            else { continue }
            sources.append(.video(PreviewVideo(file: file), start: clip.start, end: clip.end))
        }
        if sources.isEmpty,
           let names = try? await client.previewFrames(for: camera, in: range), !names.isEmpty {
            sources.append(.frames(names.compactMap { name in
                Self.time(ofFrame: name).map { ($0, name) }
            }))
        }
        return sources
    }

    /// Frames are named like `preview_front_door-1798034400.30722.webp`.
    nonisolated static func time(ofFrame name: String) -> Double? {
        guard let dash = name.lastIndex(of: "-"), let dot = name.lastIndex(of: "."), dash < dot
        else { return nil }
        return Double(name[name.index(after: dash) ..< dot])
    }

    /// The last frame before `time`, as long as it's recent enough to be true.
    nonisolated static func nearest(
        to time: Double, in frames: [(time: Double, name: String)]
    ) -> String? {
        let frame = frames.last { $0.time <= time } ?? frames.first
        return frame.flatMap { abs($0.time - time) < 60 ? $0.name : nil }
    }
}

/// Takes still pictures from a preview video.
@MainActor
private final class PreviewVideo {
    private let generator: AVAssetImageGenerator

    init(file: URL) {
        generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        let tolerance = CMTime(seconds: 2, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
    }

    func image(at offset: Double) async -> UIImage? {
        await withCheckedContinuation { continuation in
            generator.generateCGImageAsynchronously(
                for: CMTime(seconds: offset, preferredTimescale: 600)
            ) { image, _, _ in
                continuation.resume(returning: image.map { UIImage(cgImage: $0) })
            }
        }
    }
}
