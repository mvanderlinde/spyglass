import SwiftUI

/// One camera, full screen and live.
struct CameraView: View {
    let session: LiveSession
    let client: FrigateClient
    let onShowRecordings: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var showsControls = true
    @State private var poster: UIImage?
    @State private var alarm = AlarmSettings()
    @State private var showsAlarmSettings = false

    private var player: LivePlayer { session.player }
    private var talk: Talk { session.talk }
    private var camera: Camera { player.camera }
    private var hasLiveVideo: Bool { !camera.liveStreams.isEmpty }

    var body: some View {
        ZoomableView(
            onTap: { withAnimation(.smooth) { showsControls.toggle() } },
            onZoom: { session.zoomedArea = $0.area(of: camera.aspectRatio, in: $1) }
        ) {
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
        .task(id: player.state == .live) {
            if player.state == .live { await talk.checkAvailability() }
        }
        .alert("Microphone Is Off", isPresented: Bindable(talk).isMicrophoneBlocked) {
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("To talk through your cameras, turn on the microphone for Spyglass in Settings.")
        }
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
            talkStatus
            GlassGroup(spacing: 10) {
                HStack(spacing: 10) {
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
                        if talk.isAvailable { TalkButton(talk: talk) }
                        ControlButton(
                            title: "Picture in Picture",
                            symbol: session.pictureInPicture.isActive ? "pip.exit" : "pip.enter",
                            isOn: session.pictureInPicture.isActive
                        ) { session.pictureInPicture.toggle() }
                            .disabled(!session.pictureInPicture.isSupported
                                || player.state != .live && !session.pictureInPicture.isActive)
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

    @ViewBuilder
    private var talkStatus: some View {
        let label: Label<Text, Image>? = switch talk.state {
        case .talking: Label("Talking", systemImage: "mic.fill")
        case .connecting: Label("Connecting", systemImage: "ellipsis")
        case .idle: talk.notice.map { Label($0, systemImage: "mic") }
        }
        if let label {
            label
                .font(.footnote.weight(.semibold))
                .foregroundStyle(talk.state == .talking ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .glassSurface(in: .rect(cornerRadius: 18))
                .accessibilityIdentifier("live.talkStatus")
        }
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

/// Talks for as long as it's held, so the microphone can't be left on by mistake.
private struct TalkButton: View {
    let talk: Talk

    /// Unlike a gesture's end, this also resets if iOS interrupts the touch.
    @GestureState private var isPressed = false

    var body: some View {
        let isOn = talk.state != .idle
        Image(systemName: isOn ? "mic.fill" : "mic")
            .font(.title2)
            .foregroundStyle(talk.state == .talking ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
            .frame(width: 60, height: 60)
            .contentShape(.circle)
            .glassSurface(in: .circle, interactive: true)
            .gesture(
                DragGesture(minimumDistance: 0).updating($isPressed) { _, pressed, _ in pressed = true }
            )
            .onChange(of: isPressed) { isPressed ? talk.begin() : talk.end() }
            .onDisappear { talk.stop() }
            .sensoryFeedback(.impact, trigger: talk.state) { $1 == .talking }
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .iconButtonText(isOn ? "Stop Talking" : "Talk", symbol: "mic")
            .accessibilityHint(isOn ? "" : "Turns the microphone on until you stop it")
            // Holding a button is awkward with VoiceOver, so there it switches on and off.
            .accessibilityAction { isOn ? talk.end() : talk.begin() }
            .accessibilityIdentifier("live.talk")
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
