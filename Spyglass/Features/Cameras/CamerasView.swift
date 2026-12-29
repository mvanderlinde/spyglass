import SwiftUI

/// The live wall, and the way in to each camera.
struct CamerasView: View {
    let client: FrigateClient

    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.openURL) private var openURL
    @State private var cameras: [Camera] = []
    @State private var layouts: WallLayouts
    @State private var wall: LiveWall
    @State private var hasLoaded = false
    @State private var error: FrigateError?
    @State private var sheet: SheetKind?
    @State private var columnVisibility = NavigationSplitViewVisibility.detailOnly
    @State private var compactColumn = NavigationSplitViewColumn.detail
    @State private var confirmsRemoval = false
    @State private var path: [Camera] = []
    @State private var session: LiveSession?
    @Namespace private var transition

    private static let spacing: CGFloat = 10

    private enum SheetKind: Identifiable {
        case layout(WallLayout), connection, newServer, about
        var id: String {
            switch self {
            case .layout(let layout): layout.id.uuidString
            case .connection: "connection"
            case .newServer: "newServer"
            case .about: "about"
            }
        }
    }

    init(client: FrigateClient) {
        self.client = client
        _layouts = State(initialValue: WallLayouts(server: client.server))
        _wall = State(initialValue: LiveWall(client: client))
    }

    private var isDemo: Bool { client.server.isDemo }
    private var shown: [Camera] { layouts.current.cameras(from: cameras) }

    var body: some View {
        Group {
            // Goes by device, because swapping these when a window is resized would stop the video.
            if UIDevice.current.userInterfaceIdiom == .pad {
                NavigationSplitView(
                    columnVisibility: $columnVisibility, preferredCompactColumn: $compactColumn
                ) {
                    CameraSidebar(
                        title: model.servers.count > 1 ? client.server.displayName : "Spyglass",
                        layouts: layouts, cameras: cameras, selection: sidebarSelection,
                        onSelect: select,
                        onEdit: { sheet = .layout($0) }, onNew: newLayout
                    )
                } detail: {
                    wallAndCamera
                }
                .navigationSplitViewStyle(.balanced)
            } else {
                wallAndCamera
            }
        }
        .sheet(item: $sheet) { kind in
            switch kind {
            case .layout(let layout):
                LayoutEditor(cameras: cameras, layouts: layouts, layout: layout)
            case .connection:
                SetupView(purpose: .editing(client.server))
                    .presentationDragIndicator(.visible)
            case .newServer:
                SetupView(purpose: .another)
                    .presentationDragIndicator(.visible)
            case .about:
                AboutView(client: client)
            }
        }
        .confirmationDialog(
            isDemo ? "Leave the demo?" : "Remove \(client.server.displayName)?",
            isPresented: $confirmsRemoval,
            titleVisibility: .visible
        ) {
            Button(isDemo ? "Leave Demo" : "Remove Server", role: .destructive) { model.removeCurrent() }
        } message: {
            Text(isDemo
                ? "You can then connect to your own Frigate server."
                : "The saved address and login will be removed from this device.")
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await load()
            // The server or network may only be away for a moment.
            while let error, error.isTemporary, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { await load() }
            }
        }
        .onAppear {
            if path.isEmpty { wall.resume() }
        }
        .onDisappear {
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

    private var wallAndCamera: some View {
        NavigationStack(path: $path) {
            grid
                .overlay { placeholder }
                .navigationTitle(layouts.current.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
                .navigationDestination(for: Camera.self) { camera in
                    if let session, session.player.camera == camera {
                        CameraScreen(session: session, client: client)
                            .id(camera.id)
                            .navigationTransition(.zoom(sourceID: camera.id, in: transition))
                    }
                }
        }
    }

    private var sidebarSelection: SidebarItem? {
        // In a narrow window the sidebar is a page of links, with nothing selected.
        if sizeClass == .compact { return nil }
        return path.first.map { .camera($0.id) } ?? .layout(layouts.current.id)
    }

    private func select(_ item: SidebarItem) {
        switch item {
        case .layout(let id):
            path = []
            layouts.selectedID = id
        case .camera(let id):
            if let camera = cameras.first(where: { $0.id == id }) { open(camera) }
        }
        compactColumn = .detail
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
                    sheet = .layout(layouts.current)
                }
                Button("New Layout", systemImage: "plus", action: newLayout)
            }
            .disabled(cameras.isEmpty)
            .accessibilityIdentifier("wall.layouts")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu("Server", systemImage: "server.rack") {
                if model.servers.count > 1 {
                    Picker("Switch Server", selection: Binding(
                        get: { client.server.id },
                        set: { id in
                            guard id != client.server.id else { return }
                            if let server = model.servers.first(where: { $0.id == id }) { model.show(server) }
                        }
                    )) {
                        ForEach(model.servers) { Text($0.displayName).tag($0.id) }
                    }
                    .pickerStyle(.inline)
                }
                Section(model.servers.count > 1 ? "" : client.server.displayName) {
                    Button("Reload Cameras", systemImage: "arrow.clockwise") {
                        Task { await load() }
                    }
                    if !isDemo {
                        Button("Edit Connection", systemImage: "network") { sheet = .connection }
                    }
                    Button("Add Server", systemImage: "plus") { sheet = .newServer }
                    Button(isDemo ? "Leave Demo" : "Remove Server", systemImage: "trash", role: .destructive) {
                        confirmsRemoval = true
                    }
                }
                Button("About Spyglass", systemImage: "info.circle") { sheet = .about }
            }
        }
    }

    @ViewBuilder private var placeholder: some View {
        if shown.isEmpty {
            if let error {
                ContentUnavailableView {
                    Label("Can't Load Cameras", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error.localizedDescription)
                } actions: {
                    if error == .noLocalNetwork {
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                openURL(url)
                            }
                        }
                        .glassButton(prominent: true)
                    }
                    Button("Try Again") { Task { await load() } }
                        .glassButton(prominent: !error.needsNewConnection && error != .noLocalNetwork)
                    Button("Edit Connection") { sheet = .connection }
                        .glassButton(prominent: error.needsNewConnection)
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
        if path != [camera] { path = [camera] }
    }

    private func newLayout() {
        sheet = .layout(WallLayout(name: "", cameraIDs: shown.map(\.id)))
    }

    private func toggleSound(_ camera: Camera) {
        // Picture-in-picture may be playing sound over the wall.
        session?.player.isMuted = true
        wall.toggleSound(camera)
    }

    private func load() async {
        do {
            let loaded = try await client.cameras()
            error = nil
            hasLoaded = true
            guard loaded != cameras else { return }
            cameras = loaded
            // A camera whose stream changed has a new player that needs starting.
            if path.isEmpty, scenePhase == .active { wall.resume() }
        } catch is CancellationError {
            return
        } catch {
            self.error = error as? FrigateError ?? .unreachable(error.localizedDescription)
        }
    }
}
