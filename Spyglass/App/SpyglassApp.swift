import SwiftUI

@main
struct SpyglassApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            Group {
                if let client = model.client {
                    CamerasView(client: client)
                } else {
                    SetupView()
                }
            }
            .environment(model)
            .preferredColorScheme(.dark)
        }
    }
}
