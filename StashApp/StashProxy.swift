import Foundation
import Network
import Security

/// Local loopback proxy so the web view's pages, images, and GraphQL calls
/// all reach Stash with the saved API key. WKWebView can only attach a header
/// to the first request; this process adds it to every one.
final class StashProxy: NSObject, URLSessionDataDelegate {
    static let shared = StashProxy()

    struct Config {
        var server: URL?
        var apiKey: String?
    }

    enum ProxyError: LocalizedError {
        case failedToStart

        var errorDescription: String? {
            "The on-device connection to Stash didn't start."
        }
    }

    private struct UpstreamTarget {
        var path: String
        var query: String?
    }

    private final class Tunnel {
        let connection: NWConnection
        var headerWritten = false
        var chunked = false
        var pendingWrites = 0
        var upstreamFinished = false
        var closing = false
        var task: URLSessionTask?
        /// A redirect was already written to the client. Ignore the decoded body and the cancel that follows.
        var bodySuppressed = false
        var streaming = false
        var buffered = Data()
        var overflow = false
        var pendingResponse: HTTPURLResponse?
        var started = Date()
        var method = "GET"
        var url = ""
        var decodedBytes = 0
        var watching = false

        init(connection: NWConnection) {
            self.connection = connection
        }
    }

    private let queue = DispatchQueue(label: "stash.local-proxy")
    private let lock = NSLock()
    private var config = Config()
    private var listener: NWListener?
    private var listeningPort: UInt16?
    private var session: URLSession!
    private var tunnels: [Int: Tunnel] = [:]
    private var clients: [ObjectIdentifier: ProxyClient] = [:]

    private let maxRequestBody = 32 * 1024 * 1024
    private let maxBufferedBody = 32 * 1024 * 1024

