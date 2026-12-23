import SwiftUI

/// A camera's latest snapshot, refreshed while it's on screen.
struct CameraTile: View {
    let camera: Camera
    let client: FrigateClient
    /// Stops refreshing while another screen covers it.
    var isPaused = false

    @Environment(\.scenePhase) private var scenePhase
    @State private var image: UIImage?
    @State private var isOffline = false

    private static let refreshInterval = Duration.seconds(5)

    var body: some View {
        Rectangle()
            .fill(.quaternary)
            .aspectRatio(camera.aspectRatio, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .opacity(isOffline ? 0.5 : 1)
                } else if isOffline {
                    Image(systemName: "video.slash.fill")
                        .font(.title)
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            }
            .clipShape(.rect(cornerRadius: 24))
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 8) {
                    Text(camera.displayName)
                    if isOffline {
                        Text("Offline").foregroundStyle(.orange)
                    }
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .glassEffect(.regular, in: .capsule)
                .padding(12)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(camera.displayName)
            .accessibilityValue(isOffline ? "Offline" : (image == nil ? "Loading" : "Snapshot"))
            .task(id: scenePhase == .active && !isPaused) {
                guard scenePhase == .active, !isPaused else { return }
                while !Task.isCancelled {
                    await refresh()
                    try? await Task.sleep(for: Self.refreshInterval)
                }
            }
    }

    private func refresh() async {
        do {
            let snapshot = try await client.snapshot(of: camera, height: 720)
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
