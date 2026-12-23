import AVFoundation
import Observation
import UIKit

final class RecordedVideoView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

/// Plays one camera's recordings by time of day, moving from hour to hour by itself.
@MainActor @Observable
final class Playback {
    enum Status: Equatable {
        case loading
        case ready
        case failed(String)
    }

    let store: RecordingStore
    var camera: Camera { store.camera }
    private(set) var status = Status.loading
    /// The time on screen, in seconds since 1970.
    private(set) var position: Double
    private(set) var isPlaying = true
    private(set) var isScrubbing = false
    /// Covers the video while scrubbing, and until the full recording is ready.
    private(set) var preview: UIImage?

    var isMuted: Bool { didSet { applySound() } }
    var speed: Float = 1 {
        didSet { if isRunning { player.rate = speed } }
    }

    @ObservationIgnored let view = RecordedVideoView()
    @ObservationIgnored let pictureInPicture: PlaybackPictureInPicture
    /// Called when playback runs out of recordings and only live video is left.
    @ObservationIgnored var onCaughtUp: () -> Void = {}

    @ObservationIgnored private let client: FrigateClient
    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private let previews: Previews
    @ObservationIgnored private var map: PlaybackMap?
    @ObservationIgnored private var seeking: Task<Void, Never>?
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var wantedPreview: Double?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var lastFailure = ContinuousClock.now - .seconds(60)
    @ObservationIgnored private var itemObservers: [any NSObjectProtocol] = []

    private var isRunning: Bool { isPlaying && !isScrubbing && status == .ready }
    nonisolated static var now: Double { Date.now.timeIntervalSince1970 }

    init(camera: Camera, client: FrigateClient, at time: Double, isMuted: Bool) {
        self.client = client
        self.isMuted = isMuted
        position = time
        store = RecordingStore(camera: camera, client: client)
        previews = Previews(camera: camera, client: client)
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        view.isUserInteractionEnabled = false
        pictureInPicture = PlaybackPictureInPicture(layer: view.playerLayer)
        applySound()
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 4), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated { self?.advanced(to: time.seconds) }
        }
        seek(to: time)
    }

    /// Must be called when finished, as AVPlayer holds on to its time observer.
    func end() {
        seeking?.cancel()
        previewTask?.cancel()
        pictureInPicture.stop()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        removeItemObservers()
        player.replaceCurrentItem(with: nil)
        previews.clear()
        AudioSession.configure(for: self, audible: false)
    }

    // MARK: - Controls

    func togglePlaying() {
        isPlaying.toggle()
        if case .failed = status { return seek(to: position) }
        if status == .ready { player.rate = isPlaying ? speed : 0 }
    }

    func skip(_ seconds: Double) { seek(to: position + seconds) }

    func seek(to time: Double) {
        isScrubbing = false
        position = min(time, Self.now)
        player.pause()
        status = .loading
        seeking?.cancel()
        seeking = Task { [position] in
            do {
                try await play(from: position)
            } catch {
                if !Task.isCancelled {
                    status = .failed(
                        FrigateError.message(for: error, otherwise: .recordingUnavailable)
                    )
                }
            }
        }
    }

    /// Shows preview pictures until `seek` picks a place to play from.
    func scrub(to time: Double) {
        if !isScrubbing {
            isScrubbing = true
            seeking?.cancel()
            player.pause()
        }
        position = min(time, Self.now)
        wantedPreview = position
        guard previewTask == nil else { return }
        previewTask = Task {
            // Pictures can take longer to arrive than the finger does to move on.
            while let time = wantedPreview, !Task.isCancelled {
                wantedPreview = nil
                let image = await previews.image(at: time)
                if let image, isScrubbing || status == .loading { preview = image }
            }
            previewTask = nil
        }
    }

    /// iOS pauses recorded video when the app leaves the screen.
    func enteredForeground() {
        if isRunning, player.rate == 0 { player.rate = speed }
    }

    // MARK: - Playing

    private func play(from time: Double) async throws {
        var target = time
        if map?.offset(at: time) == nil || time < map?.start ?? .infinity {
            guard let found = try await firstMap(from: time) else {
                try Task.checkCancellation()
                return onCaughtUp()
            }
            try Task.checkCancellation()
            target = max(time, found.start)
            try await load(found)
        }
        guard let offset = map?.offset(at: target) else { return onCaughtUp() }
        let tolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
        await player.seek(
            to: CMTime(seconds: offset, preferredTimescale: 600),
            toleranceBefore: tolerance, toleranceAfter: tolerance
        )
        try Task.checkCancellation()
        status = .ready
        preview = nil
        if isPlaying { player.rate = speed }
    }

    /// The first hour with anything to play at or after `time`.
    private func firstMap(from time: Double) async throws -> PlaybackMap? {
        let now = Self.now
        for index in RecordedHour.index(of: time) ... max(
            RecordedHour.index(of: now), RecordedHour.index(of: time)
        ) {
            try Task.checkCancellation()
            guard let map = try await store.hour(index).map,
                  let offset = map.offset(at: time)
            else { continue }
            // Too little to be worth playing. Live is moments away.
            if map.duration - offset < 3, index == RecordedHour.index(of: now) { return nil }
            return map
        }
        return nil
    }

    private func load(_ map: PlaybackMap) async throws {
        self.map = nil
        removeItemObservers()
        let asset = try await client.recordedVideo(for: camera, from: map.start, to: map.end)
        try Task.checkCancellation()
        let item = AVPlayerItem(asset: asset)
        item.audioTimePitchAlgorithm = .timeDomain
        player.replaceCurrentItem(with: item)

        let deadline = ContinuousClock.now + .seconds(15)
        while item.status != .readyToPlay {
            if item.status == .failed { throw item.error ?? FrigateError.recordingUnavailable }
            if .now > deadline { throw FrigateError.recordingUnavailable }
            try await Task.sleep(for: .milliseconds(30))
        }
        var map = map
        map.adjust(actualDuration: item.duration.seconds)
        self.map = map
        observe(item)
    }

    private func advanced(to offset: Double) {
        guard status == .ready, !isScrubbing, let map else { return }
        position = map.time(at: offset)
        // The picture-in-picture window has its own play button.
        if pictureInPicture.isActive { isPlaying = player.rate != 0 }
    }

    private func observe(_ item: AVPlayerItem) {
        let center = NotificationCenter.default
        itemObservers = [
            center.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let map = self.map, !self.isScrubbing else { return }
                    self.seek(to: map.end)
                }
            },
            center.addObserver(
                forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.isScrubbing else { return }
                    // Forces a fresh load. A connection lost once is often fine again.
                    self.map = nil
                    if .now - self.lastFailure > .seconds(30) {
                        self.lastFailure = .now
                        return self.seek(to: self.position)
                    }
                    self.status = .failed(
                        FrigateError.recordingUnavailable.localizedDescription
                    )
                }
            },
        ]
    }

    private func removeItemObservers() {
        itemObservers.forEach(NotificationCenter.default.removeObserver)
        itemObservers = []
    }

    private func applySound() {
        player.isMuted = isMuted
        AudioSession.configure(for: self, audible: !isMuted)
    }
}
