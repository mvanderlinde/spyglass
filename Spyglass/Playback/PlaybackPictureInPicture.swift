import AVKit
import Observation

/// Floats a recording above other apps.
@MainActor @Observable
final class PlaybackPictureInPicture: NSObject {
    let isSupported = AVPictureInPictureController.isPictureInPictureSupported()
    private(set) var isActive = false

    @ObservationIgnored private let layer: AVPlayerLayer
    /// Only exists while the window is open, so that iOS can't open it unasked.
    @ObservationIgnored private var controller: AVPictureInPictureController?

    init(layer: AVPlayerLayer) {
        self.layer = layer
        super.init()
    }

    func toggle() {
        if isActive { return stop() }
        guard controller == nil, let controller = AVPictureInPictureController(playerLayer: layer) else { return }
        controller.delegate = self
        self.controller = controller
        Task {
            if await !controller.start(until: { isActive || self.controller == nil }) {
                self.controller = nil
            }
        }
    }

    func stop() { controller?.stopPictureInPicture() }
}

extension PlaybackPictureInPicture: @preconcurrency AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerWillStartPictureInPicture(_: AVPictureInPictureController) {
        isActive = true
    }

    func pictureInPictureController(
        _: AVPictureInPictureController, failedToStartPictureInPictureWithError _: any Error
    ) {
        isActive = false
        controller = nil
    }

    func pictureInPictureControllerDidStopPictureInPicture(_: AVPictureInPictureController) {
        isActive = false
        controller = nil
    }

    func pictureInPictureController(
        _: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler
            completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(true)
    }
}
