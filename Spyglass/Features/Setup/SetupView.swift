import SwiftUI

struct SetupView: View {
    @Environment(AppModel.self) private var model

    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var needsLogin = false
    @State private var isConnecting = false
    @State private var errorMessage: String?
    @State private var pendingFingerprint: String?
    @FocusState private var focus: Field?

    private enum Field { case address, username, password }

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
                }
                connectButton
            }
            .frame(maxWidth: 440)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .background { SetupBackground() }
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
                .glassEffect(.regular, in: .circle)
                .accessibilityHidden(true)
            Text("Spyglass")
                .font(.largeTitle.bold())
            Text("Connect to your Frigate server")
                .foregroundStyle(.secondary)
        }
    }

    private var fields: some View {
        VStack(spacing: 0) {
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
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
    }

    private var connectButton: some View {
        Button { connect() } label: {
            ZStack {
                Text("Connect").opacity(isConnecting ? 0 : 1)
                if isConnecting { ProgressView() }
            }
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
        .buttonStyle(.glassProminent)
        .controlSize(.large)
        .disabled(isConnecting || address.isEmpty)
        .accessibilityIdentifier("setup.connect")
    }

    private func connect(trusting fingerprint: String? = nil) {
        guard !isConnecting else { return }
        guard let url = FrigateServer.parseAddress(address) else {
            errorMessage = "That address doesn't look right."
            return
        }
        focus = nil
        errorMessage = nil
        isConnecting = true
        let server = FrigateServer(
            baseURL: url,
            username: needsLogin ? username : nil,
            trustedFingerprint: fingerprint
        )
        Task {
            defer { isConnecting = false }
            do {
                try await model.connect(to: server, password: needsLogin ? password : nil)
            } catch FrigateError.untrustedCertificate(let fingerprint) {
                pendingFingerprint = fingerprint
            } catch {
                if error as? FrigateError == .loginRequired { needsLogin = true }
                errorMessage = error.localizedDescription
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
