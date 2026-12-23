import SwiftUI

/// The live wall, and the way in to each camera.
struct CamerasView: View {
    let client: FrigateClient

    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var cameras: [Camera] = []
    @State private var layouts: WallLayouts
    @State private var wall: LiveWall
    @State private var hasLoaded = false
    @State private var errorMessage: String?
    @State private var confirmsDisconnect = false
    @State private var editing: WallLayout?
    @State private var path: [Camera] = []
    @State private var session: LiveSession?
    @Namespace private var transition

    private static let spacing: CGFloat = 10

    init(client: FrigateClient) {
        self.client = client
        _layouts = State(initialValue: WallLayouts(server: client.server))
        _wall = State(initialValue: LiveWall(client: client))
    }

    private var shown: [Camera] { layouts.current.cameras(from: cameras) }

    var body: some View {
        NavigationStack(path: $path) {
            grid
                .overlay { placeholder }
                .navigationTitle(layouts.current.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
                .navigationDestination(for: Camera.self) { camera in
                    if let session, session.player.camera == camera {
                        CameraScreen(session: session, client: client)
                            .navigationTransition(.zoom(sourceID: camera.id, in: transition))
                    }
                }
        }
        .sheet(item: $editing) { layout in
            LayoutEditor(cameras: cameras, layouts: layouts, layout: layout)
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
        .task { await load() }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            if path.isEmpty { wall.resume() }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            session?.end()
            wall.end()
        }
        .onChange(of: path) { path.isEmpty ? wall.resume() : wall.pause() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: wall.enteredBackground()
            case .active: if path.isEmpty { wall.resume() }
            default: break
            }
        }
    }

    // MARK: - Grid

    private var grid: some View {
        GeometryReader { geometry in
            let area = CGSize(
                width: geometry.size.width - 2 * Self.spacing,
                height: geometry.size.height - 2 * Self.spacing
            )
            ScrollView {
                if let columns = layouts.current.columns {
                    tiles(Array(
                        repeating: GridItem(.flexible(), spacing: Self.spacing), count: columns
                    ))
                    .padding(Self.spacing)
                } else {
                    let fit = WallGrid.fitting(
                        shown.count, in: area,
                        aspectRatio: shown.map(\.aspectRatio).min() ?? 16 / 9,
                        spacing: Self.spacing
                    )
                    tiles(Array(
                        repeating: GridItem(.fixed(fit.tileWidth), spacing: Self.spacing),
                        count: fit.columns
                    ))
                    .padding(Self.spacing)
                    .frame(width: geometry.size.width)
                    .frame(minHeight: geometry.size.height)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .refreshable { await load() }
        }
        .ignoresSafeArea(.keyboard)
        .animation(.smooth, value: layouts.current)
        .background {
            // Picture-in-picture needs its video to stay somewhere in the app.
            if path.isEmpty, let session, session.pictureInPicture.isActive {
                VideoSurface(view: session.player.view)
                    .frame(width: 2, height: 2)
                    .opacity(0.01)
                    .accessibilityHidden(true)
            }
        }
    }

    private func tiles(_ columns: [GridItem]) -> some View {
        LazyVGrid(columns: columns, spacing: Self.spacing) {
            ForEach(shown) { camera in
                CameraTile(
                    camera: camera,
                    client: client,
                    player: wall.player(for: camera),
                    onOpen: { open(camera) },
                    onToggleSound: { toggleSound(camera) },
                    isPaused: !path.isEmpty
                )
                .matchedTransitionSource(id: camera.id, in: transition)
                .draggable(camera.id) {
                    Label(camera.displayName, systemImage: "video.fill").padding()
                }
                .dropDestination(for: String.self) { ids, _ in
                    guard let id = ids.first, shown.contains(where: { $0.id == id }) else {
                        return false
                    }
                    var layout = layouts.current
                    layout.move(id, onto: camera.id, from: cameras)
                    layouts.save(layout)
                    return true
                }
                .onAppear { wall.appeared(camera) }
                .onDisappear { wall.disappeared(camera) }
            }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Menu("Layouts", systemImage: "rectangle.grid.2x2") {
                Picker("Layout", selection: $layouts.selectedID) {
                    ForEach(layouts.layouts) { Text($0.name).tag($0.id) }
                }
                Divider()
                Button("Edit This Layout", systemImage: "slider.horizontal.3") {
                    editing = layouts.current
                }
                Button("New Layout", systemImage: "plus") {
                    editing = WallLayout(name: "", cameraIDs: shown.map(\.id))
                }
            }
            .disabled(cameras.isEmpty)
            .accessibilityIdentifier("wall.layouts")
        }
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

    @ViewBuilder private var placeholder: some View {
        if shown.isEmpty {
            if let errorMessage {
                ContentUnavailableView {
                    Label("Can't Load Cameras", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("Try Again") { Task { await load() } }
                        .glassButton(prominent: true)
                    Button("Disconnect") { confirmsDisconnect = true }
                        .glassButton()
                }
            } else if hasLoaded {
                ContentUnavailableView(
                    "No Cameras",
                    systemImage: "video.slash",
                    description: Text(cameras.isEmpty
                        ? "Cameras you enable in Frigate will appear here."
                        : "The cameras in this layout aren't available. Choose another layout.")
                )
            } else {
                ProgressView()
            }
        }
    }

    // MARK: - Actions

    /// Reuses the current player if this camera is already in picture-in-picture, and
    /// carries on with sound if it was playing on the wall.
    private func open(_ camera: Camera) {
        let wasAudible = !wall.player(for: camera).isMuted
        wall.muteAll()
        if session?.player.camera != camera {
            session?.end()
            let session = LiveSession(camera: camera, client: client)
            session.pictureInPicture.onRestore = { if path.isEmpty { path = [camera] } }
            self.session = session
        }
        if wasAudible { session?.player.isMuted = false }
        if path.isEmpty { path = [camera] }
    }

    private func toggleSound(_ camera: Camera) {
        // Picture-in-picture may be playing sound over the wall.
        session?.player.isMuted = true
        wall.toggleSound(camera)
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
