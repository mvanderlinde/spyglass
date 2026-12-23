import SwiftUI

/// Names a layout, picks and orders its cameras, and sets the grid.
struct LayoutEditor: View {
    let cameras: [Camera]
    let layouts: WallLayouts
    @State var layout: WallLayout

    @Environment(\.dismiss) private var dismiss
    @State private var confirmsDelete = false

    private var isNew: Bool { !layouts.layouts.contains { $0.id == layout.id } }
    private var chosen: [Camera] { layout.cameras(from: cameras) }
    private var others: [Camera] {
        cameras.filter { camera in !chosen.contains { $0.id == camera.id } }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Name") {
                    TextField("Name, such as Upstairs", text: $layout.name)
                        .accessibilityIdentifier("layout.name")
                }
                Section("Grid") {
                    Picker("Columns", selection: $layout.columns) {
                        Text("Fit All on Screen").tag(Int?.none)
                        ForEach(1 ..< 5) { Text("\($0)").tag(Int?.some($0)) }
                    }
                }
                Section {
                    ForEach(chosen) { camera in
                        Text(camera.displayName)
                            .deleteDisabled(layout.includesNewCameras)
                    }
                    .onMove { from, to in
                        var ids = chosen.map(\.id)
                        ids.move(fromOffsets: from, toOffset: to)
                        layout.cameraIDs = ids
                    }
                    .onDelete { layout.cameraIDs = chosen.map(\.id).removing(at: $0) }
                } header: {
                    Text("Cameras")
                } footer: {
                    if layout.includesNewCameras {
                        Text("This layout always shows every camera, including ones you add later.")
                    }
                }
                if !others.isEmpty {
                    Section("Not Shown") {
                        ForEach(others) { camera in
                            Button { layout.cameraIDs = chosen.map(\.id) + [camera.id] } label: {
                                Label(camera.displayName, systemImage: "plus.circle.fill")
                            }
                        }
                    }
                }
                if !isNew, layouts.canDelete(layout) {
                    Button("Delete Layout", role: .destructive) { confirmsDelete = true }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(isNew ? "New Layout" : "Edit Layout")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        layouts.save(layout)
                        dismiss()
                    }
                    .disabled(
                        layout.name.trimmingCharacters(in: .whitespaces).isEmpty || chosen.isEmpty
                    )
                    .accessibilityIdentifier("layout.save")
                }
            }
            .confirmationDialog(
                "Delete “\(layout.name)”?", isPresented: $confirmsDelete, titleVisibility: .visible
            ) {
                Button("Delete Layout", role: .destructive) {
                    layouts.delete(layout)
                    dismiss()
                }
            }
        }
    }
}

private extension Array {
    func removing(at offsets: IndexSet) -> [Element] {
        var copy = self
        copy.remove(atOffsets: offsets)
        return copy
    }
}
