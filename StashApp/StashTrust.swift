import Foundation
import Network
import Security

/// Certificate checks for the saved server only. A public certificate uses the
/// system trust. The settings switch accepts a different certificate for that
/// host and port, and for nowhere else.
enum StashTrust {
    /// Last handshake, with the certificate name and whether the system trusted it. No secrets.
    static var lastTLS = "No TLS handshake yet"

    static func matches(host: String, port: Int, server: URL) -> Bool {
        guard let serverHost = server.host, host.caseInsensitiveCompare(serverHost) == .orderedSame else { return false }
        let expectedPort = server.port ?? (server.scheme?.lowercased() == "https" ? 443 : 80)
        return port == expectedPort
    }

    static func decide(
        challenge: URLAuthenticationChallenge,
        server: URL?,
        allowUntrusted: Bool,
        completion: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            completion(.performDefaultHandling, nil)
            return
        }
        var error: CFError?
        let systemOK = SecTrustEvaluateWithError(trust, &error)
        let space = challenge.protectionSpace
        let accepted = !systemOK && allowUntrusted && server != nil && matches(host: space.host, port: space.port, server: server!)
        noteTLS(challenge, systemOK: systemOK, accepted: accepted)
        if systemOK || !allowUntrusted || server == nil {
            completion(.performDefaultHandling, nil)
            return
        }
        if accepted {
            completion(.useCredential, URLCredential(trust: trust))
        } else {
            completion(.performDefaultHandling, nil)
        }
    }

    private static func noteTLS(_ challenge: URLAuthenticationChallenge, systemOK: Bool, accepted: Bool) {
        let space = challenge.protectionSpace
        var cert = ""
        if let trust = space.serverTrust,
           let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
           let first = chain.first {
            cert = SecCertificateCopySubjectSummary(first) as String? ?? ""
        }
        lastTLS = "\(space.host):\(space.port) protocol=\(space.protocol ?? "https") systemTrust=\(systemOK) privateCert=\(accepted) cert=\(cert)"
    }

    /// TCP, or TLS. When the certificate switch is on, the saved host may use its own certificate.
    static func parameters(server: URL, allowUntrusted: Bool) -> NWParameters {
        guard server.scheme?.lowercased() == "https" else { return .tcp }
        guard allowUntrusted, let host = server.host else { return .tls }
        let tls = NWProtocolTLS.Options()
        let verifyQueue = DispatchQueue(label: "stash.trust")
        let port = server.port ?? 443
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
            let trustRef = sec_trust_copy_ref(trust).takeRetainedValue()
            var error: CFError?
            let systemOK = SecTrustEvaluateWithError(trustRef, &error)
            complete(systemOK || matches(host: host, port: port, server: server))
        }, verifyQueue)
        host.withCString {
            sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, $0)
        }
        return NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
    }
}

final class StashTrustDelegate: NSObject, URLSessionDelegate {
    let server: URL
    let allowUntrusted: Bool

    init(server: URL, allowUntrusted: Bool) {
        self.server = server
        self.allowUntrusted = allowUntrusted
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        StashTrust.decide(challenge: challenge, server: server, allowUntrusted: allowUntrusted, completion: completionHandler)
    }
}
