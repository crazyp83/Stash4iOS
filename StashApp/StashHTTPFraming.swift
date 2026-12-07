import Foundation

/// HTTP framing for the on-device proxy, plus the rules for when a page
/// should skip that proxy. Kept free of Network and UIKit so tests can run it.
public enum StashHTTPFraming {
    public struct ProxiedResponse {
        public var head: String
        public var body: Data
    }

    public enum FramingError: Error, Equatable {
        case badChunk
    }

    /// The page stays on the real server after a password sign-in, even once
    /// that sign-in has saved an API key. The proxy is for a key typed by hand
    /// when there is no session cookie, and for the certificate switch.
    /// Bypass always wins so the debug screen can compare the two paths.
    public static func shouldUseProxy(
        apiKeyIsSet: Bool,
        apiKeyWasTyped: Bool,
        hasCookieSession: Bool,
        trustCertificate: Bool,
        bypass: Bool
    ) -> Bool {
        if bypass { return false }
        if trustCertificate { return true }
        if apiKeyIsSet && apiKeyWasTyped && !hasCookieSession { return true }
        return false
    }

    /// Stash stores the password sign-in in a cookie named `session`.
    public static func isSessionCookie(name: String, domain: String, server: URL) -> Bool {
        guard name == "session" else { return false }
        let host = server.host?.lowercased() ?? ""
        guard !host.isEmpty else { return false }
        let cookieHost = domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        return host == cookieHost
    }

    public static let readAPIKeyQuery = "{ configuration { general { apiKey } } }"
    /// Empty input only. `clear: true` would delete the key other clients already use.
    public static let generateAPIKeyMutation = "mutation { generateAPIKey(input: {}) }"

    /// The key from `configuration { general { apiKey } }`, or a failure message with no secret.
    public static func configurationAPIKey(from body: Data) -> Result<String, String> {
        graphqlString(from: body, path: ["configuration", "general", "apiKey"])
    }

    /// The key returned by `generateAPIKey`.
    public static func generatedAPIKey(from body: Data) -> Result<String, String> {
        graphqlString(from: body, path: ["generateAPIKey"])
    }

