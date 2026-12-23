import MediaPlayer

/// Lock screen and Control Center controls for a camera whose sound is on.
@MainActor
enum NowPlaying {
    private static weak var player: LivePlayer?
    private static var hasCommands = false

    static func show(_ player: LivePlayer, isPlaying: Bool) {
        self.player = player
        addCommands()
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = [
            MPMediaItemPropertyTitle: player.camera.displayName,
            MPMediaItemPropertyArtist: "Spyglass",
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        center.playbackState = isPlaying ? .playing : .paused
    }

    /// Does nothing if another camera has taken over since.
    static func clear(_ player: LivePlayer) {
        guard self.player === player else { return }
        self.player = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }

    private static func addCommands() {
        guard !hasCommands else { return }
        hasCommands = true
        let center = MPRemoteCommandCenter.shared()
        // These can arrive on any thread.
        center.playCommand.addTarget { @Sendable _ in
            Task { @MainActor in player?.start() }
            return .success
        }
        for command in [center.pauseCommand, center.stopCommand] {
            command.addTarget { @Sendable _ in
                Task { @MainActor in player?.stop() }
                return .success
            }
        }
        center.togglePlayPauseCommand.addTarget { @Sendable _ in
            Task { @MainActor in
                guard let player else { return }
                player.state == .stopped ? player.start() : player.stop()
            }
            return .success
        }
    }
}
