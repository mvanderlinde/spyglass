import Testing
@testable import Spyglass

struct FrigateServerTests {
    @Test(arguments: [
        ("frigate", "http://frigate:5000"),
        ("  frigate.local  ", "http://frigate.local:5000"),
        ("192.168.1.5:5000", "http://192.168.1.5:5000"),
        ("frigate:8971", "https://frigate:8971"),
        ("https://cams.example.com/", "https://cams.example.com"),
        ("HTTP://frigate:5000/", "http://frigate:5000"),
        ("https://example.com/frigate/", "https://example.com/frigate"),
        ("http://user:secret@frigate:5000", "http://frigate:5000"),
    ])
    func parsesAddresses(input: String, expected: String) {
        #expect(FrigateServer.parseAddress(input)?.absoluteString == expected)
    }

    @Test(arguments: ["", "   ", "ftp://frigate", "http://"])
    func rejectsBadAddresses(input: String) {
        #expect(FrigateServer.parseAddress(input) == nil)
    }
}
