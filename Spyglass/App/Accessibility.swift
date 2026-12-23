import SwiftUI

extension View {
    /// Names a button that only shows a symbol. Its symbol stops growing where it would no
    /// longer fit, and holding a finger on it shows it large instead.
    func iconButtonText(_ title: String, symbol: String) -> some View {
        accessibilityLabel(title)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .accessibilityShowsLargeContentViewer { Label(title, systemImage: symbol) }
    }
}
