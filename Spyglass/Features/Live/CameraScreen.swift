import SwiftUI

/// One camera, switching between live and recorded video.
struct CameraScreen: View {
    let session: LiveSession
    let client: FrigateClient

    @State private var playback: Playback?

    var body: some View {
        Group {
            if let playback {
                PlaybackView(playback: playback, onLive: goLive)
            } else {
                CameraView(session: session, client: client, onShowRecordings: showRecordings)
            }
        }
        .onDisappear {
            playback?.end()
            playback = nil
        }
    }

    private func showRecordings() {
        if session.pictureInPicture.isActive { session.pictureInPicture.stop() }
        let playback = Playback(
            camera: session.player.camera, client: client,
            at: Playback.now - 60, isMuted: session.player.isMuted
        )
        playback.onCaughtUp = goLive
        self.playback = playback
    }

    private func goLive() {
        guard let playback else { return }
        session.player.isMuted = playback.isMuted
        playback.end()
        self.playback = nil
    }
}
