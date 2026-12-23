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

    @Test func offersAlternativesOnlyForShortNames() throws {
        func alternatives(_ input: String) throws -> [String] {
            let url = try #require(FrigateServer.parseAddress(input))
            return FrigateServer(baseURL: url).alternatives.map(\.baseURL.absoluteString)
        }
        #expect(try alternatives("frigate:8971")
            == ["https://frigate.local:8971", "https://frigate.:8971"])
        #expect(try alternatives("frigate.local").isEmpty)
        #expect(try alternatives("192.168.1.5").isEmpty)
        #expect(try alternatives("http://[fe80::1]:5000").isEmpty)
    }

    @Test(arguments: ["", "   ", "ftp://frigate", "http://"])
    func rejectsBadAddresses(input: String) {
        #expect(FrigateServer.parseAddress(input) == nil)
    }
}
