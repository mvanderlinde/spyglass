import CryptoKit
import Foundation
import Synchronization

/// Accepts certificates iOS trusts, plus the one certificate the user has approved.
final class CertificateTrust: NSObject, URLSessionDelegate, Sendable {
    private let trustedFingerprint: String?
    private let rejected = Mutex<String?>(nil)

    init(trustedFingerprint: String?) {
        self.trustedFingerprint = trustedFingerprint
    }

    /// The fingerprint most recently refused, so the user can be asked about it.
    var rejectedFingerprint: String? { rejected.withLock { $0 } }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust
        else { return completionHandler(.performDefaultHandling, nil) }

        if SecTrustEvaluateWithError(trust, nil) {
            return completionHandler(.useCredential, URLCredential(trust: trust))
        }
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first
        else { return completionHandler(.cancelAuthenticationChallenge, nil) }

        let fingerprint = Self.fingerprint(of: SecCertificateCopyData(leaf) as Data)
        if fingerprint == trustedFingerprint {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            rejected.withLock { $0 = fingerprint }
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    static func fingerprint(of certificate: Data) -> String {
        SHA256.hash(data: certificate).map { String(format: "%02X", $0) }.joined(separator: ":")
    }
}
