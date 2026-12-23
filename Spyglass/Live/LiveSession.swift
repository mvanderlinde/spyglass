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

    init(camera: Camera, client: FrigateClient) {
        player = LivePlayer(camera: camera, client: client)
        pictureInPicture = PictureInPicture(player: player)
        pictureInPicture.onStop = { [weak self] in self?.stopIfUnseen() }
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
            if !Task.isCancelled { self?.stopIfUnseen() }
        }
    }

    func enteredForeground() {
        isInBackground = false
        pendingStop?.cancel()
        if isOnScreen { player.start() }
    }

    func end() {
        isOnScreen = false
        pictureInPicture.stop()
        player.stop()
    }

    private func stopIfUnseen() {
        if !pictureInPicture.isActive, !isOnScreen || isInBackground { player.stop() }
    }
}
