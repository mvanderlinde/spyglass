import Foundation
import Testing
@testable import Spyglass

struct StorageTests {
    @Test func storesReplacesAndRemovesPasswords() throws {
        let store = PasswordStore(service: "spyglass.tests.\(UUID().uuidString)")
        #expect(store.password(for: "a") == nil)
        try store.set("one", for: "a")
        try store.set("two", for: "a")
        #expect(store.password(for: "a") == "two")
        try store.set(nil, for: "a")
        #expect(store.password(for: "a") == nil)
    }

    @MainActor @Test func newAddressKeepsLayoutsAndAlarms() throws {
        let defaults = try #require(UserDefaults(suiteName: "spyglass.tests.\(UUID().uuidString)"))
        let old = FrigateServer(baseURL: try #require(URL(string: "http://home:5000")))
        let new = FrigateServer(baseURL: try #require(URL(string: "https://home:8971")))
        let camera = Camera(
            id: "hall", displayName: "Hall", aspectRatio: 16 / 9, liveStreams: [], wallStream: nil
        )
        let alarm = AlarmSettings(isOn: true, seconds: 40, includesSound: false)
        alarm.save(for: camera, on: old, to: defaults)
        let upstairs = WallLayout(name: "Upstairs", cameraIDs: ["hall"])
        WallLayouts(server: old, defaults: defaults).save(upstairs)

        WallLayouts.copy(from: old, to: new, in: defaults)
        AlarmSettings.copyAll(from: old, to: new, in: defaults)

        #expect(AlarmSettings.load(for: camera, on: new, from: defaults) == alarm)
        #expect(AlarmSettings.load(for: camera, on: old, from: defaults) == alarm)
        #expect(WallLayouts(server: new, defaults: defaults).current == upstairs)
    }
}
