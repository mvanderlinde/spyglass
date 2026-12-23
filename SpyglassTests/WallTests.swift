import CoreGraphics
import Foundation
import Testing
@testable import Spyglass

@MainActor
struct WallTests {
    private func cameras(_ ids: String...) -> [Camera] {
        ids.map {
            Camera(id: $0, displayName: $0, aspectRatio: 16 / 9, liveStreams: [], wallStream: nil)
        }
    }

    private func freshDefaults() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: "spyglass.tests.\(UUID().uuidString)"))
    }

    @Test func allCamerasPicksUpNewOnes() {
        var layout = WallLayout.all
        layout.move("c", onto: "a", from: cameras("a", "b", "c"))
        #expect(layout.cameras(from: cameras("a", "b", "c", "d")).map(\.id) == ["c", "a", "b", "d"])
    }

    @Test func customLayoutShowsOnlyItsCameras() {
        let layout = WallLayout(name: "Up", cameraIDs: ["b", "gone", "a"])
        #expect(layout.cameras(from: cameras("a", "b", "c")).map(\.id) == ["b", "a"])
    }

    @Test func movingWorksBothWaysAndKeepsMissingCameras() {
        var layout = WallLayout(name: "Up", cameraIDs: ["a", "b", "gone", "c"])
        let all = cameras("a", "b", "c")
        layout.move("a", onto: "c", from: all)
        #expect(layout.cameras(from: all).map(\.id) == ["b", "c", "a"])
        layout.move("a", onto: "b", from: all)
        #expect(layout.cameras(from: all).map(\.id) == ["a", "b", "c"])
        #expect(layout.cameraIDs.contains("gone"))
    }

    @Test func remembersLayoutsPerServer() throws {
        let defaults = try freshDefaults()
        let home = FrigateServer(baseURL: try #require(URL(string: "http://home:5000")))
        let other = FrigateServer(baseURL: try #require(URL(string: "http://other:5000")))

        let layouts = WallLayouts(server: home, defaults: defaults)
        let upstairs = WallLayout(name: "Upstairs", cameraIDs: ["a"], columns: 2)
        layouts.save(upstairs)

        let reopened = WallLayouts(server: home, defaults: defaults)
        #expect(reopened.current == upstairs)
        #expect(WallLayouts(server: other, defaults: defaults).layouts.count == 1)

        reopened.delete(upstairs)
        #expect(reopened.current.name == "All Cameras")
        reopened.delete(reopened.current)
        #expect(WallLayouts(server: home, defaults: defaults).layouts.count == 1)
    }

    @Test func gridSuitsTheScreen() {
        func columns(_ count: Int, _ width: CGFloat, _ height: CGFloat) -> Int {
            WallGrid.fitting(
                count, in: CGSize(width: width, height: height), aspectRatio: 16 / 9, spacing: 10
            ).columns
        }
        #expect(columns(4, 380, 720) == 1)
        #expect(columns(4, 850, 330) == 2)
        #expect(columns(4, 1000, 1200) == 2)
        #expect(columns(6, 1350, 900) == 3)
        #expect(columns(1, 380, 720) == 1)
    }

    @Test func gridAlwaysFits() {
        for count in 1 ... 12 {
            for size in [CGSize(width: 380, height: 720), CGSize(width: 1350, height: 900)] {
                let grid = WallGrid.fitting(count, in: size, aspectRatio: 16 / 9, spacing: 10)
                let rows = CGFloat((count + grid.columns - 1) / grid.columns)
                #expect(grid.tileWidth > 0)
                #expect(rows * grid.tileWidth * 9 / 16 + (rows - 1) * 10 <= size.height + 0.5)
            }
        }
    }
}
