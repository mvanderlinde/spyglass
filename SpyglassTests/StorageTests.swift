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

    @MainActor private struct Fixture {
        let defaults = UserDefaults(suiteName: "spyglass.tests.\(UUID().uuidString)")!
        let passwords = PasswordStore(service: "spyglass.tests.\(UUID().uuidString)")
        let home = FrigateServer(name: "Home", baseURL: URL(string: "http://home:5000")!)
        let cottage = FrigateServer(baseURL: URL(string: "https://cottage:8971")!, username: "me")

        func model() -> AppModel { AppModel(defaults: defaults, passwords: passwords) }

        func withBoth() throws -> AppModel {
            let model = model()
            try model.save(home, password: nil)
            try model.save(cottage, password: "secret")
            return model
        }
    }

    @MainActor @Test func keepsTheServerSavedByOlderVersions() throws {
        let fixture = Fixture()
        // Exactly what 1.0 saved.
        fixture.defaults.set(Data(#"{"baseURL":"http:\/\/home:5000"}"#.utf8), forKey: "server")
        let model = fixture.model()
        #expect(model.client?.server.displayName == "home:5000")
        #expect(model.servers.map(\.id) == ["http://home:5000"])
    }

    @MainActor @Test func addsAndSwitchesServers() throws {
        let fixture = Fixture()
        let model = try fixture.withBoth()
        #expect(model.servers == [fixture.home, fixture.cottage])
        #expect(model.client?.server == fixture.cottage)
        model.show(fixture.home)
        let reopened = fixture.model()
        #expect(reopened.client?.server == fixture.home)
        #expect(reopened.servers == [fixture.home, fixture.cottage])
        #expect(reopened.password(for: fixture.cottage) == "secret")
        // Adding one that's there already mustn't list it twice or lose its name.
        try reopened.save(FrigateServer(baseURL: fixture.home.baseURL), password: nil)
        #expect(reopened.servers == [fixture.home, fixture.cottage])
        reopened.removeCurrent()
        reopened.removeCurrent()
    }

    @MainActor @Test func changingAnAddressLeavesOtherServersAlone() throws {
        let fixture = Fixture()
        let model = try fixture.withBoth()
        let upstairs = WallLayout(name: "Upstairs", cameraIDs: ["hall"])
        WallLayouts(server: fixture.home, defaults: fixture.defaults).save(upstairs)

        var moved = fixture.home
        moved.baseURL = URL(string: "http://home2:5000")!
        try model.save(moved, password: nil, replacing: fixture.home)
        #expect(model.servers == [moved, fixture.cottage])
        #expect(WallLayouts(server: moved, defaults: fixture.defaults).current == upstairs)
        #expect(model.password(for: fixture.cottage) == "secret")

        // Moving it to an address that's already saved leaves just the one.
        try model.save(fixture.cottage, password: "new", replacing: moved)
        #expect(model.servers == [fixture.cottage])
        #expect(WallLayouts(server: fixture.cottage, defaults: fixture.defaults).current.name == "All Cameras")
        model.removeCurrent()
    }

    @MainActor @Test func renamesAndRemovesServers() throws {
        let fixture = Fixture()
        let model = try fixture.withBoth()
        model.rename(fixture.cottage, to: "Cottage")
        #expect(model.servers.map(\.displayName) == ["Home", "Cottage"])
        #expect(model.client?.server.displayName == "Cottage")
        model.removeCurrent()
        #expect(model.password(for: fixture.cottage) == nil)
        #expect(model.client?.server == fixture.home)
        model.removeCurrent()
        #expect(model.client == nil)
        #expect(fixture.model().client == nil)
    }
}
