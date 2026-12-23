import SwiftUI

@main
struct SpyglassApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            Group {
                if let client = model.client {
                    CamerasView(client: client).id(ObjectIdentifier(client))
                } else {
                    SetupView()
                }
            }
            .overlay(alignment: .top) { DropoutBanner() }
            .environment(model)
            .preferredColorScheme(.dark)
            // Watching cameras shouldn't let the screen sleep.
            .onChange(of: model.client != nil, initial: true) { _, isConnected in
                UIApplication.shared.isIdleTimerDisabled = isConnected
            }
        }
    }
}
