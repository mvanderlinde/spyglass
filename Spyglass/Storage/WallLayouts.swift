import Foundation
import Observation

/// Which cameras are on the wall, in what order, and how many across.
struct WallLayout: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var cameraIDs: [String] = []
    /// Cameras added to Frigate later join the end by themselves.
    var includesNewCameras = false
    /// Nil sizes the grid so every camera fits on screen.
    var columns: Int?

    static var all: WallLayout { WallLayout(name: "All Cameras", includesNewCameras: true) }

    func cameras(from available: [Camera]) -> [Camera] {
        let byID = Dictionary(available.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let chosen = cameraIDs.compactMap { byID[$0] }
        guard includesNewCameras else { return chosen }
        return chosen + available.filter { !cameraIDs.contains($0.id) }
    }

    /// Moves one camera to where another is.
    mutating func move(_ id: String, onto target: String, from available: [Camera]) {
        var ids = cameras(from: available).map(\.id)
        guard id != target, let from = ids.firstIndex(of: id), let to = ids.firstIndex(of: target)
        else { return }
        ids.remove(at: from)
        ids.insert(id, at: to)
        // Keep the place of any camera that's missing for now, such as one that's disabled.
        cameraIDs = ids + cameraIDs.filter { !ids.contains($0) }
    }
}

/// The saved layouts for one server. The first is always "All Cameras".
@MainActor @Observable
final class WallLayouts {
    private(set) var layouts: [WallLayout]
    var selectedID: UUID { didSet { save() } }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let key: String

    private struct Saved: Codable {
        var layouts: [WallLayout]
        var selectedID: UUID
    }

    init(server: FrigateServer, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        key = Self.key(server)
        if let data = defaults.data(forKey: key),
           let saved = try? JSONDecoder().decode(Saved.self, from: data), !saved.layouts.isEmpty {
            layouts = saved.layouts
            selectedID = saved.selectedID
        } else {
            let all = WallLayout.all
            layouts = [all]
            selectedID = all.id
        }
    }

    private static func key(_ server: FrigateServer) -> String {
        "layouts.\(server.baseURL.absoluteString)"
    }

    /// Keeps the user's layouts when the same server gets a new address.
    static func copy(
        from old: FrigateServer, to new: FrigateServer, in defaults: UserDefaults = .standard
    ) {
        guard old.baseURL != new.baseURL, let saved = defaults.data(forKey: key(old)) else { return }
        defaults.set(saved, forKey: key(new))
    }

    var current: WallLayout {
        layouts.first { $0.id == selectedID } ?? layouts[0]
    }

    func canDelete(_ layout: WallLayout) -> Bool { layout.id != layouts[0].id }

    /// Adds the layout if it's new, and switches to it.
    func save(_ layout: WallLayout) {
        if let index = layouts.firstIndex(where: { $0.id == layout.id }) {
            layouts[index] = layout
        } else {
            layouts.append(layout)
        }
        selectedID = layout.id
    }

    func delete(_ layout: WallLayout) {
        guard canDelete(layout) else { return }
        layouts.removeAll { $0.id == layout.id }
        selectedID = layouts[0].id
    }

    private func save() {
        let saved = Saved(layouts: layouts, selectedID: selectedID)
        defaults.set(try? JSONEncoder().encode(saved), forKey: key)
    }
}

/// Works out the grid that shows every camera at a good size without scrolling.
struct WallGrid: Equatable {
    var columns: Int
    var tileWidth: CGFloat

    static func fitting(
        _ count: Int, in size: CGSize, aspectRatio: CGFloat, spacing: CGFloat
    ) -> WallGrid {
        var best = WallGrid(columns: 1, tileWidth: 0)
        for columns in 1 ... max(count, 1) {
            let rows = CGFloat((count + columns - 1) / columns)
            let across = (size.width - spacing * CGFloat(columns - 1)) / CGFloat(columns)
            let down = (size.height - spacing * (rows - 1)) / max(rows, 1) * aspectRatio
            let width = max(min(across, down), 0).rounded(.down)
            // More columns are easier to take in than one tall stack, so allow slightly
            // smaller tiles for them, unless that leaves more of the grid empty.
            let gaps = Int(rows) * columns - count
            let bestGaps = (count + best.columns - 1) / best.columns * best.columns - count
            if width > best.tileWidth || (gaps <= bestGaps && width > best.tileWidth * 0.85) {
                best = WallGrid(columns: columns, tileWidth: width)
            }
        }
        return best
    }
}
