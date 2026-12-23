import SwiftUI

/// One camera on the wall: live when it can be, with snapshots filling in until then.
struct CameraTile: View {
    let camera: Camera
    let client: FrigateClient
    let player: LivePlayer
    let onOpen: () -> Void
    let onToggleSound: () -> Void
    /// Stops snapshots while another screen covers the wall.
    var isPaused = false

    @Environment(\.scenePhase) private var scenePhase
    @State private var image: UIImage?
    @State private var isOffline = false

    private static let refreshInterval = Duration.seconds(5)

    private var isLive: Bool { player.state == .live }
    private var needsSnapshots: Bool { scenePhase == .active && !isPaused && !isLive }

    var body: some View {
        Button(action: onOpen) { picture }
            .buttonStyle(.plain)
            .accessibilityLabel(camera.displayName)
            .accessibilityValue(status)
            .accessibilityIdentifier("camera.\(camera.id)")
            .overlay(alignment: .bottomTrailing) {
                if player.stream != nil { soundButton }
            }
            .task(id: needsSnapshots) {
                while needsSnapshots, !Task.isCancelled {
                    await refresh()
                    try? await Task.sleep(for: Self.refreshInterval)
                }
            }
    }

    private var status: String {
        if isLive { return "Live" }
        if isOffline { return "Offline" }
        return image == nil ? "Loading" : "Snapshot"
    }

    private var picture: some View {
        Rectangle()
            .fill(.quaternary)
            .aspectRatio(camera.aspectRatio, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .opacity(isOffline && !isLive ? 0.5 : 1)
                } else if isOffline {
                    Image(systemName: "video.slash.fill")
                        .font(.title)
                        .foregroundStyle(.secondary)
                } else if !isLive {
                    ProgressView()
                }
            }
            .overlay {
                if player.stream != nil { VideoSurface(view: player.view) }
            }
            .clipShape(.rect(cornerRadius: 20))
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 6) {
                    Text(camera.displayName)
                    if isOffline, !isLive {
                        Text("Offline").foregroundStyle(.orange)
                    }
                }
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .glassSurface(in: .capsule)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .padding(8)
                // Leaves room for the sound button.
                .padding(.trailing, player.stream == nil ? 0 : 40)
            }
            .contentShape(.rect(cornerRadius: 20))
    }

    private var soundButton: some View {
        Button(action: onToggleSound) {
            Image(systemName: player.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.footnote)
                .foregroundStyle(player.isMuted ? AnyShapeStyle(.primary) : AnyShapeStyle(.tint))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 32, height: 32)
                .glassSurface(in: .circle, interactive: true)
                .padding(8)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .iconButtonText(
            "\(player.isMuted ? "Turn Sound On" : "Turn Sound Off"), \(camera.displayName)",
            symbol: player.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"
        )
        .accessibilityIdentifier("sound.\(camera.id)")
    }

    private func refresh() async {
        do {
            let snapshot = try await client.snapshot(of: camera, height: 480)
            guard let decoded = await UIImage(data: snapshot.data)?.byPreparingForDisplay() else {
                isOffline = true
                return
            }
            image = decoded
            isOffline = snapshot.isStale
        } catch {
            if !Task.isCancelled { isOffline = true }
        }
    }
}
