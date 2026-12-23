import AVKit
import Observation

/// Floats a live player above other apps.
@MainActor @Observable
final class PictureInPicture: NSObject {
    private(set) var isPossible = false
    /// True from the moment it begins to open until it has closed.
    private(set) var isActive = false

    /// Called when the user taps to return to the app.
    @ObservationIgnored var onRestore: () -> Void = {}
    /// Called as the window opens.
    @ObservationIgnored var onStart: () -> Void = {}
    /// Called once the window has closed, however that happened.
    @ObservationIgnored var onStop: () -> Void = {}

    @ObservationIgnored private weak var player: LivePlayer?
    @ObservationIgnored private var controller: AVPictureInPictureController?
    @ObservationIgnored private var observation: NSKeyValueObservation?

    init(player: LivePlayer) {
        self.player = player
        super.init()
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        let controller = AVPictureInPictureController(contentSource: source(for: player))
        player.onLayerChange = { [weak self, weak player] in
            guard let self, let player else { return }
            self.controller?.contentSource = source(for: player)
        }
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        // Hides the skip buttons, which mean nothing for live video.
        controller.requiresLinearPlayback = true
        observation = controller.observe(
            \.isPictureInPicturePossible, options: [.initial, .new]
        ) { [weak self] _, change in
            let possible = change.newValue ?? false
            Task { @MainActor in self?.isPossible = possible }
        }
        self.controller = controller
    }

    private func source(for player: LivePlayer) -> AVPictureInPictureController.ContentSource {
        .init(sampleBufferDisplayLayer: player.view.displayLayer, playbackDelegate: self)
    }

    func toggle() {
        guard let controller else { return }
        if controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
        } else {
            controller.startPictureInPicture()
        }
    }

    func stop() { controller?.stopPictureInPicture() }
}

extension PictureInPicture: @preconcurrency AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerWillStartPictureInPicture(_: AVPictureInPictureController) {
        isActive = true
        onStart()
    }

    func pictureInPictureController(
        _: AVPictureInPictureController, failedToStartPictureInPictureWithError _: any Error
    ) {
        isActive = false
        onStop()
    }

    func pictureInPictureControllerDidStopPictureInPicture(_: AVPictureInPictureController) {
        isActive = false
        onStop()
    }

    func pictureInPictureController(
        _: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler
            completionHandler: @escaping (Bool) -> Void
    ) {
        onRestore()
        completionHandler(true)
    }
}

extension PictureInPicture: @preconcurrency AVPictureInPictureSampleBufferPlaybackDelegate {
    func pictureInPictureController(_: AVPictureInPictureController, setPlaying playing: Bool) {
        playing ? player?.start() : player?.stop()
        controller?.invalidatePlaybackState()
    }

    func pictureInPictureControllerTimeRangeForPlayback(
        _: AVPictureInPictureController
    ) -> CMTimeRange {
        // An endless range is how iOS recognises live video.
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(_: AVPictureInPictureController) -> Bool {
        player?.state == .stopped
    }

    func pictureInPictureController(
        _: AVPictureInPictureController, didTransitionToRenderSize _: CMVideoDimensions
    ) {}

    func pictureInPictureController(
        _: AVPictureInPictureController, skipByInterval _: CMTime,
        completion completionHandler: @escaping () -> Void
    ) {
        completionHandler()
    }
}
