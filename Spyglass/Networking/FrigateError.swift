import Foundation

enum FrigateError: LocalizedError, Equatable {
    case hostNotFound
    /// No network, or the user hasn't allowed Spyglass to use it. iOS reports both the same way.
    case noLocalNetwork
    case timedOut
    case refused(port: Int?)
    /// iOS blocks plain HTTP to full domain names.
    case needsHTTPS
    case secureConnectionFailed
    case unreachable(String)
    case untrustedCertificate(fingerprint: String)
    case loginRequired
    case invalidCredentials
    case http(Int)
    case notFrigate
    case cameraUnavailable
    case connectionLost
    case recordingUnavailable
    case cannotTalk
    case talkPortClosed
    case talkNeedsLogin
    case microphoneFailed

    init(_ error: URLError, url: URL?) {
        self = switch error.code {
        case .cannotFindHost, .dnsLookupFailed: .hostNotFound
        case .notConnectedToInternet, .dataNotAllowed: .noLocalNetwork
        case .timedOut: .timedOut
        case .cannotConnectToHost: .refused(port: url?.port)
        case .networkConnectionLost: .connectionLost
        case .appTransportSecurityRequiresSecureConnection: .needsHTTPS
        case .secureConnectionFailed: .secureConnectionFailed
        default: .unreachable(error.localizedDescription)
        }
    }

    var errorDescription: String? {
        switch self {
        case .hostNotFound:
            "Couldn't find a server with that name. Check the spelling, or use its IP address."
        case .noLocalNetwork:
            """
            Spyglass can't use your network. Check that Wi-Fi is on, and that Local Network is \
            turned on for Spyglass in Settings.
            """
        case .timedOut:
            """
            The server didn't answer. Check that it's running, and that this device is on the \
            same network.
            """
        case .refused(let port):
            """
            The server is there, but nothing is answering\(port.map { " on port \($0)" } ?? ""). \
            Check that Frigate is running and that the port is right.
            """
        case .needsHTTPS:
            """
            iOS only allows unencrypted connections to IP addresses and names ending in .local. \
            Use the server's IP address, or an address starting with https://.
            """
        case .secureConnectionFailed:
            """
            Couldn't make a secure connection. If the server doesn't use HTTPS, start the \
            address with http://.
            """
        case .unreachable(let reason):
            "Couldn't reach the server. \(reason)"
        case .untrustedCertificate:
            "The server's certificate has changed or isn't trusted."
        case .loginRequired:
            "This server needs a username and password."
        case .invalidCredentials:
            "That username or password isn't right."
        case .http(403):
            "This login isn't allowed to see that. Check its role in Frigate."
        case .http(429):
            "Too many login attempts. Wait a minute, then try again."
        case .http(let status) where status >= 500:
            "The server had a problem (\(status)). Frigate may still be starting up."
        case .http(let status):
            "The server returned an error (\(status))."
        case .notFrigate:
            "Something answered at that address, but it doesn't look like Frigate."
        case .cameraUnavailable:
            "This camera isn't sending video."
        case .connectionLost:
            "The connection was lost."
        case .recordingUnavailable:
            "This recording couldn't be played."
        case .cannotTalk:
            "This camera isn't accepting sound. Frigate may need an update."
        case .talkPortClosed:
            """
            Couldn't reach port \(TalkConnection.defaultPort) on the server, which talking needs. \
            Check that it's open in Frigate's setup.
            """
        case .talkNeedsLogin:
            "Talking isn't possible because Frigate's streams have their own password."
        case .microphoneFailed:
            "The microphone isn't available. Another app may be using it."
        }
    }

    /// Whether trying again by itself could help. Repeating a bad login could lock the user out.
    var isTemporary: Bool {
        switch self {
        case .hostNotFound, .noLocalNetwork, .timedOut, .refused, .unreachable, .connectionLost:
            true
        case .http(let status): status >= 500
        default: false
        }
    }

    /// Whether the saved address or login needs changing.
    var needsNewConnection: Bool {
        switch self {
        case .loginRequired, .invalidCredentials, .untrustedCertificate, .needsHTTPS, .notFrigate:
            true
        default: false
        }
    }

    /// What to tell the user. Errors from iOS itself are often too technical to help.
    static func message(for error: any Error, otherwise fallback: FrigateError) -> String {
        (error as? FrigateError ?? fallback).localizedDescription
    }
}
