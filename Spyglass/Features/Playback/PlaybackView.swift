import SwiftUI

/// A camera's recordings, with a timeline to move through them.
struct PlaybackView: View {
    let playback: Playback
    let onLive: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @State private var showsControls = true

    private var date: Date { Date(timeIntervalSince1970: playback.position) }

    var body: some View {
        ZoomableView(onTap: { withAnimation(.smooth) { showsControls.toggle() } }) {
            RecordedVideoSurface(view: playback.view)
                .overlay {
                    if let preview = playback.preview {
                        Image(uiImage: preview).resizable().scaledToFit()
                    }
                }
                .aspectRatio(playback.camera.aspectRatio, contentMode: .fit)
        }
        .fillsScreenBesideSidebar()
        .accessibilityElement()
        .accessibilityLabel(playback.camera.displayName)
        .accessibilityValue(status)
        .accessibilityIdentifier("playback.video")
        .accessibilityAction(named: showsControls ? "Hide Controls" : "Show Controls") {
            showsControls.toggle()
        }
        .overlay { message }
        .overlay(alignment: .bottom) {
            if showsControls { panel.transition(.opacity) }
        }
        .navigationTitle(playback.camera.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Go Live", action: onLive)
                    .accessibilityIdentifier("playback.live")
            }
        }
        .toolbarVisibility(showsControls ? .visible : .hidden, for: .navigationBar)
        .statusBarHidden(!showsControls)
        .persistentSystemOverlays(showsControls ? .automatic : .hidden)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { playback.enteredForeground() }
        }
        .task(id: scenePhase) {
            // Keeps the newest part of the timeline growing.
            guard scenePhase == .active else { return }
            await playback.store.loadDays()
            while !Task.isCancelled {
                _ = try? await playback.store.hour(RecordedHour.index(of: Playback.now))
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    private var status: String {
        if playback.isScrubbing { return "Scrubbing" }
        return switch playback.status {
        case .loading: "Loading"
        case .ready: playback.isPlaying ? "Playing" : "Paused"
        case .failed(let reason): reason
        }
    }

    @ViewBuilder private var message: some View {
        if case .failed(let reason) = playback.status, !playback.isScrubbing {
            VStack(spacing: 12) {
                Text(reason).multilineTextAlignment(.center)
                Button("Try Again") { playback.seek(to: playback.position) }.glassButton()
            }
            .padding(20)
            .glassSurface(in: .rect(cornerRadius: 24))
            .padding()
        } else if playback.status == .loading, !playback.isScrubbing {
            ProgressView().controlSize(.large).allowsHitTesting(false)
        }
    }

    // MARK: - Controls

    private var panel: some View {
        VStack(spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    dayMenu
                    Spacer()
                    time
                }
                VStack {
                    dayMenu
                    time
                }
            }
            RecordingTimeline(playback: playback)
            HStack(spacing: 0) {
                speedMenu
                Spacer(minLength: 0)
                button("Back 10 Seconds", "gobackward.10") { playback.skip(-10) }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                button(playback.isPlaying ? "Pause" : "Play",
                       playback.isPlaying ? "pause.fill" : "play.fill", font: .title) {
                    playback.togglePlaying()
                }
                .keyboardShortcut(.space, modifiers: [])
                .accessibilityIdentifier("playback.play")
                button("Forward 10 Seconds", "goforward.10") { playback.skip(10) }
                    .keyboardShortcut(.rightArrow, modifiers: [])
                Spacer(minLength: 0)
                button(playback.isMuted ? "Turn Sound On" : "Turn Sound Off",
                       playback.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill") {
                    playback.isMuted.toggle()
                }
                .keyboardShortcut("m", modifiers: [])
                button("Picture in Picture",
                       playback.pictureInPicture.isActive ? "pip.exit" : "pip.enter") {
                    playback.pictureInPicture.toggle()
                }
                .disabled(!playback.pictureInPicture.isSupported || playback.status != .ready)
            }
        }
        .padding(16)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .frame(maxWidth: 720)
        .glassSurface(in: .rect(cornerRadius: 28))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private var time: some View {
        Text(date, format: .dateTime.hour().minute().second())
            .font(.title3.weight(.semibold).monospacedDigit())
            .lineLimit(1)
            .accessibilityIdentifier("playback.time")
    }

    /// Goes to the same time on another day.
    private var dayMenu: some View {
        Menu {
            ForEach(playback.store.days, id: \.self) { day in
                Button(Self.name(of: day)) { playback.seek(to: time(on: day)) }
            }
        } label: {
            HStack(spacing: 4) {
                Text(Self.name(of: date)).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.caption)
            }
            .font(.headline)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(playback.store.days.isEmpty)
        .accessibilityIdentifier("playback.day")
    }

    private var speedMenu: some View {
        Menu {
            Picker("Speed", selection: Bindable(playback).speed) {
                ForEach([Float(0.5), 1, 2], id: \.self) { Text(Self.label(for: $0)).tag($0) }
            }
        } label: {
            Text(Self.label(for: playback.speed))
                .font(.headline.monospacedDigit())
                .frame(minWidth: 88, minHeight: 44, alignment: .leading)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityLabel("Speed")
        .accessibilityValue(Self.label(for: playback.speed))
    }

    private func button(
        _ title: String, _ symbol: String, font: Font = .title3, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(font)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .iconButtonText(title, symbol: symbol)
    }

    private func time(on day: Date) -> Double {
        let time = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
        let moved = Calendar.current.date(
            bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: time.second ?? 0, of: day
        )
        return (moved ?? day).timeIntervalSince1970
    }

    private static func label(for speed: Float) -> String { "\(speed.formatted())×" }

    private static func name(of day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return "Today" }
        if Calendar.current.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }
}

private struct RecordedVideoSurface: UIViewRepresentable {
    let view: RecordedVideoView
    func makeUIView(context: Context) -> RecordedVideoView { view }
    func updateUIView(_ view: RecordedVideoView, context: Context) {}
}
