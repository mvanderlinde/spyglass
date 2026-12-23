import AVFoundation
import Observation

/// The camera being watched. It outlives the camera screen so picture-in-picture
/// can carry on while the user looks around the app.
@MainActor @Observable
final class LiveSession {
    let player: LivePlayer
    let pictureInPicture: PictureInPicture
    @ObservationIgnored private(set) var isOnScreen = false
    @ObservationIgnored private var isInBackground = false
    @ObservationIgnored private var pendingStop: Task<Void, Never>?
    @ObservationIgnored private var interruptions: Task<Void, Never>?

    init(camera: Camera, client: FrigateClient) {
        player = LivePlayer(camera: camera, client: client)
        pictureInPicture = PictureInPicture(player: player)
        pictureInPicture.onStart = { [weak self] in self?.player.isAudioOnly = false }
        pictureInPicture.onStop = { [weak self] in self?.stopIfUnseen() }
        interruptions = Task { [weak self] in
            let ended = NotificationCenter.default
                .notifications(named: AVAudioSession.interruptionNotification)
                .compactMap { $0.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt }
                .filter { $0 == AVAudioSession.InterruptionType.ended.rawValue }
            for await _ in ended { self?.resumeAfterInterruption() }
        }
    }

    func appeared() {
        isOnScreen = true
        player.start()
    }

    func disappeared() {
        isOnScreen = false
        stopIfUnseen()
    }

    func enteredBackground() {
        isInBackground = true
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
        if isOnScreen { player.start() }
    }

    func end() {
        isOnScreen = false
        interruptions?.cancel()
        pictureInPicture.stop()
        stop()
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

    /// Picks sound back up after a phone call or alarm.
    private func resumeAfterInterruption() {
        guard !player.isMuted, player.state != .stopped else { return }
        player.stop()
        player.start()
    }
}
