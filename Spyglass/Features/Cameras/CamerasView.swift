import SwiftUI

struct CamerasView: View {
    let client: FrigateClient

    @Environment(AppModel.self) private var model
    @State private var cameras: [Camera] = []
    @State private var hasLoaded = false
    @State private var errorMessage: String?
    @State private var confirmsDisconnect = false
    @State private var path: [Camera] = []
    @State private var session: LiveSession?
    @Namespace private var transition

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 320), spacing: 16)],
                    spacing: 16
                ) {
                    ForEach(cameras) { camera in
                        Button { open(camera) } label: {
                            CameraTile(
                                camera: camera, client: client, isPaused: !path.isEmpty
                            )
                        }
                        .buttonStyle(.plain)
                        .matchedTransitionSource(id: camera.id, in: transition)
                        .accessibilityIdentifier("camera.\(camera.id)")
                    }
                }
                .padding(.horizontal)
            }
            .overlay { placeholder }
            .navigationTitle("Cameras")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Server", systemImage: "server.rack") {
                        Section(client.server.displayName) {
                            Button("Reload Cameras", systemImage: "arrow.clockwise") {
                                Task { await load() }
                            }
                            Button("Disconnect", systemImage: "xmark.circle", role: .destructive) {
                                confirmsDisconnect = true
                            }
                        }
                    }
                }
            }
            .confirmationDialog(
                "Disconnect from \(client.server.displayName)?",
                isPresented: $confirmsDisconnect,
                titleVisibility: .visible
            ) {
                Button("Disconnect", role: .destructive) {
                    session?.end()
                    model.disconnect()
                }
            } message: {
                Text("The saved address and login will be removed from this device.")
            }
            .refreshable { await load() }
            .navigationDestination(for: Camera.self) { camera in
                if let session, session.player.camera == camera {
                    CameraView(session: session, client: client)
                        .navigationTransition(.zoom(sourceID: camera.id, in: transition))
                }
            }
        }
        .task(id: ObjectIdentifier(client)) { await load() }
    }

    @ViewBuilder private var placeholder: some View {
        if cameras.isEmpty {
            if let errorMessage {
                ContentUnavailableView {
                    Label("Can't Load Cameras", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("Try Again") { Task { await load() } }
                        .buttonStyle(.glassProminent)
                    Button("Disconnect") { confirmsDisconnect = true }
                        .buttonStyle(.glass)
                }
            } else if hasLoaded {
                ContentUnavailableView(
                    "No Cameras",
                    systemImage: "video.slash",
                    description: Text("Cameras you enable in Frigate will appear here.")
                )
            } else {
                ProgressView()
            }
        }
    }

    /// Reuses the current player if this camera is already in picture-in-picture.
    private func open(_ camera: Camera) {
        if session?.player.camera != camera {
            session?.end()
            let session = LiveSession(camera: camera, client: client)
            session.pictureInPicture.onRestore = { if path.isEmpty { path = [camera] } }
            self.session = session
        }
        if path.isEmpty { path = [camera] }
    }

    private func load() async {
        do {
            cameras = try await client.cameras()
            errorMessage = nil
            hasLoaded = true
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
