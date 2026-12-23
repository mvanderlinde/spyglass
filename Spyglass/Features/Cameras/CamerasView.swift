import SwiftUI

struct CamerasView: View {
    let client: FrigateClient

    @Environment(AppModel.self) private var model
    @State private var cameras: [Camera] = []
    @State private var hasLoaded = false
    @State private var errorMessage: String?
    @State private var confirmsDisconnect = false

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 320), spacing: 16)],
                    spacing: 16
                ) {
                    ForEach(cameras) { camera in
                        CameraTile(camera: camera, client: client)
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
                Button("Disconnect", role: .destructive) { model.disconnect() }
            } message: {
                Text("The saved address and login will be removed from this device.")
            }
            .refreshable { await load() }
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
