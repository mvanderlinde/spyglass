import SwiftUI

/// Connects to a server, or changes how one is reached.
struct SetupView: View {
    enum Purpose: Equatable { case first, another, editing(FrigateServer) }

    var purpose = Purpose.first

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    @State private var name = ""
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var needsLogin = false
    @State private var isConnecting = false
    @State private var error: FrigateError?
    @State private var errorMessage: String?
    @State private var pendingFingerprint: String?
    @FocusState private var focus: Field?

    private enum Field { case name, address, username, password }

    private var editing: FrigateServer? {
        if case .editing(let server) = purpose { server } else { nil }
    }

    private var chosenName: String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// Nothing needs checking with the server, which may not even be reachable from here.
    private var changesOnlyName: Bool {
        guard let editing else { return false }
        return chosenName != editing.name && address == editing.baseURL.absoluteString
            && (needsLogin ? username : nil) == editing.username
            && (!needsLogin || password == model.password(for: editing) ?? "")
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                header
                fields
                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("setup.error")
                    if error == .noLocalNetwork {
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                openURL(url)
                            }
                        }
                        .glassButton()
                    }
                }
                connectButton
                if purpose == .first {
                    #if DEBUG
                    VStack(spacing: 6) {
                        Button("Try the Demo") { model.startDemo() }
                            .glassButton()
                            .disabled(isConnecting)
                            .accessibilityIdentifier("setup.demo")
                        Text("Sample cameras, no server needed")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    #endif
                } else {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("setup.cancel")
                }
            }
            .frame(maxWidth: 440)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .background { SetupBackground() }
        .onAppear(perform: fillIn)
        .onChange(of: scenePhase) { _, phase in
            // Back from allowing local network access, either in iOS's question or Settings.
            if phase == .active, error == .noLocalNetwork { connect() }
        }
        .animation(.smooth, value: needsLogin)
        .animation(.smooth, value: errorMessage)
        .alert(
            "Trust this server?",
            isPresented: Binding(
                get: { pendingFingerprint != nil },
                set: { if !$0 { pendingFingerprint = nil } }
            ),
            presenting: pendingFingerprint
        ) { fingerprint in
            Button("Trust") { connect(trusting: fingerprint) }
            Button("Cancel", role: .cancel) {}
        } message: { fingerprint in
            Text("""
            iOS can't verify its certificate, which is normal for a self-signed Frigate server. \
            Only continue if you're on your own network.

            SHA-256: \(fingerprint)
            """)
        }
    }

    private var header: some View {
        VStack(spacing: 12) {
            Image(systemName: "binoculars.fill")
                .font(.system(size: 40))
                .foregroundStyle(.tint)
                .frame(width: 96, height: 96)
                .glassSurface(in: .circle)
                .accessibilityHidden(true)
            Text("Spyglass")
                .font(.largeTitle.bold())
            Text(subtitle)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private var subtitle: String {
        switch purpose {
        case .first: "Connect to your Frigate server"
        case .another: "Add another Frigate server"
        case .editing: "Edit your connection"
        }
    }

    private var fields: some View {
        VStack(spacing: 0) {
            if purpose != .first {
                TextField("Name, such as Home (optional)", text: $name)
                    .textInputAutocapitalization(.words)
                    .focused($focus, equals: .name)
                    .submitLabel(.next)
                    .onSubmit { focus = .address }
                    .accessibilityIdentifier("setup.name")
                    .padding()
                Divider()
            }
            TextField("Address, such as frigate.local", text: $address)
                .keyboardType(.URL)
                .textContentType(.URL)
                .focused($focus, equals: .address)
                .submitLabel(needsLogin ? .next : .go)
                .onSubmit { needsLogin ? (focus = .username) : connect() }
                .accessibilityIdentifier("setup.address")
                .padding()

            Divider()
            Toggle("Requires login", isOn: $needsLogin)
                .padding()

            if needsLogin {
                Divider()
                TextField("Username", text: $username)
                    .textContentType(.username)
                    .focused($focus, equals: .username)
                    .submitLabel(.next)
                    .onSubmit { focus = .password }
                    .padding()
                Divider()
                SecureField("Password", text: $password)
                    .textContentType(.password)
                    .focused($focus, equals: .password)
                    .submitLabel(.go)
                    .onSubmit { connect() }
                    .padding()
            }
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .glassSurface(in: .rect(cornerRadius: 24))
    }

    private var connectButton: some View {
        Button { connect() } label: {
            ZStack {
                Text(changesOnlyName ? "Save" : "Connect").opacity(isConnecting ? 0 : 1)
                if isConnecting { ProgressView() }
            }
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
        .glassButton(prominent: true)
        .controlSize(.large)
        .disabled(isConnecting || address.isEmpty)
        .accessibilityIdentifier("setup.connect")
    }

    private func fillIn() {
        guard let editing, address.isEmpty else { return }
        name = editing.name ?? ""
        address = editing.baseURL.absoluteString
        username = editing.username ?? ""
        password = model.password(for: editing) ?? ""
        needsLogin = editing.username != nil
    }

    private func show(_ error: any Error) {
        self.error = error as? FrigateError
        errorMessage = error.localizedDescription
        AccessibilityNotification.Announcement(error.localizedDescription).post()
    }

    private func connect(trusting fingerprint: String? = nil) {
        guard !isConnecting else { return }
        if changesOnlyName, let editing {
            model.rename(editing, to: chosenName)
            return dismiss()
        }
        guard let url = FrigateServer.parseAddress(address) else {
            error = nil
            errorMessage = "That address doesn't look right. Try something like 192.168.1.10."
            return
        }
        focus = nil
        error = nil
        errorMessage = nil
        isConnecting = true
        let server = FrigateServer(
            name: chosenName,
            baseURL: url,
            username: needsLogin ? username : nil,
            trustedFingerprint: fingerprint ?? editing?.trustedFingerprint
        )
        Task {
            defer { isConnecting = false }
            do {
                try await model.connect(to: server, password: needsLogin ? password : nil, replacing: editing)
                if purpose != .first { dismiss() }
            } catch FrigateError.untrustedCertificate(let fingerprint) {
                pendingFingerprint = fingerprint
            } catch {
                if error as? FrigateError == .loginRequired { needsLogin = true }
                show(error)
            }
        }
    }
}

private struct SetupBackground: View {
    var body: some View {
        MeshGradient(
            width: 3, height: 3,
            points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.5], [0.6, 0.4], [1, 0.5],
                [0, 1], [0.5, 1], [1, 1],
            ],
            colors: [
                .black, Color(red: 0.02, green: 0.10, blue: 0.18), .black,
                Color(red: 0.02, green: 0.16, blue: 0.24), Color(red: 0.04, green: 0.34, blue: 0.42),
                Color(red: 0.03, green: 0.12, blue: 0.26),
                .black, Color(red: 0.03, green: 0.14, blue: 0.22), .black,
            ]
        )
        .ignoresSafeArea()
    }
}
