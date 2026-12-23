import SwiftUI

/// One camera, full screen and live.
struct CameraView: View {
    let session: LiveSession
    let client: FrigateClient
    let onShowRecordings: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @State private var showsControls = true
    @State private var poster: UIImage?
    @State private var alarm = AlarmSettings()
    @State private var showsAlarmSettings = false

    private var player: LivePlayer { session.player }
    private var camera: Camera { player.camera }
    private var hasLiveVideo: Bool { !camera.liveStreams.isEmpty }

    var body: some View {
        ZoomableView(onTap: { withAnimation(.smooth) { showsControls.toggle() } }) {
            ZStack {
                if let poster {
                    Image(uiImage: poster).resizable().scaledToFit()
                }
                if hasLiveVideo { VideoSurface(view: player.view) }
            }
            .aspectRatio(camera.aspectRatio, contentMode: .fit)
        }
        .fillsScreenBesideSidebar()
        .accessibilityElement()
        .accessibilityLabel(camera.displayName)
        .accessibilityValue(status.text)
        .accessibilityIdentifier("live.video")
        .accessibilityAction(named: showsControls ? "Hide Controls" : "Show Controls") {
            showsControls.toggle()
        }
        .overlay(alignment: .bottom) {
            if showsControls { controls.transition(.opacity) }
        }
        .navigationTitle(camera.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                StatusBadge(text: status.text, color: status.color)
            }
        }
        .toolbarVisibility(showsControls ? .visible : .hidden, for: .navigationBar)
        .statusBarHidden(!showsControls)
        .persistentSystemOverlays(showsControls ? .automatic : .hidden)
        .onAppear { session.appeared() }
        .onDisappear { session.disappeared() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: session.enteredBackground()
            case .active: session.enteredForeground()
            default: break
            }
        }
        .task(id: scenePhase) { await loadPoster() }
        .onAppear { alarm = .load(for: camera, on: client.server) }
        .sheet(isPresented: $showsAlarmSettings) {
            AlarmSettingsView(camera: camera, server: client.server, settings: $alarm)
        }
    }

    private var status: (text: String, color: Color) {
        guard hasLiveVideo else { return ("Snapshots", .yellow) }
        return switch player.state {
        case .live: ("Live", .red)
        case .connecting: ("Connecting", .yellow)
        case .reconnecting: ("Reconnecting", .orange)
        case .stopped: ("Paused", .gray)
        }
    }

    private var controls: some View {
        VStack(spacing: 12) {
            if case .reconnecting(let reason) = player.state {
                Text(reason)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .glassSurface(in: .rect(cornerRadius: 18))
            }
            if player.isMissingSound {
                Label("No sound from this camera", systemImage: "speaker.slash.fill")
                    .font(.footnote)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .glassSurface(in: .capsule)
            }
            GlassGroup(spacing: 16) {
                HStack(spacing: 16) {
                    ControlButton(
                        title: "Recordings", symbol: "clock.arrow.circlepath", isOn: false,
                        action: onShowRecordings
                    )
                    .accessibilityIdentifier("live.recordings")
                    if hasLiveVideo {
                        ControlButton(
                            title: player.isMuted ? "Turn Sound On" : "Turn Sound Off",
                            symbol: player.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                            isOn: !player.isMuted
                        ) { player.isMuted.toggle() }
                            .keyboardShortcut("m", modifiers: [])
                            .accessibilityIdentifier("live.sound")
                        ControlButton(
                            title: "Picture in Picture",
                            symbol: session.pictureInPicture.isActive ? "pip.exit" : "pip.enter",
                            isOn: session.pictureInPicture.isActive
                        ) { session.pictureInPicture.toggle() }
                            .disabled(!session.pictureInPicture.isPossible)
                            .accessibilityIdentifier("live.pip")
                        ControlButton(
                            title: alarm.isOn ? "Alarm, On" : "Alarm, Off",
                            symbol: alarm.isOn ? "bell.fill" : "bell.slash",
                            isOn: alarm.isOn
                        ) { showsAlarmSettings = true }
                            .accessibilityIdentifier("live.alarm")
                    }
                }
            }
        }
        .padding()
    }

    /// Fills the screen until video arrives, and stands in for cameras without it.
    private func loadPoster() async {
        guard scenePhase == .active else { return }
        repeat {
            if let snapshot = try? await client.snapshot(of: camera, height: 1080) {
                poster = await UIImage(data: snapshot.data)?.byPreparingForDisplay()
            }
            try? await Task.sleep(for: .seconds(1))
        } while !hasLiveVideo && !Task.isCancelled
    }
}

/// Shows a player's video.
struct VideoSurface: UIViewRepresentable {
    let view: LiveVideoView

    /// The player's view moves between hosts, so each screen gets its own container.
    func makeUIView(context: Context) -> UIView {
        let host = UIView()
        host.isUserInteractionEnabled = false
        view.frame = host.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.addSubview(view)
        return host
    }

    func updateUIView(_ host: UIView, context: Context) {}
}

private struct StatusBadge: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text).font(.subheadline.weight(.semibold))
        }
        .fixedSize()
        .padding(.horizontal, 8)
        .accessibilityElement(children: .combine)
    }
}

private struct ControlButton: View {
    let title: String
    let symbol: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 60, height: 60)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassSurface(in: .circle, interactive: true)
        .iconButtonText(title, symbol: symbol)
    }
}
