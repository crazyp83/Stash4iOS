import Foundation

/// URL and GraphQL helpers that do not depend on Network or UIKit.
public enum StashHTTPFraming {
    public struct StashGraphQLError: Error, Equatable {
        public let message: String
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
    public static func configurationAPIKey(from body: Data) -> Result<String, StashGraphQLError> {
        graphqlString(from: body, path: ["configuration", "general", "apiKey"])
    }

    /// The key returned by `generateAPIKey`.
    public static func generatedAPIKey(from body: Data) -> Result<String, StashGraphQLError> {
        graphqlString(from: body, path: ["generateAPIKey"])
    }

    private static func graphqlString(from body: Data, path: [String]) -> Result<String, StashGraphQLError> {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return .failure(StashGraphQLError(message: "Stash did not return JSON."))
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
                return .failure(StashGraphQLError(message: "Stash returned an unexpected API key value."))
            }
        }
        if let errors = json["errors"] as? [[String: Any]],
           let message = errors.first?["message"] as? String,
           !message.isEmpty {
            return .failure(StashGraphQLError(message: redact(message)))
        }
        return .failure(StashGraphQLError(message: "Stash did not return an API key."))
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

}