    private override init() {
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 6 * 60 * 60
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    func update(server: URL?, apiKey: String?) {
        lock.lock()
        config = Config(server: server, apiKey: apiKey)
        lock.unlock()
    }

    func localPageURL(for server: URL) throws -> URL {
        try localPageURL(for: server, path: server.path, query: queryString(of: server))
    }

    func localPageURL(for server: URL, path: String) throws -> URL {
        try localPageURL(for: server, path: path, query: nil)
    }

    func localPageURL(for server: URL, path: String, query: String?) throws -> URL {
        let port = try ensureStarted()
        guard let url = makeLocalURL(port: port, path: path, query: query) else {
            throw ProxyError.failedToStart
        }
        return url
    }

    func currentConfig() -> Config {
        lock.lock()
        defer { lock.unlock() }
        return config
    }

    /// A failed system check is accepted only for the saved server, and only when that setting is on.
    func acceptsServerTrust(host: String, port: Int, systemTrusted: Bool) -> Bool {
        if systemTrusted { return true }
        guard StashSettings.trustServerCertificate, let server = currentConfig().server else { return false }
        return StashTrust.matches(host: host, port: port, server: server)
    }

    private func ensureStarted() throws -> UInt16 {
        if let port = currentPort() {
            return port
        }

        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters, on: .any)
        let group = DispatchGroup()
        group.enter()
        var finished = false
        var launchError: NWError?
        listener.stateUpdateHandler = { state in
            guard !finished else { return }
            switch state {
            case .ready:
                finished = true
                group.leave()
            case .failed(let error):
                finished = true
                launchError = error
                group.leave()
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        self.listener = listener
        listener.start(queue: queue)
        let wait = group.wait(timeout: .now() + 3)
        guard launchError == nil, wait == .success, let port = listener.port?.rawValue else {
            listener.cancel()
            self.listener = nil
            throw ProxyError.failedToStart
        }
        lock.lock()
        listeningPort = port
        lock.unlock()
        return port
    }

    private func accept(_ connection: NWConnection) {
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .ready:
                guard self.isLoopback(connection) else {
                    connection.cancel()
                    return
                }
                let client = ProxyClient(connection: connection, proxy: self)
                self.clients[ObjectIdentifier(client)] = client
                client.start()
            case .failed, .cancelled:
                connection.cancel()
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    fileprivate func clientFinished(_ client: ProxyClient) {
        clients.removeValue(forKey: ObjectIdentifier(client))
    }

    private func currentPort() -> UInt16? {
        lock.lock()
        defer { lock.unlock() }
        return listeningPort
    }

    private func isLoopback(_ connection: NWConnection) -> Bool {
        switch connection.endpoint {
        case .hostPort(let host, _):
            let value = "\(host)".lowercased()
            if value.contains("localhost") || value.contains("127.0.0.1") || value.contains("::1") {
                return true
            }
            // The listener is already limited to the loopback interface. Only reject a clearly different IPv4 address.
            if value.range(of: #"^\d+\.\d+\.\d+\.\d+$"#, options: .regularExpression) != nil {
                return value.hasPrefix("127.")
            }
            return true
        default:
            return true
        }
    }

    fileprivate func forward(method: String, target: String, headers: [(String, String)], body: Data, leftover: Data, client: NWConnection) {
        guard let server = currentConfig().server else {
            writeSimple(client, status: 503, message: "No Stash server is configured.")
            return
        }
        if headerValue("Upgrade", in: headers)?.lowercased().contains("websocket") == true {
            bridgeWebSocket(client: client, server: server, method: method, target: target, headers: headers, leftover: leftover)
            return
        }

        let pieces = splitTarget(target)
        guard let upstream = makeUpstreamURL(server: server, path: pieces.path, query: pieces.query) else {
            writeSimple(client, status: 400, message: "The request address could not be read.")
            return
        }

        var request = URLRequest(url: upstream)
        request.httpMethod = method
        request.httpBody = body.isEmpty ? nil : body
        // Leave Accept-Encoding off this request. URLSession adds gzip itself and
        // decodes the body. The response writer then sets Content-Length to the
        // decoded byte count. Announcing the compressed length, or ending the
        // body with a chunk the web view never sees, leaves the load unfinished.
        let blocked: Set<String> = [
            "connection", "keep-alive", "proxy-connection", "proxy-authenticate", "proxy-authorization",
            "te", "trailer", "transfer-encoding", "upgrade", "host", "content-length", "apikey", "accept-encoding"
        ]
        for (name, value) in headers where !blocked.contains(name.lowercased()) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        if let apiKey = currentConfig().apiKey, !apiKey.isEmpty {
            request.setValue(apiKey, forHTTPHeaderField: "ApiKey")
        }

        let tunnel = Tunnel(connection: client)
        tunnel.method = method
        tunnel.url = StashHTTPFraming.sanitizedURLString(upstream)
        tunnel.started = Date()
        let task = session.dataTask(with: request)
        tunnel.task = task
        tunnels[task.taskIdentifier] = tunnel
        task.resume()
    }

    private func bridgeWebSocket(client: NWConnection, server: URL, method: String, target: String, headers: [(String, String)], leftover: Data) {
        let pieces = splitTarget(target)
        if let upstream = makeUpstreamURL(server: server, path: pieces.path, query: pieces.query) {
            StashDebugLog.shared.add(.request, "proxy WEBSOCKET \(method) \(StashHTTPFraming.sanitizedURLString(upstream))")
        }
        guard let host = server.host else {
            client.cancel()
            return
        }
        let secure = server.scheme?.lowercased() == "https"
        let parameters = upstreamParameters(server: server)
        let portValue = UInt16(server.port ?? (secure ? 443 : 80))
        guard let port = NWEndpoint.Port(rawValue: portValue) else {
            client.cancel()
            return
        }
        let upstream = NWConnection(host: NWEndpoint.Host(host), port: port, using: parameters)
        upstream.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                let handshake = self.webSocketHandshake(method: method, target: target, headers: headers, server: server)
                var opening = handshake
                opening.append(leftover)
                upstream.send(content: opening, completion: .contentProcessed { _ in
                    self.splice(from: client, to: upstream)
                    self.splice(from: upstream, to: client)
                })
            case .failed, .cancelled:
                client.cancel()
            default:
                break
            }
        }
        upstream.start(queue: queue)
    }

    /// Live-update sockets use the system trust unless the saved server is explicitly allowed.
    func upstreamParameters(server: URL) -> NWParameters {
        guard server.scheme?.lowercased() == "https" else { return .tcp }
        guard StashSettings.trustServerCertificate, let host = server.host else { return .tls }
        let tls = NWProtocolTLS.Options()
        let verifyQueue = queue
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { [weak self] _, trust, complete in
            let trustRef = sec_trust_copy_ref(trust).takeRetainedValue()
            var error: CFError?
            let systemOK = SecTrustEvaluateWithError(trustRef, &error)
            let allowed = self?.acceptsServerTrust(host: host, port: server.port ?? 443, systemTrusted: systemOK) ?? systemOK
            complete(allowed)
        }, verifyQueue)
        host.withCString {
            sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, $0)
        }
        return NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
    }

    private func webSocketHandshake(method: String, target: String, headers: [(String, String)], server: URL) -> Data {
        var lines = ["\(method) \(target) HTTP/1.1"]
        var hasHost = false
        for (name, value) in headers {
            if name.caseInsensitiveCompare("Host") == .orderedSame {
                lines.append("Host: \(hostHeader(server))")
                hasHost = true
                continue
            }
            if name.caseInsensitiveCompare("ApiKey") == .orderedSame { continue }
            if name.caseInsensitiveCompare("Proxy-Connection") == .orderedSame { continue }
            lines.append("\(name): \(value)")
        }
        if !hasHost {
            lines.append("Host: \(hostHeader(server))")
        }
        if let apiKey = currentConfig().apiKey, !apiKey.isEmpty {
            lines.append("ApiKey: \(apiKey)")
        }
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }

    private func splice(from source: NWConnection, to destination: NWConnection) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                destination.send(content: data, completion: .contentProcessed { sendError in
                    if sendError != nil || isComplete || error != nil {
                        source.cancel()
                        destination.cancel()
                    } else {
                        self.splice(from: source, to: destination)
                    }
                })
            } else if isComplete || error != nil {
                source.cancel()
                destination.cancel()
            } else {
                self.splice(from: source, to: destination)
            }
        }
    }

    private func hostHeader(_ server: URL) -> String {
        let host = server.host ?? ""
        if let port = server.port {
            return "\(host):\(port)"
        }
        return host
    }

    private func headerValue(_ name: String, in headers: [(String, String)]) -> String? {
        headers.first { $0.0.caseInsensitiveCompare(name) == .orderedSame }?.1
    }

    /// Redirects and media are written as the bytes arrive. HTML, scripts, and
    /// styles are buffered in `didComplete` so Content-Length matches the decoded body.
    private func writeHead(_ response: HTTPURLResponse, tunnel: Tunnel, emptyBody: Bool = false) {
        let status = response.statusCode
        var lines = ["HTTP/1.1 \(status) \(StashHTTPFraming.reasonPhrase(status))"]
        for (name, value) in proxyHeaderFields(response, dropEncoding: emptyBody) {
            let safe = value.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
            lines.append("\(name): \(safe)")
        }
        if emptyBody {
            lines.append("Content-Length: 0")
            tunnel.chunked = false
        } else if response.expectedContentLength >= 0 {
            lines.append("Content-Length: \(response.expectedContentLength)")
            tunnel.chunked = false
        } else {
            lines.append("Transfer-Encoding: chunked")
            tunnel.chunked = true
        }
        lines.append("Connection: close")
        let head = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        tunnel.headerWritten = true
        enqueue(head, on: tunnel, finishes: false)
    }

    private func proxyHeaderFields(_ response: HTTPURLResponse, dropEncoding: Bool) -> [(String, String)] {
        let drop: Set<String> = [
            "connection", "keep-alive", "proxy-authenticate", "proxy-authorization",
            "trailer", "transfer-encoding", "upgrade", "content-length"
        ]
        var lines: [(String, String)] = []
        let server = currentConfig().server
        let port = currentPort()
        response.allHeaderFields.forEach { key, value in
            guard let name = key as? String else { return }
            if drop.contains(name.lowercased()) { return }
            if dropEncoding && name.caseInsensitiveCompare("Content-Encoding") == .orderedSame { return }
            if name.caseInsensitiveCompare("Location") == .orderedSame, let text = value as? String, let server, let port {
                lines.append(("Location", rewriteLocation(text, server: server, port: port)))
                return
            }
            if name.caseInsensitiveCompare("Set-Cookie") == .orderedSame {
                for cookie in headerStrings(value) {
                    lines.append(("Set-Cookie", StashHTTPFraming.rewriteCookie(cookie)))
                }
                return
            }
            guard let text = value as? String else { return }
            lines.append((name, text))
        }
        return lines
    }

    private func headerStrings(_ value: Any) -> [String] {
        if let text = value as? String { return [text] }
        if let texts = value as? [String] { return texts }
        if let texts = value as? [Any] {
            return texts.compactMap { $0 as? String }
        }
        return []
    }

    private func enqueue(_ data: Data, on tunnel: Tunnel, finishes: Bool) {
        guard !tunnel.closing else { return }
        tunnel.pendingWrites += 1
        tunnel.connection.send(content: data, completion: .contentProcessed { [weak self, weak tunnel] _ in
            guard let self, let tunnel else { return }
            self.queue.async {
                tunnel.pendingWrites -= 1
                if finishes {
                    tunnel.upstreamFinished = true
                }
                self.flushClose(tunnel)
            }
        })
    }

    private func flushClose(_ tunnel: Tunnel) {
        guard tunnel.upstreamFinished, tunnel.pendingWrites == 0, !tunnel.closing else { return }
        tunnel.closing = true
        let tail = tunnel.chunked ? Data("0\r\n\r\n".utf8) : Data()
        tunnel.connection.send(content: tail, isComplete: true, completion: .contentProcessed { [weak self, weak tunnel] _ in
            guard let self, let tunnel else { return }
            self.queue.async {
                self.watchClose(tunnel)
            }
        })
    }

    /// Half-close, then wait for the web view to finish reading. Cancelling
    /// immediately sends a reset and can drop the tail of a chunked body, so
    /// the page never reaches didFinish.
    private func sendFinal(_ data: Data, on tunnel: Tunnel) {
        guard !tunnel.closing else { return }
        tunnel.closing = true
        tunnel.headerWritten = true
        tunnel.connection.send(content: data, isComplete: true, completion: .contentProcessed { [weak self, weak tunnel] _ in
            guard let self, let tunnel else { return }
            self.queue.async {
                self.watchClose(tunnel)
            }
        })
    }

    private func watchClose(_ tunnel: Tunnel) {
        let first = !tunnel.watching
        tunnel.watching = true
        if first {
            queue.asyncAfter(deadline: .now() + 5) { [weak tunnel] in
                tunnel?.connection.cancel()
            }
        }
        tunnel.connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self, weak tunnel] _, _, isComplete, error in
            guard let self, let tunnel else { return }
            self.queue.async {
                if isComplete || error != nil {
                    tunnel.connection.cancel()
                    return
                }
                self.watchClose(tunnel)
            }
        }
    }

    private func logExchange(tunnel: Tunnel, response: HTTPURLResponse?, error: Error?, networkBytes: Int, note: String? = nil) {
        let status = response?.statusCode ?? 0
        let type = response?.value(forHTTPHeaderField: "Content-Type") ?? ""
        let encoding = response?.value(forHTTPHeaderField: "Content-Encoding") ?? "identity"
        let ms = Int(Date().timeIntervalSince(tunnel.started) * 1000)
        var line = "proxy \(tunnel.method) \(tunnel.url) -> \(status) \(type) encoding=\(encoding) received=\(networkBytes) decoded=\(tunnel.decodedBytes) \(ms)ms"
        if let note, !note.isEmpty {
            line += " \(note)"
        }
        if let error {
            line += " error=\(error.localizedDescription)"
        }
        let failed = error != nil || tunnel.overflow || status >= 500 || status == 0
        StashDebugLog.shared.add(.request, line, isError: failed)
    }

    fileprivate func writeSimple(_ connection: NWConnection, status: Int, message: String) {
        let body = Data(message.utf8)
        let head = "HTTP/1.1 \(status) Error\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var data = Data(head.utf8)
        data.append(body)
        connection.send(content: data, isComplete: true, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        queue.async {
            guard let http = response as? HTTPURLResponse,
                  let tunnel = self.tunnels[dataTask.taskIdentifier],
                  !tunnel.headerWritten,
                  !tunnel.bodySuppressed else {
                completionHandler(.cancel)
                return
            }
            tunnel.pendingResponse = http
            let type = http.value(forHTTPHeaderField: "Content-Type")
            if StashHTTPFraming.shouldStream(contentType: type) {
                tunnel.streaming = true
                self.writeHead(http, tunnel: tunnel)
            }
            completionHandler(.allow)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        queue.async {
            guard let tunnel = self.tunnels[dataTask.taskIdentifier], !tunnel.bodySuppressed else { return }
            guard !data.isEmpty else { return }
            tunnel.decodedBytes += data.count
            if tunnel.streaming {
                guard tunnel.headerWritten else { return }
                let payload = tunnel.chunked ? StashHTTPFraming.chunk(data) : data
                self.enqueue(payload, on: tunnel, finishes: false)
                return
            }
            if tunnel.overflow { return }
            if tunnel.buffered.count + data.count > self.maxBufferedBody {
                tunnel.overflow = true
                tunnel.buffered.removeAll(keepingCapacity: false)
                return
            }
            tunnel.buffered.append(data)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        queue.async {
            guard let tunnel = self.tunnels.removeValue(forKey: task.taskIdentifier) else { return }
            if tunnel.bodySuppressed {
                return
            }
            let networkBytes = Int(task.countOfBytesReceived)
            if tunnel.streaming {
                self.logExchange(tunnel: tunnel, response: tunnel.pendingResponse, error: error, networkBytes: networkBytes)
                if let error, !tunnel.headerWritten {
                    self.writeSimple(tunnel.connection, status: 502, message: error.localizedDescription)
                    return
                }
                tunnel.upstreamFinished = true
                self.flushClose(tunnel)
                return
            }
            if tunnel.overflow {
                self.logExchange(tunnel: tunnel, response: tunnel.pendingResponse, error: error, networkBytes: networkBytes, note: "response too large")
                self.writeSimple(tunnel.connection, status: 502, message: "That response is too large to show in the page.")
                return
            }
            guard let http = tunnel.pendingResponse else {
                self.logExchange(tunnel: tunnel, response: nil, error: error, networkBytes: networkBytes)
                let message = error?.localizedDescription ?? "The server closed the connection."
                self.writeSimple(tunnel.connection, status: 502, message: message)
                return
            }
            if let error, tunnel.buffered.isEmpty {
                self.logExchange(tunnel: tunnel, response: http, error: error, networkBytes: networkBytes)
                self.writeSimple(tunnel.connection, status: 502, message: error.localizedDescription)
                return
            }
            self.logExchange(tunnel: tunnel, response: http, error: error, networkBytes: networkBytes)
            let framed = StashHTTPFraming.bufferedResponse(
                status: http.statusCode,
                headers: self.proxyHeaderFields(http, dropEncoding: false),
                body: tunnel.buffered,
                networkBytes: networkBytes
            )
            var message = Data(framed.head.utf8)
            message.append(framed.body)
            self.sendFinal(message, on: tunnel)
        }
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        StashTrust.decide(
            challenge: challenge,
            server: currentConfig().server,
            allowUntrusted: StashSettings.trustServerCertificate,
            completion: completionHandler
        )
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // Returning nil makes URLSession cancel the task instead of delivering the
        // 302. Stash sends "/" to "/login" when a sign-in is required, so write
        // that redirect here or the web view never opens the login page.
        queue.async {
            if let tunnel = self.tunnels[task.taskIdentifier], !tunnel.headerWritten {
                tunnel.bodySuppressed = true
                tunnel.pendingResponse = response
                let location = response.value(forHTTPHeaderField: "Location") ?? ""
                StashDebugLog.shared.add(.request, "proxy REDIRECT \(response.statusCode) \(tunnel.url) location=\(location)")
                self.writeHead(response, tunnel: tunnel, emptyBody: true)
                tunnel.upstreamFinished = true
                self.flushClose(tunnel)
            }
            completionHandler(nil)
        }
    }

    private func splitTarget(_ target: String) -> UpstreamTarget {
        if let components = URLComponents(string: target), components.host != nil {
            let path = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
            return UpstreamTarget(path: path, query: components.percentEncodedQuery)
        }
        guard let mark = target.firstIndex(of: "?") else {
            return UpstreamTarget(path: target.isEmpty ? "/" : target, query: nil)
        }
        let path = String(target[..<mark])
        let query = String(target[target.index(after: mark)...])
        return UpstreamTarget(path: path.isEmpty ? "/" : path, query: query)
    }

    private func makeUpstreamURL(server: URL, path: String, query: String?) -> URL? {
        var components = URLComponents()
        components.scheme = server.scheme
        components.host = server.host
        components.port = server.port
        let normalized = path.hasPrefix("/") ? path : "/" + path
        components.percentEncodedPath = normalized
        components.percentEncodedQuery = query
        return components.url
    }

    private func makeLocalURL(port: UInt16, path: String, query: String?) -> URL? {
        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = Int(port)
        let normalized = path.isEmpty ? "/" : (path.hasPrefix("/") ? path : "/" + path)
        components.percentEncodedPath = normalized
        components.percentEncodedQuery = query
        return components.url
    }

    private func queryString(of url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery
    }

    private func rewriteLocation(_ value: String, server: URL, port: UInt16) -> String {
        let resolved: URL?
        if let absolute = URL(string: value), absolute.host != nil {
            resolved = absolute
        } else {
            resolved = URL(string: value, relativeTo: server)?.absoluteURL
        }
        guard let resolved, let resolvedHost = resolved.host, let serverHost = server.host,
              resolvedHost.caseInsensitiveCompare(serverHost) == .orderedSame else {
            return value
        }
        let pieces = URLComponents(url: resolved, resolvingAgainstBaseURL: false)
        let path = pieces?.percentEncodedPath ?? resolved.path
        return makeLocalURL(port: port, path: path, query: pieces?.percentEncodedQuery)?.absoluteString ?? value
    }
}

enum StashTrust {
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
        if systemOK || !allowUntrusted || server == nil {
            completion(.performDefaultHandling, nil)
            return
        }
        let space = challenge.protectionSpace
        if let server, matches(host: space.host, port: space.port, server: server) {
            completion(.useCredential, URLCredential(trust: trust))
        } else {
            completion(.performDefaultHandling, nil)
        }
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

private final class ProxyClient {
    private let connection: NWConnection
    private unowned let proxy: StashProxy
    private var buffer = Data()
    private var headersComplete = false
    private var expectedBody = 0
    private var method = "GET"
    private var target = "/"
    private var headers: [(String, String)] = []
    private var stopped = false
    private let maxHeaderBytes = 64 * 1024

    init(connection: NWConnection, proxy: StashProxy) {
        self.connection = connection
        self.proxy = proxy
    }

    func start() {
        receive()
    }

    private func receive() {
        if stopped { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !self.stopped else { return }
            if let data, !data.isEmpty {
                self.buffer.append(data)
                self.consume()
            }
            if self.stopped || (self.headersComplete && self.buffer.count >= self.expectedBody) {
                return
            }
            if error != nil || isComplete {
                self.stop()
                self.connection.cancel()
                return
            }
            self.receive()
        }
    }

    private func stop() {
        guard !stopped else { return }
        stopped = true
        proxy.clientFinished(self)
    }

    private func consume() {
        if !headersComplete {
            guard let range = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if buffer.count > maxHeaderBytes {
                    proxy.writeSimple(connection, status: 431, message: "The request header is too large.")
                    stop()
                }
                return
            }
            let head = buffer.subdata(in: buffer.startIndex..<range.lowerBound)
            buffer.removeSubrange(buffer.startIndex..<range.upperBound)
            guard let text = String(data: head, encoding: .isoLatin1) else {
                proxy.writeSimple(connection, status: 400, message: "The request could not be read.")
                stop()
                return
            }
            let lines = text.components(separatedBy: "\r\n")
            let parts = lines.first?.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true) ?? []
            guard parts.count >= 2 else {
                proxy.writeSimple(connection, status: 400, message: "The request could not be read.")
                stop()
                return
            }
            method = String(parts[0])
            target = String(parts[1])
            headers = lines.dropFirst().compactMap { line in
                guard let colon = line.firstIndex(of: ":") else { return nil }
                let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
                let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                return (name, value)
            }
            if let length = headers.first(where: { $0.0.caseInsensitiveCompare("Content-Length") == .orderedSame })?.1,
               let value = Int(length) {
                expectedBody = value
            }
            if headers.contains(where: { $0.0.caseInsensitiveCompare("Transfer-Encoding") == .orderedSame && $0.1.lowercased().contains("chunked") }) && expectedBody == 0 {
                proxy.writeSimple(connection, status: 411, message: "This app needs a content length on uploads.")
                stop()
                return
            }
            if expectedBody > proxyMaxBody {
                proxy.writeSimple(connection, status: 413, message: "That upload is too large for this app to pass on.")
                stop()
                return
            }
            headersComplete = true
        }

        guard headersComplete, buffer.count >= expectedBody, !stopped else { return }
        let body = Data(buffer.prefix(expectedBody))
        let leftover = Data(buffer.dropFirst(expectedBody))
        stopped = true
        proxy.forward(method: method, target: target, headers: headers, body: body, leftover: leftover, client: connection)
        proxy.clientFinished(self)
    }

    private var proxyMaxBody: Int { 32 * 1024 * 1024 }
}