    private static func graphqlString(from body: Data, path: [String]) -> Result<String, String> {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return .failure("Stash did not return JSON.")
        }
        if let data = json["data"] as? [String: Any] {
            var current: Any = data
            var found = true
            for name in path {
                guard let object = current as? [String: Any], let next = object[name] else {
                    found = false
                    break
                }
                current = next
            }
            if found {
                if let text = current as? String { return .success(text) }
                if current is NSNull { return .success("") }
                return .failure("Stash returned an unexpected API key value.")
            }
        }
        if let errors = json["errors"] as? [[String: Any]],
           let message = errors.first?["message"] as? String,
           !message.isEmpty {
            return .failure(redact(message))
        }
        return .failure("Stash did not return an API key.")
    }

    public static func isLoopback(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }

    public static func isSameServer(_ url: URL, _ server: URL) -> Bool {
        guard let host = url.host, let serverHost = server.host,
              host.caseInsensitiveCompare(serverHost) == .orderedSame else { return false }
        let urlPort = url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
        let serverPort = server.port ?? (server.scheme?.lowercased() == "https" ? 443 : 80)
        return urlPort == serverPort
    }

    public static func directURL(server: URL, path: String, query: String?) -> URL? {
        var components = URLComponents()
        components.scheme = server.scheme
        components.host = server.host
        components.port = server.port
        let normalized = path.isEmpty ? "/" : (path.hasPrefix("/") ? path : "/" + path)
        components.percentEncodedPath = normalized
        components.percentEncodedQuery = query
        return components.url
    }

    public static func sanitizedURLString(_ url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return redact(url.absoluteString)
        }
        components.user = nil
        components.password = nil
        return redact(components.string ?? url.absoluteString)
    }

    public static func serverHost(from raw: String?) -> String {
        guard let raw, let url = URL(string: raw), let host = url.host, !host.isEmpty else {
            return "not set"
        }
        return host
    }

    public static func reasonPhrase(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 201: return "Created"
        case 204: return "No Content"
        case 206: return "Partial Content"
        case 301: return "Moved Permanently"
        case 302: return "Found"
        case 303: return "See Other"
        case 304: return "Not Modified"
        case 307: return "Temporary Redirect"
        case 308: return "Permanent Redirect"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 408: return "Request Timeout"
        case 411: return "Length Required"
        case 413: return "Payload Too Large"
        case 431: return "Request Header Fields Too Large"
        case 500: return "Internal Server Error"
        case 502: return "Bad Gateway"
        case 503: return "Service Unavailable"
        case 504: return "Gateway Timeout"
        default: return "Status"
        }
    }

    /// Video and audio are streamed with the upstream length so playback can seek.
    /// Everything else is buffered so the web view gets the decoded length.
    public static func shouldStream(contentType: String?) -> Bool {
        let type = contentType?.lowercased() ?? ""
        return type.hasPrefix("video/") || type.hasPrefix("audio/")
    }

    public static func chunk(_ data: Data) -> Data {
        var out = Data("\(String(data.count, radix: 16))\r\n".utf8)
        out.append(data)
        out.append(Data([13, 10]))
        return out
    }

    public static func encodeChunked(_ data: Data, chunkSize: Int = 32 * 1024) -> Data {
        let size = max(1, chunkSize)
        var out = Data()
        var offset = 0
        while offset < data.count {
            let end = min(offset + size, data.count)
            out.append(chunk(Data(data[offset..<end])))
            offset = end
        }
        out.append(Data("0\r\n\r\n".utf8))
        return out
    }

    public static func decodeChunked(_ data: Data) throws -> Data {
        let crlf = Data([13, 10])
        var index = 0
        var out = Data()
        while index < data.count {
            guard let lineEnd = data.range(of: crlf, in: index..<data.count) else {
                throw FramingError.badChunk
            }
            let line = String(data: data.subdata(in: index..<lineEnd.lowerBound), encoding: .ascii) ?? ""
            let hex = line.split(separator: ";", maxSplits: 1).first
                .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            guard let size = Int(hex, radix: 16), size >= 0 else { throw FramingError.badChunk }
            var cursor = lineEnd.upperBound
            if size == 0 { break }
            guard cursor + size <= data.count else { throw FramingError.badChunk }
            out.append(data.subdata(in: cursor..<(cursor + size)))
            cursor += size
            guard cursor + 2 <= data.count else { throw FramingError.badChunk }
            guard data.subdata(in: cursor..<(cursor + 2)) == crlf else { throw FramingError.badChunk }
            index = cursor + 2
        }
        return out
    }

    /// URLSession decodes gzip, but `expectedContentLength` stays the compressed
    /// size. Writing that shorter length, or a chunked body the web view never
    /// sees end, leaves the load unfinished. This writes the bytes we actually
    /// have, with a Content-Length that matches them.
    public static func bufferedResponse(
        status: Int,
        headers: [(String, String)],
        body: Data,
        networkBytes: Int
    ) -> ProxiedResponse {
        let encoding = headerValue("Content-Encoding", in: headers)?.lowercased() ?? ""
        let gzipMagic = body.count >= 2 && body[body.startIndex] == 0x1f && body[body.startIndex + 1] == 0x8b
        let declared = encoding.contains("gzip") || encoding.contains("br") || encoding.contains("deflate")
        let stillEncoded: Bool
        if encoding.contains("gzip") && gzipMagic {
            stillEncoded = true
        } else if declared && networkBytes == body.count {
            stillEncoded = true
        } else {
            stillEncoded = false
        }

        let drop: Set<String> = [
            "connection", "keep-alive", "proxy-authenticate", "proxy-authorization",
            "trailer", "transfer-encoding", "upgrade", "content-length", "content-encoding"
        ]
        var lines = ["HTTP/1.1 \(status) \(reasonPhrase(status))"]
        for (name, value) in headers {
            if drop.contains(name.lowercased()) { continue }
            lines.append("\(name): \(safe(value))")
        }
        if stillEncoded && !encoding.isEmpty {
            lines.append("Content-Encoding: \(safe(headerValue("Content-Encoding", in: headers) ?? encoding))")
        }
        lines.append("Content-Length: \(body.count)")
        lines.append("Connection: close")
        let head = lines.joined(separator: "\r\n") + "\r\n\r\n"
        return ProxiedResponse(head: head, body: body)
    }

    /// The page is http://127.0.0.1 when it goes through the proxy. A Secure
    /// cookie, or one pinned to the real host, is dropped and the login does not stick.
    public static func rewriteCookie(_ raw: String) -> String {
        let parts = raw.split(separator: ";", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
        guard let first = parts.first else { return raw }
        var kept = [String(first)]
        var sameSiteNone = false
        for part in parts.dropFirst() {
            let lower = part.lowercased()
            if lower == "secure" { continue }
            if lower.hasPrefix("domain=") { continue }
            if lower.hasPrefix("samesite=") && lower.contains("none") {
                sameSiteNone = true
                continue
            }
            kept.append(String(part))
        }
        if sameSiteNone {
            kept.append("SameSite=Lax")
        }
        return kept.joined(separator: "; ")
    }

    public static func redact(_ text: String) -> String {
        var result = text
        let patterns = [
            #"(?i)(apikey\s*[:=]\s*)("[^"]*"|\S+)"#,
            #"(?i)((?:set-)?cookie\s*[:=]\s*)("[^"]*"|[^\r\n]+)"#,
            #"(?i)(authorization\s*[:=]\s*)("[^"]*"|\S+)"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "$1[redacted]")
        }
        return result
    }

    /// Script and stylesheet URLs from a Stash HTML page, in document order.
    public static func referencedAssets(in html: String) -> [String] {
        var results: [String] = []
        var seen = Set<String>()
        func add(_ value: String) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.lowercased().hasPrefix("data:") { return }
            if seen.insert(trimmed).inserted {
                results.append(trimmed)
            }
        }
        if let script = try? NSRegularExpression(
            pattern: #"<script\b[^>]*?\bsrc\s*=\s*(["'])(.*?)\1"#,
            options: [.caseInsensitive]
        ) {
            let range = NSRange(html.startIndex..., in: html)
            for match in script.matches(in: html, options: [], range: range) {
                guard let capture = Range(match.range(at: 2), in: html) else { continue }
                add(String(html[capture]))
            }
        }
        if let link = try? NSRegularExpression(pattern: #"<link\b[^>]*>"#, options: [.caseInsensitive]),
           let hrefPattern = try? NSRegularExpression(pattern: #"\bhref\s*=\s*(["'])(.*?)\1"#, options: [.caseInsensitive]),
           let relPattern = try? NSRegularExpression(pattern: #"\brel\s*=\s*(["'])(.*?)\1"#, options: [.caseInsensitive]) {
            let range = NSRange(html.startIndex..., in: html)
            for match in link.matches(in: html, options: [], range: range) {
                guard let tagRange = Range(match.range, in: html) else { continue }
                let tag = String(html[tagRange])
                let rel = firstCapture(relPattern, in: tag)?.lowercased() ?? ""
                let parts = rel.split { $0 == " " || $0 == "\t" }.map(String.init)
                guard parts.contains("stylesheet") else { continue }
                if let href = firstCapture(hrefPattern, in: tag) {
                    add(href)
                }
            }
        }
        return results
    }

    public static func resolveAsset(_ reference: String, server: URL) -> URL? {
        let trimmed = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased().hasPrefix("data:") { return nil }
        if let absolute = URL(string: trimmed), absolute.scheme != nil {
            return absolute
        }
        var root = URLComponents()
        root.scheme = server.scheme
        root.host = server.host
        root.port = server.port
        root.path = "/"
        guard let base = root.url else { return nil }
        return URL(string: trimmed, relativeTo: base)?.absoluteURL
    }

    private static func firstCapture(_ regex: NSRegularExpression, in text: String) -> String? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              let capture = Range(match.range(at: 2), in: text) else { return nil }
        return String(text[capture])
    }

    private static func headerValue(_ name: String, in headers: [(String, String)]) -> String? {
        headers.first { $0.0.caseInsensitiveCompare(name) == .orderedSame }?.1
    }

    private static func safe(_ value: String) -> String {
        value.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
    }
}
