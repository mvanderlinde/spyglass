import Foundation
import Synchronization
import Testing
@testable import Spyglass

/// Stands in for a Frigate server that requires login.
private final class FakeFrigate: URLProtocol {
    struct State { var loggedIn = false; var logins = 0; var alwaysReject = false }
    static let state = Mutex(State())

    static func reset(alwaysReject: Bool = false) {
        state.withLock { $0 = State(alwaysReject: alwaysReject) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let path = request.url!.path()
        let (status, body): (Int, String) = Self.state.withLock { state in
            if path == "/api/login" {
                state.logins += 1
                if state.alwaysReject { return (401, "{}") }
                state.loggedIn = true
                return (200, "{}")
            }
            guard state.loggedIn else { return (401, "{}") }
            return (200, path == "/api/version" ? "0.18.2-abc\n" : "<html></html>")
        }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized)
struct FrigateClientTests {
    private func client(username: String?, password: String?) -> FrigateClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeFrigate.self]
        return FrigateClient(
            server: FrigateServer(baseURL: URL(string: "http://fake:8971")!, username: username),
            password: password,
            configuration: configuration
        )
    }

    @Test func logsInOnceThenRetries() async throws {
        FakeFrigate.reset()
        let client = client(username: "admin", password: "pw")
        #expect(try await client.version() == "0.18.2-abc")
        #expect(try await client.version() == "0.18.2-abc")
        #expect(FakeFrigate.state.withLock { $0.logins } == 1)
    }

    @Test func reportsMissingLogin() async {
        FakeFrigate.reset()
        await #expect(throws: FrigateError.loginRequired) {
            try await client(username: nil, password: nil).version()
        }
    }

    @Test func reportsWrongPassword() async {
        FakeFrigate.reset(alwaysReject: true)
        await #expect(throws: FrigateError.invalidCredentials) {
            try await client(username: "admin", password: "nope").version()
        }
    }

    @Test func rejectsOtherWebServers() async {
        FakeFrigate.reset()
        await #expect(throws: FrigateError.notFrigate) {
            try await client(username: "admin", password: "pw").cameras()
        }
    }
}

struct FrigateErrorTests {
    private func error(_ code: URLError.Code) -> FrigateError {
        FrigateError(URLError(code), url: URL(string: "http://home:5000/api/version"))
    }

    @Test func explainsNetworkProblems() {
        #expect(error(.cannotFindHost) == .hostNotFound)
        #expect(error(.notConnectedToInternet) == .noLocalNetwork)
        #expect(error(.cannotConnectToHost) == .refused(port: 5000))
        #expect(error(.cannotConnectToHost).localizedDescription.contains("port 5000"))
        #expect(error(.appTransportSecurityRequiresSecureConnection) == .needsHTTPS)
    }

    @Test func neverRepeatsABadLoginByItself() {
        #expect(!FrigateError.invalidCredentials.isTemporary)
        #expect(!FrigateError.loginRequired.isTemporary)
        #expect(!FrigateError.http(429).isTemporary)
        #expect(FrigateError.timedOut.isTemporary)
        #expect(FrigateError.http(502).isTemporary)
    }

    @Test func hidesTechnicalErrors() {
        let socket = NSError(domain: NSPOSIXErrorDomain, code: 57)
        #expect(FrigateError.message(for: socket, otherwise: .connectionLost)
            == FrigateError.connectionLost.localizedDescription)
        #expect(FrigateError.message(for: FrigateError.timedOut, otherwise: .connectionLost)
            == FrigateError.timedOut.localizedDescription)
    }
}
