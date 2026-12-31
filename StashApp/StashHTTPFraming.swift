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

    /// Shows only the last four characters. Shorter values stay hidden.
    public static func maskedSecret(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 4 else {
            return String(repeating: "•", count: trimmed.count)
        }
        return String(repeating: "•", count: trimmed.count - 4) + trimmed.suffix(4)
    }

    /// Stash adds `default=true` when the image is a built-in placeholder, not a custom photo or logo.
    public static func isDefaultImageURL(_ url: URL) -> Bool {
        guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return false }
        return items.contains { $0.name == "default" && ($0.value ?? "").lowercased() == "true" }
    }

    /// Stash's `ServeImage` sends SVG as `image/svg+xml`. `http.DetectContentType` would otherwise call it XML or plain text.
    public static func isSVGPayload(contentType: String?, body: Data) -> Bool {
        let type = (contentType ?? "").lowercased()
        if type.contains("svg") { return true }
        if type.hasPrefix("image/") { return false }
        let sample = body.prefix(800)
        guard let text = String(data: sample, encoding: .utf8)?.lowercased() else { return false }
        return text.contains("<svg")
    }

    /// Walks a JSON value and replaces passwords, API keys, cookies, and tokens.
    public static func redactJSON(_ value: Any) -> String {
        let cleaned = redactValue(value)
        guard JSONSerialization.isValidJSONObject(cleaned),
              let data = try? JSONSerialization.data(withJSONObject: cleaned, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return redact(String(describing: value))
        }
        return redact(text)
    }

    public static func redactValue(_ value: Any) -> Any {
        if value is NSNull { return value }
        if let dict = value as? [String: Any] {
            var redacted: [String: Any] = [:]
            for (key, item) in dict {
                if secretKey(key) {
                    redacted[key] = "[redacted]"
                } else {
                    redacted[key] = redactValue(item)
                }
            }
            return redacted
        }
        if let array = value as? [Any] {
            return array.map { redactValue($0) }
        }
        if let text = value as? String {
            return redact(text)
        }
        return value
    }

    public static func decodingPath(_ error: Error) -> String {
        guard let decoding = error as? DecodingError else {
            return redact(error.localizedDescription)
        }
        switch decoding {
        case .keyNotFound(let key, let context):
            return "missing \(codingPath(context.codingPath)).\(key.stringValue) \(context.debugDescription)"
        case .typeMismatch(let type, let context):
            return "type \(type) at \(codingPath(context.codingPath)) \(context.debugDescription)"
        case .valueNotFound(let type, let context):
            return "null \(type) at \(codingPath(context.codingPath)) \(context.debugDescription)"
        case .dataCorrupted(let context):
            return "corrupt at \(codingPath(context.codingPath)) \(context.debugDescription)"
        @unknown default:
            return redact(decoding.localizedDescription)
        }
    }

    public static func redact(_ text: String) -> String {
        var result = text
        let patterns = [
            #"(?i)(api[_-]?key\s*[:=]\s*)("[^"]*"|\S+)"#,
            #"(?i)((?:set-)?cookie\s*[:=]\s*)("[^"]*"|[^\r\n]+)"#,
            #"(?i)(authorization\s*[:=]\s*)("[^"]*"|\S+)"#,
            #"(?i)(password\s*[:=]\s*)("[^"]*"|\S+)"#,
            #"(?i)(token\s*[:=]\s*)("[^"]*"|\S+)"#,
            #"(?i)(session\s*[:=]\s*)("[^"]*"|\S+)"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "$1[redacted]")
        }
        return result
    }

    /// 16 MiB. Stash `loggingSubscribe` batches can exceed the 1 MiB URLSession default.
    public static let socketMessageBytes = 16 * 1024 * 1024
    /// The socket is treated as live only after it stays up this long past `connection_ack`.
    public static let socketStableSeconds: TimeInterval = 5
    /// After repeated oversized-message failures, wait this long before opening another socket.
    public static let socketHeldRetrySeconds: TimeInterval = 60

    public static func messageTooLong(_ reason: String) -> Bool {
        let folded = reason.lowercased()
        return folded.contains("too long") || folded.contains("emsgsize")
    }

    /// Normal backoff, except three oversized-message failures stay on a 60s retry.
    public static func socketRetryDelay(attempt: Int, tooLongStreak: Int, reason: String) -> TimeInterval {
        if messageTooLong(reason), tooLongStreak >= 3 {
            return socketHeldRetrySeconds
        }
        return reconnectDelay(attempt: attempt)
    }

    /// `includeBlobs` was added to `BackupDatabaseInput` in Stash 0.31.
    public static func stashAllowsBlobBackup(_ version: String) -> Bool {
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let core = (trimmed.hasPrefix("v") || trimmed.hasPrefix("V")) ? String(trimmed.dropFirst()) : trimmed
        let parts = core.split(whereSeparator: { $0 == "." || $0 == "-" || $0 == "+" })
        func number(at index: Int) -> Int? {
            guard index < parts.count else { return nil }
            let digits = parts[index].prefix { $0.isNumber }
            guard !digits.isEmpty, let value = Int(digits) else { return nil }
            return value
        }
        guard let major = number(at: 0), let minor = number(at: 1) else { return false }
        if major > 0 { return true }
        return minor >= 31
    }

    public static func settingNameLooksSecret(_ name: String) -> Bool {
        let folded = name.lowercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "")
        return folded.contains("apikey") || folded.contains("password") || folded.contains("token") || folded.contains("secret")
    }

    private static func secretKey(_ key: String) -> Bool {
        let name = key.lowercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "")
        if settingNameLooksSecret(key) { return true }
        return ["authorization", "cookie", "setcookie", "session"].contains(name)
    }

    private static func codingPath(_ path: [CodingKey]) -> String {
        let text = path.map(\.stringValue).joined(separator: ".")
        return text.isEmpty ? "$" : text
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

    public struct ResumeDecision: Equatable {
        public let startAt: Double
        public let showsResume: Bool
        public let watched: Bool
        public let reason: String
    }

    /// A stored resume is offered when it is away from the start and the end.
    /// The end is the last 5% or the last 30 seconds. The start is under 10 seconds.
    /// Stash v0.32.0's web player saves `resume_time` as 0 once playback passes 98%.
    public static func resumeDecision(resume: Double, duration: Double) -> ResumeDecision {
        guard resume.isFinite, resume > 0 else {
            return ResumeDecision(startAt: 0, showsResume: false, watched: false, reason: "play from the start; no resume")
        }
        if duration.isFinite, duration > 0 {
            let nearEnd = resume >= duration * 0.95 || resume >= duration - 30
            if nearEnd {
                return ResumeDecision(startAt: 0, showsResume: false, watched: true, reason: "start over; resume \(Int(resume))s is near the end of \(Int(duration))s")
            }
        }
        if resume < 10 {
            return ResumeDecision(startAt: 0, showsResume: false, watched: false, reason: "play from the start; resume \(Int(resume))s is near the start")
        }
        return ResumeDecision(startAt: resume, showsResume: true, watched: false, reason: "resume from \(Int(resume))s")
    }

    /// Position stored by `sceneSaveActivity`. Near the end, Stash's player stores 0.
    public static func resumeSavePoint(position: Double, duration: Double) -> Double {
        guard position.isFinite, position > 0 else { return 0 }
        return resumeDecision(resume: position, duration: duration).watched ? 0 : position
    }

    /// Resume written when the player closes. Matches interval saves, including a cleared 0 near the end.
    /// Returns `nil` when the playhead is still at the start, so a short open does not wipe an earlier resume.
    public static func closeResumePoint(position: Double, duration: Double) -> Double? {
        guard position.isFinite, position > 1 else { return nil }
        return resumeSavePoint(position: position, duration: duration)
    }

    /// Picture in picture restore continues from the live playhead, not the offset playback started at.
    public static func pipRestoreOffset(initialStart: Double, currentTime: Double?) -> Double {
        if let currentTime, currentTime.isFinite, currentTime > 0 {
            return currentTime
        }
        guard initialStart.isFinite, initialStart > 0 else { return 0 }
        return initialStart
    }

    public struct DeviceUnlockDecision: Equatable {
        public let unlocked: Bool
        public let message: String?
    }

    /// Face ID / passcode unlock fails closed when the device cannot evaluate authentication.
    public static func deviceUnlockDecision(canEvaluate: Bool, succeeded: Bool) -> DeviceUnlockDecision {
        if !canEvaluate {
            return DeviceUnlockDecision(unlocked: false, message: "Set a device passcode to unlock Stash4iOS.")
        }
        if succeeded {
            return DeviceUnlockDecision(unlocked: true, message: nil)
        }
        return DeviceUnlockDecision(unlocked: false, message: "Unlock failed. Try again.")
    }

    /// Cover the library in the app switcher as soon as the scene is inactive or backgrounded.
    public static func shouldCoverLibrary(faceIDLock: Bool, sceneIsActive: Bool, locked: Bool) -> Bool {
        faceIDLock && (locked || !sceneIsActive)
    }

    /// Server and transport errors shown in alerts, the sign-in screen, and other UI.
    public static func displayError(_ text: String) -> String {
        let clean = redact(text).trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? "The server returned an error." : clean
    }

    /// Crash text written to `crash-pending.txt`. Secrets are stripped before the file is created.
    public static func crashRecord(_ text: String) -> String {
        redact(text)
    }

    /// Shared boolean that concurrent GraphQL calls can update without a data race.
    public final class LockedFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Bool

        public init(_ value: Bool = false) {
            stored = value
        }

        public func record(_ value: Bool) {
            lock.lock()
            stored = value
            lock.unlock()
        }

        public var value: Bool {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
    }

    /// Error (rank 4) is always kept. Trace (rank 0) is kept only when forced.
    /// With debug logging off, debug and info are dropped and warnings stay.
    public static func recordsLog(levelRank: Int, debugEnabled: Bool, force: Bool) -> Bool {
        if levelRank >= 4 || force { return true }
        if levelRank <= 0 { return false }
        if !debugEnabled && levelRank < 3 { return false }
        return true
    }

    public struct DirectPlayDecision: Equatable {
        public let playDirect: Bool
        public let reason: String
    }

    /// iOS AVPlayer can play an mp4, m4v, or mov file with h264 or hevc video and aac, mp3, or alac audio.
    /// Stash stores the ffprobe format `mov,mp4,m4a,3gp,3g2,mj2` for those containers. Empty audio is allowed.
    public static func directPlayDecision(format: String, videoCodec: String, audioCodec: String) -> DirectPlayDecision {
        let container = format.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let video = videoCodec.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let audio = audioCodec.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let containerOK = container.contains("mp4") || container.contains("m4v") || container.contains("mov")
        let videoOK = video == "h264" || video == "hevc" || video == "h265"
        let audioOK = audio.isEmpty || audio == "aac" || audio == "mp3" || audio == "alac"
        if containerOK && videoOK && audioOK {
            let audioName = audio.isEmpty ? "none" : audio
            return DirectPlayDecision(playDirect: true, reason: "direct container \(container) video \(video) audio \(audioName)")
        }
        if !containerOK {
            return DirectPlayDecision(playDirect: false, reason: "hls container \(container.isEmpty ? "unknown" : container)")
        }
        if !videoOK {
            return DirectPlayDecision(playDirect: false, reason: "hls video \(video.isEmpty ? "unknown" : video)")
        }
        return DirectPlayDecision(playDirect: false, reason: "hls audio \(audio)")
    }

    public struct FilePlayInfo: Equatable {
        public let format: String
        public let videoCodec: String
        public let audioCodec: String

        public init(format: String, videoCodec: String, audioCodec: String) {
            self.format = format
            self.videoCodec = videoCodec
            self.audioCodec = audioCodec
        }
    }

    /// A scene can have more than one file. Direct play is used when any file is iOS-playable.
    public static func sceneDirectPlayDecision(files: [FilePlayInfo]) -> DirectPlayDecision {
        guard !files.isEmpty else {
            return DirectPlayDecision(playDirect: true, reason: "direct no file metadata")
        }
        let decisions = files.map {
            directPlayDecision(format: $0.format, videoCodec: $0.videoCodec, audioCodec: $0.audioCodec)
        }
        if let playable = decisions.first(where: \.playDirect) {
            return playable
        }
        return decisions[0]
    }

    /// Index of the file used for the play decision. Prefers the first iOS-playable file.
    public static func preferredPlayFileIndex(files: [FilePlayInfo]) -> Int? {
        guard !files.isEmpty else { return nil }
        if let index = files.firstIndex(where: {
            directPlayDecision(format: $0.format, videoCodec: $0.videoCodec, audioCodec: $0.audioCodec).playDirect
        }) {
            return index
        }
        return 0
    }

    public static func httpStatusLooksUnauthorized(_ status: Int) -> Bool {
        status == 401 || status == 403
    }

    /// Pulls an HTTP status out of a transport error when the system included one.
    public static func httpStatus(from error: Error) -> Int? {
        let ns = error as NSError
        if let status = ns.userInfo["HTTPStatus"] as? Int { return status }
        if let status = ns.userInfo["statusCode"] as? Int { return status }
        return statusMentioned(in: ns.localizedDescription)
    }

    public static func statusMentioned(in text: String) -> Int? {
        let pattern = #"(?i)(?:http(?:\s+status)?|status(?:\s+code)?)\s*[:=]?\s*(401|403)\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range) else { return nil }
        for index in 1..<match.numberOfRanges {
            guard let capture = Range(match.range(at: index), in: text), !capture.isEmpty else { continue }
            if let status = Int(text[capture]) { return status }
        }
        return nil
    }

    /// True only when the failure text or status points at a rejected key or login, not a timeout or drop.
    public static func failureLooksUnauthorized(_ reason: String, status: Int? = nil) -> Bool {
        if let status, httpStatusLooksUnauthorized(status) { return true }
        if let mentioned = statusMentioned(in: reason), httpStatusLooksUnauthorized(mentioned) { return true }
        let folded = reason.lowercased()
        return folded.contains("unauthorized") || folded.contains("forbidden")
    }

    public static func socketFailureReason(_ error: Error) -> String {
        var text = error.localizedDescription
        if let status = httpStatus(from: error), !text.contains(String(status)) {
            text += " HTTP \(status)"
        }
        return text
    }

    /// Slow starts stay on the current URL. Give up only after tracks are known unplayable, or after a longer wait.
    public static let trackWatchGiveUpSeconds: TimeInterval = 16

    public enum TrackWatchAction: Equatable {
        case keepWatching
        case fallbackToHLS
        case showRecovery
        case stop
    }

    public static func trackWatchAction(
        elapsed: TimeInterval,
        playing: Bool,
        itemFailed: Bool,
        tracksLoaded: Bool,
        hasPlayableVideo: Bool,
        hasHLSFallback: Bool
    ) -> TrackWatchAction {
        if playing || itemFailed { return .stop }
        if tracksLoaded && !hasPlayableVideo {
            return hasHLSFallback ? .fallbackToHLS : .showRecovery
        }
        if elapsed >= trackWatchGiveUpSeconds && !hasPlayableVideo {
            return hasHLSFallback ? .fallbackToHLS : .showRecovery
        }
        return .keepWatching
    }

    /// Metadata rollback is only for a rejected scene update. A later resume failure keeps the saved metadata.
    public static func sceneEditShouldRollback(metadataSaved: Bool) -> Bool {
        !metadataSaved
    }

    public struct NamedStream: Equatable {
        public let label: String
        public let mimeType: String
        public let url: String

        public init(label: String, mimeType: String, url: String) {
            self.label = label
            self.mimeType = mimeType
            self.url = url
        }
    }

    /// Stash v0.32.0 labels the original file endpoint "Direct stream". Its URL is `/scene/{id}/stream`.
    public static func directStreamURL(_ streams: [NamedStream]) -> String? {
        streams.first { $0.label.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare("Direct stream") == .orderedSame }?.url
    }

    /// Stash v0.32.0 labels HLS endpoints "HLS" or "HLS 4K (2160p)" and serves them at `/scene/{id}/stream.m3u8`.
    /// The unsuffixed "HLS" label is the original-resolution transcode.
    public static func hlsStreamURL(_ streams: [NamedStream]) -> String? {
        if let exact = streams.first(where: { $0.label.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare("HLS") == .orderedSame }) {
            return exact.url
        }
        return streams.first { stream in
            let label = stream.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let mime = stream.mimeType.lowercased()
            return label.hasPrefix("hls") || mime.contains("mpegurl") || stream.url.contains(".m3u8")
        }?.url
    }

    /// Newest log text, kept at or under `limit` bytes. Older lines are replaced with a note.
    public static func capNewestLog(_ text: String, limit: Int = 5 * 1024 * 1024) -> (text: String, truncated: Bool) {
        let note = "[truncated] older log lines were omitted to keep this file under 5 MB uncompressed. Showing the newest data.\n"
        guard text.utf8.count > limit else { return (text, false) }
        let budget = limit - note.utf8.count
        guard budget > 0 else { return (String(note.prefix(max(limit, 0))), true) }
        let data = Data(text.utf8)
        var slice = data.suffix(budget)
        if let newline = slice.firstIndex(of: 0x0A) {
            let next = slice.index(after: newline)
            if next < slice.endIndex { slice = slice[next...] }
        }
        return (note + String(decoding: slice, as: UTF8.self), true)
    }

    /// 1s, 2s, 4s, 8s, 16s, then 32s. Stash v0.32.0 does not time out a graphql-transport-ws client; this is the app's retry after a drop.
    public static func reconnectDelay(attempt: Int) -> TimeInterval {
        let step = max(attempt, 1)
        return TimeInterval(1 << min(step - 1, 5))
    }

    private static func firstCapture(_ regex: NSRegularExpression, in text: String) -> String? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              let capture = Range(match.range(at: 2), in: text) else { return nil }
        return String(text[capture])
    }

}
