import Observation

/// Plays every camera on the wall, with sound from at most one.
@MainActor @Observable
final class LiveWall {
    @ObservationIgnored private let client: FrigateClient
    @ObservationIgnored private var players: [String: LivePlayer] = [:]
    @ObservationIgnored private var visible: [String] = []
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var starting: Task<Void, Never>?
    @ObservationIgnored private var interruptions: Task<Void, Never>?

    /// Opening every stream at once makes them all stall, so they start in turn.
    private static let startInterval = Duration.milliseconds(400)

    init(client: FrigateClient) {
        self.client = client
        interruptions = AudioSession.onInterruptionEnded { [weak self] in
            self?.audible?.resumeAfterInterruption()
        }
    }

    func player(for camera: Camera) -> LivePlayer {
        if let player = players[camera.id], player.camera == camera { return player }
        players[camera.id]?.stop()
        let player = LivePlayer(camera: camera, stream: camera.wallStream, client: client)
        players[camera.id] = player
        return player
    }

    private var audible: LivePlayer? { players.values.first { !$0.isMuted } }

    // MARK: - What's on screen

    func appeared(_ camera: Camera) {
        if !visible.contains(camera.id) { visible.append(camera.id) }
        startVisible()
    }

    func disappeared(_ camera: Camera) {
        visible.removeAll { $0 == camera.id }
        // Keep listening to a camera that has only scrolled out of view.
        if let player = players[camera.id], player.isMuted || !isRunning { player.stop() }
    }

    func resume() {
        isRunning = true
        audible?.isAudioOnly = false
        startVisible()
    }

    func pause() {
        isRunning = false
        starting?.cancel()
        for player in players.values { player.stop() }
    }

    /// Drops the pictures but keeps any sound going, as when the screen locks.
    func enteredBackground() {
        guard isRunning else { return }
        starting?.cancel()
        for player in players.values {
            if !player.isMuted, player.hasSound, player.state != .stopped {
                player.isAudioOnly = true
            } else {
                player.stop()
            }
        }
    }

    func end() {
        pause()
        interruptions?.cancel()
        muteAll()
        players = [:]
    }

    private func startVisible() {
        guard isRunning else { return }
        starting?.cancel()
        starting = Task { [weak self] in
            while let self, let next = visible.lazy.compactMap({ self.players[$0] })
                .first(where: { $0.canStart }) {
                next.start()
                try? await Task.sleep(for: Self.startInterval)
                if Task.isCancelled { return }
            }
        }
    }

    // MARK: - Sound

    func toggleSound(_ camera: Camera) {
        let player = player(for: camera)
        let turnOn = player.isMuted
        muteAll()
        player.isMuted = !turnOn
    }

    func muteAll() {
        for player in players.values where !player.isMuted {
            player.isMuted = true
        }
    }
}
