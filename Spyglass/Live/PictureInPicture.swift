import AVKit
import Observation

/// Floats a live player above other apps.
@MainActor @Observable
final class PictureInPicture: NSObject {
    let isSupported = AVPictureInPictureController.isPictureInPictureSupported()
    /// True from the moment it begins to open until it has closed.
    private(set) var isActive = false

    /// Called when the user taps to return to the app.
    @ObservationIgnored var onRestore: () -> Void = {}
    /// Called as the window opens.
    @ObservationIgnored var onStart: () -> Void = {}
    /// Called once the window has closed, however that happened.
    @ObservationIgnored var onStop: () -> Void = {}

    @ObservationIgnored private weak var player: LivePlayer?
    /// Only exists while the window is open. With one ready, iOS opens the window whenever the
    /// user leaves the app, even if told not to, because the video fills the screen.
    @ObservationIgnored private var controller: AVPictureInPictureController?

    init(player: LivePlayer) {
        self.player = player
        super.init()
        player.onLayerChange = { [weak self, weak player] in
            guard let self, let player else { return }
            controller?.contentSource = source(for: player)
        }
    }

    private func source(for player: LivePlayer) -> AVPictureInPictureController.ContentSource {
        .init(sampleBufferDisplayLayer: player.view.displayLayer, playbackDelegate: self)
    }

    func toggle() {
        if isActive { return stop() }
        guard isSupported, controller == nil, let player else { return }
        let controller = AVPictureInPictureController(contentSource: source(for: player))
        controller.delegate = self
        // Hides the skip buttons, which mean nothing for live video.
        controller.requiresLinearPlayback = true
        self.controller = controller
        Task {
            if await !controller.start(until: { isActive || self.controller == nil }) {
                self.controller = nil
            }
        }
    }

    func stop() { controller?.stopPictureInPicture() }
}

extension AVPictureInPictureController {
    /// A new controller takes a moment to be ready, and ignores being started too soon, so this
    /// keeps asking until the window begins to open. Returns false if it never does.
    @MainActor func start(until hasStarted: () -> Bool) async -> Bool {
        for _ in 0 ..< 10 {
            if isPictureInPicturePossible { startPictureInPicture() }
            try? await Task.sleep(for: .milliseconds(300))
            if hasStarted() { return true }
        }
        return false
    }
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
        controller = nil
        onStop()
    }

    func pictureInPictureControllerDidStopPictureInPicture(_: AVPictureInPictureController) {
        isActive = false
        controller = nil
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
