import AVFoundation
import UIKit

/// Stands in for a Frigate server, so the app can be tried without one.
///
/// Its cameras are drawings made by `Tools/make-demo-videos.swift`, each a loop that starts on
/// every half minute. Live video, recordings and previews all follow the clock, so they agree.
enum DemoServer {
    static let server = FrigateServer(baseURL: URL(string: "demo://sample")!)
    static let loop = 30.0

    private static let names = ["front_door", "driveway", "garden", "nursery"]
    private static let daysKept = 3.0

    static let cameras = names.map { name in
        Camera(
            id: name, displayName: FrigateConfig.prettified(name), aspectRatio: 16 / 9,
            liveStreams: [name], wallStream: name
        )
    }

    static func video(named name: String) throws -> AVURLAsset {
        guard names.contains(name),
              let url = Bundle.main.url(forResource: name, withExtension: "mp4")
        else { throw FrigateError.cameraUnavailable }
        return AVURLAsset(url: url)
    }

    // MARK: - Pictures

    static func picture(of name: String, at time: Double, height: Int) async throws -> Data {
        let generator = AVAssetImageGenerator(asset: try video(named: name))
        generator.maximumSize = CGSize(width: 0, height: height)
        let position = CMTime(seconds: time.truncatingRemainder(dividingBy: loop), preferredTimescale: 600)
        let image = try await generator.image(at: position).image
        guard let data = UIImage(cgImage: image).jpegData(compressionQuality: 0.85) else {
            throw FrigateError.cameraUnavailable
        }
        return data
    }

    private static let previewSpacing = 2.0

    /// Named the way Frigate does it.
    static func previewFrames(for camera: Camera, in range: Range<Double>, now: Double) -> [String] {
        let end = min(range.upperBound, now)
        guard range.lowerBound < end else { return [] }
        return stride(from: range.lowerBound, to: end, by: previewSpacing)
            .map { "preview_\(camera.id)-\($0).webp" }
    }

    static func previewFrame(named name: String) async throws -> Data {
        guard let time = Previews.time(ofFrame: name), let dash = name.lastIndex(of: "-") else {
            throw FrigateError.recordingUnavailable
        }
        let camera = name[..<dash].dropFirst("preview_".count)
        return try await picture(of: String(camera), at: time, height: 360)
    }

    // MARK: - Recordings

    static func recordedDays(now: Double) -> [Date] {
        let today = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: now))
        return (0 ..< Int(daysKept)).compactMap {
            Calendar.current.date(byAdding: .day, value: -$0, to: today)
        }
    }

    static func recordings(for camera: Camera, in range: Range<Double>, now: Double) -> [Recording] {
        let length = RecordedHour.bucketLength
        let first = recordedDays(now: now).last?.timeIntervalSince1970 ?? now
        let events = reviews(for: camera, in: range.lowerBound - 600 ..< range.upperBound, now: now)
        return stride(from: range.lowerBound, to: range.upperBound, by: length)
            .filter { $0 >= first && $0 + length <= now }
            .map { start in
                let isBusy = events.contains { $0.start < start + length && ($0.end ?? now) > start }
                let motion = isBusy ? 250 + 500 * chance(camera, start) : 40 * pow(chance(camera, start), 4)
                return Recording(start: start, end: start + length, motion: Int(motion))
            }
    }

    /// A few each hour, in the same places each time they're asked for.
    static func reviews(for camera: Camera, in range: Range<Double>, now: Double) -> [ReviewItem] {
        let spacing = 600.0
        let first = Int((range.lowerBound / spacing).rounded(.down))
        let last = Int((range.upperBound / spacing).rounded(.up))
        return (first ..< last).compactMap { slot in
            let start = Double(slot) * spacing
            guard chance(camera, start + 1) < 0.55 else { return nil }
            let from = start + 60 + 300 * chance(camera, start + 2)
            let to = from + 25 + 70 * chance(camera, start + 3)
            guard to < now, from < range.upperBound, to > range.lowerBound else { return nil }
            return ReviewItem(
                start: from, end: to,
                severity: chance(camera, start + 4) < 0.35 ? "alert" : "detection"
            )
        }
    }

    /// Looks random, but always gives the same answer.
    private static func chance(_ camera: Camera, _ time: Double) -> Double {
        var value = UInt64(bitPattern: Int64(time))
        for byte in camera.id.utf8 { value = value &* 31 &+ UInt64(byte) }
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((value ^ (value >> 31)) >> 11) / Double(1 << 53)
    }

    /// The loop, repeated for as long as it takes.
    static func recordedVideo(
        for camera: Camera, from start: Double, to end: Double
    ) async throws -> sending AVAsset {
        let asset = try video(named: camera.id)
        let joined = AVMutableComposition()
        for type in [AVMediaType.video, .audio] {
            guard let source = try await asset.loadTracks(withMediaType: type).first,
                  let track = joined.addMutableTrack(
                      withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid
                  )
            else { throw FrigateError.recordingUnavailable }
            var time = start
            while time < end {
                let offset = time.truncatingRemainder(dividingBy: loop)
                let length = min(loop - offset, end - time)
                try track.insertTimeRange(
                    CMTimeRange(start: seconds(offset), duration: seconds(length)),
                    of: source, at: seconds(time - start)
                )
                time += length
            }
        }
        guard let finished = joined.copy() as? AVComposition else {
            throw FrigateError.recordingUnavailable
        }
        return finished
    }

    private static func seconds(_ value: Double) -> CMTime {
        CMTime(seconds: value, preferredTimescale: 48000)
    }
}
