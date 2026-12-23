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
}
