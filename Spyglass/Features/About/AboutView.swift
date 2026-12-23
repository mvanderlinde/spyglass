import SwiftUI

struct AboutView: View {
    let client: FrigateClient

    @Environment(\.dismiss) private var dismiss
    @State private var frigateVersion: String?

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Spyglass", value: appVersion)
                    LabeledContent("Frigate", value: frigateVersion ?? "–")
                    LabeledContent("Server", value: client.server.displayName)
                }
                Section("Privacy") {
                    Text("""
                    Spyglass talks only to your Frigate server. It has no accounts, ads or \
                    tracking, and your video is never sent anywhere else. The microphone is only on while \
                    you talk through a camera, and what you say isn't stored by the app.
                    """)
                }
                Section {
                    Text("""
                    Spyglass is an independent app. It isn't made or endorsed by the Frigate \
                    project.
                    """)
                    .foregroundStyle(.secondary)
                } footer: {
                    Text("Made with ❤️ by [Bright Harbour Ventures](https://brightharbour.ca/?ref=spyglass)")
                        .font(.footnote)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 24)
                        .accessibilityIdentifier("about.credit")
                }
            }
            .navigationTitle("About")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task { frigateVersion = try? await client.version() }
    }
}
