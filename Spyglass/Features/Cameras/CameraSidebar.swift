import SwiftUI

enum SidebarItem: Hashable {
    case layout(UUID)
    case camera(String)
}

/// Layouts and cameras down the side on iPad.
///
/// These are buttons, not a list selection, because changing a sidebar's selection makes
/// iPadOS close whatever is open beside it.
struct CameraSidebar: View {
    let title: String
    let layouts: WallLayouts
    let cameras: [Camera]
    let selection: SidebarItem?
    let onSelect: (SidebarItem) -> Void
    let onEdit: (WallLayout) -> Void
    let onNew: () -> Void

    var body: some View {
        List {
            Section("Layouts") {
                ForEach(layouts.layouts) { layout in
                    row(layout.name, "rectangle.grid.2x2", .layout(layout.id))
                        .contextMenu {
                            Button("Edit Layout", systemImage: "slider.horizontal.3") {
                                onEdit(layout)
                            }
                        }
                }
            }
            Section("Cameras") {
                ForEach(cameras) { camera in
                    row(camera.displayName, "video", .camera(camera.id))
                        .accessibilityIdentifier("sidebar.\(camera.id)")
                }
            }
        }
        .navigationTitle(title)
        .toolbar {
            Button("New Layout", systemImage: "plus", action: onNew)
                .disabled(cameras.isEmpty)
        }
    }

    private func row(_ name: String, _ symbol: String, _ item: SidebarItem) -> some View {
        let isSelected = selection == item
        return Button { onSelect(item) } label: {
            Label(name, systemImage: symbol)
                .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
        }
        .listRowBackground(
            Capsule().fill(.white.opacity(isSelected ? 0.12 : 0))
        )
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
