import CoreGraphics
import Observation

/// The camera being watched. It outlives the camera screen so picture-in-picture
/// can carry on while the user looks around the app.
@MainActor @Observable
final class LiveSession {
    let player: LivePlayer
    let pictureInPicture: PictureInPicture
    let talk: Talk
    /// The part of the picture the user has zoomed in on, from 0 to 1 each way.
    @ObservationIgnored var zoomedArea = CGRect.wholePicture
    @ObservationIgnored private(set) var isOnScreen = false
    @ObservationIgnored private var isInBackground = false
    @ObservationIgnored private var pendingStop: Task<Void, Never>?
    @ObservationIgnored private var interruptions: Task<Void, Never>?

    init(camera: Camera, client: FrigateClient) {
        player = LivePlayer(camera: camera, stream: camera.liveStreams.first, client: client)
        pictureInPicture = PictureInPicture(player: player)
        talk = Talk(player: player, client: client)
        pictureInPicture.onStart = { [weak self] in
            guard let self else { return }
            player.isAudioOnly = false
            // Its window can't be zoomed, so it opens on whatever they were looking at.
            player.crop = zoomedArea
        }
        pictureInPicture.onStop = { [weak self] in
            self?.player.crop = .wholePicture
            self?.stopIfUnseen()
        }
        interruptions = AudioSession.onInterruptionEnded { [weak self] in
            self?.player.resumeAfterInterruption()
        }
    }

    func appeared() {
        isOnScreen = true
        closePictureInPicture()
        player.start()
    }

    func disappeared() {
        isOnScreen = false
        talk.stop()
        stopIfUnseen()
    }

    func enteredBackground() {
        isInBackground = true
        talk.stop()
        // Leaving the app can open picture-in-picture, which takes a moment to report in.
        pendingStop = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { self?.settleInBackground() }
        }
    }

    func enteredForeground() {
        isInBackground = false
        pendingStop?.cancel()
        player.isAudioOnly = false
        if isOnScreen {
            closePictureInPicture()
            player.start()
        }
    }

    func end() {
        isOnScreen = false
        talk.stop()
        interruptions?.cancel()
        pictureInPicture.stop()
        stop()
    }

    /// The camera is on screen again, so a second copy would only be in the way.
    private func closePictureInPicture() {
        if pictureInPicture.isActive { pictureInPicture.stop() }
    }

    private func stopIfUnseen() {
        if !pictureInPicture.isActive, !isOnScreen || isInBackground { stop() }
    }

    /// Keeps listening through a locked screen, but only if sound was on.
    private func settleInBackground() {
        guard isInBackground, !pictureInPicture.isActive else { return }
        if isOnScreen, !player.isMuted, player.hasSound, player.state != .stopped {
            player.isAudioOnly = true
        } else {
            stop()
        }
    }

    private func stop() {
        player.stop()
        NowPlaying.clear(player)
    }
}
