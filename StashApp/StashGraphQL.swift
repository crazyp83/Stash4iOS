import Foundation

/// GraphQL documents, filters, and websocket frames for Stash v0.32.
/// This file stays free of UIKit so the framing tests can compile it.
public enum StashGraphQL {
    public static let versionQuery = "{ version { version hash } }"

    public static let jobsSubscription = """
    subscription {
      jobsSubscribe {
        type
        job { id status description progress error subTasks }
      }
    }
    """

    public static let logsSubscription = """
    subscription {
      loggingSubscribe { time level message }
    }
    """

    /// `https://host` + `graphql` => `https://host/graphql`. A saved URL that already ends in that path is left alone.
    public static func endpoint(_ server: URL, suffix: String) -> URL {
        let suffixTrim = suffix.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let trimmed = server.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trimmed == suffixTrim || trimmed.hasSuffix("/" + suffixTrim) {
            return server
        }
        var components = URLComponents()
        components.scheme = server.scheme
        components.host = server.host
        components.port = server.port
        let base = trimmed.isEmpty ? "" : "/" + trimmed
        components.percentEncodedPath = base + "/" + suffixTrim
        return components.url ?? server.appendingPathComponent(suffixTrim)
    }

    public static func loginBody(username: String, password: String, returnURL: String) -> Data {
        let pairs = [
            "username": username,
            "password": password,
            "returnURL": returnURL
        ]
        let encoded = ["username", "password", "returnURL"].map { key in
            formEscape(key) + "=" + formEscape(pairs[key] ?? "")
        }.joined(separator: "&")
        return Data(encoded.utf8)
    }

    /// `application/x-www-form-urlencoded` escaping. Spaces are `%20`, which Stash's form parser accepts.
    public static func formEscape(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    public static func resolveMedia(_ raw: String?, server: URL) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if let absolute = URL(string: raw), let scheme = absolute.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            return absolute
        }
        if raw.hasPrefix("//"), let scheme = server.scheme, let url = URL(string: scheme + ":" + raw) {
            return url
        }
        if raw.hasPrefix("/") {
            return resolveRootRelative(raw, server: server)
        }
        return URL(string: raw, relativeTo: mediaDirectory(server))?.absoluteURL
            ?? endpoint(server, suffix: raw)
    }

    /// Root-relative media keeps a path prefix on the saved server URL, without repeating it.
    private static func resolveRootRelative(_ raw: String, server: URL) -> URL? {
        let prefix = mediaPathPrefix(server)
        let path: String
        let query: String?
        if let mark = raw.firstIndex(of: "?") {
            path = String(raw[..<mark])
            query = String(raw[raw.index(after: mark)...])
        } else {
            path = raw
            query = nil
        }
        let resolvedPath: String
        if prefix.isEmpty || path == prefix || path.hasPrefix(prefix + "/") {
            resolvedPath = path
        } else {
            resolvedPath = prefix + path
        }
        var components = URLComponents()
        components.scheme = server.scheme
        components.host = server.host
        components.port = server.port
        components.percentEncodedPath = resolvedPath
        if let query, !query.isEmpty {
            components.percentEncodedQuery = query
        }
        return components.url
    }

    private static func mediaPathPrefix(_ server: URL) -> String {
        let trimmed = server.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return trimmed.isEmpty ? "" : "/" + trimmed
    }

    private static func mediaDirectory(_ server: URL) -> URL {
        var components = URLComponents()
        components.scheme = server.scheme
        components.host = server.host
        components.port = server.port
        var path = server.path
        if path.isEmpty { path = "/" }
        if !path.hasSuffix("/") { path += "/" }
        components.percentEncodedPath = path
        return components.url ?? server
    }

    public struct SceneQuery {
        public var text = ""
        public var page = 1
        public var perPage = 40
        public var sort = "date"
        public var direction = "DESC"
        public var tagIDs: [String] = []
        public var includeChildTags = true
        public var performerIDs: [String] = []
        public var studioIDs: [String] = []
        public var groupIDs: [String] = []
        public var ratingAtLeast: Int?
        public var organized: Bool?
        public var dateFrom: String?
        public var dateTo: String?
        public var resolution: String?
        public var durationMin: Int?
        public var durationMax: Int?
        public var oCounterGreaterThan: Int?
        public var resumeGreaterThan: Int?
        public var playCountAtLeast: Int?
        public var unwatched = false
        public var savedObjectFilter: [String: Any]?

        public init() {}

        public func variables() -> [String: Any] {
            var find: [String: Any] = [
                "page": page,
                "per_page": perPage,
                "sort": sort,
                "direction": direction
            ]
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { find["q"] = trimmed }
            var variables: [String: Any] = ["filter": find]
            if let savedObjectFilter {
                variables["scene_filter"] = savedObjectFilter
            } else if let filter = sceneFilter() {
                variables["scene_filter"] = filter
            }
            return variables
        }

        public func sceneFilter() -> [String: Any]? {
            var filter: [String: Any] = [:]
            if let tags = ids(tagIDs, hierarchical: true, depth: includeChildTags ? -1 : 0) {
                filter["tags"] = tags
            }
            if let performers = ids(performerIDs, hierarchical: false, depth: nil) {
                filter["performers"] = performers
            }
            if let studios = ids(studioIDs, hierarchical: true, depth: -1) {
                filter["studios"] = studios
            }
            if let groups = ids(groupIDs, hierarchical: true, depth: -1) {
                filter["groups"] = groups
            }
            if let ratingAtLeast, ratingAtLeast > 0 {
                filter["rating100"] = ["value": max(0, ratingAtLeast - 1), "modifier": "GREATER_THAN"]
            }
            if let organized {
                filter["organized"] = organized
            }
            let from = dateFrom?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let to = dateTo?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !from.isEmpty, !to.isEmpty {
                filter["date"] = ["value": from, "value2": to, "modifier": "BETWEEN"]
            } else if !from.isEmpty {
                filter["date"] = ["value": from, "modifier": "GREATER_THAN"]
            } else if !to.isEmpty {
                filter["date"] = ["value": to, "modifier": "LESS_THAN"]
            }
            if let resolution, !resolution.isEmpty {
                filter["resolution"] = ["value": resolution, "modifier": "EQUALS"]
            }
            if let durationMin, let durationMax {
                filter["duration"] = ["value": durationMin, "value2": durationMax, "modifier": "BETWEEN"]
            } else if let durationMin {
                filter["duration"] = ["value": durationMin, "modifier": "GREATER_THAN"]
            } else if let durationMax {
                filter["duration"] = ["value": durationMax, "modifier": "LESS_THAN"]
            }
            if let oCounterGreaterThan {
                filter["o_counter"] = ["value": oCounterGreaterThan, "modifier": "GREATER_THAN"]
            }
            if let resumeGreaterThan {
                filter["resume_time"] = ["value": resumeGreaterThan, "modifier": "GREATER_THAN"]
            }
            if let playCountAtLeast {
                filter["play_count"] = ["value": playCountAtLeast - 1, "modifier": "GREATER_THAN"]
            }
            if unwatched {
                filter["play_count"] = ["value": 0, "modifier": "EQUALS"]
            }
            return filter.isEmpty ? nil : filter
        }

        private func ids(_ values: [String], hierarchical: Bool, depth: Int?) -> [String: Any]? {
            let cleaned = values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            guard !cleaned.isEmpty else { return nil }
            var criterion: [String: Any] = ["value": cleaned, "modifier": "INCLUDES"]
            if hierarchical, let depth {
                criterion["depth"] = depth
            }
            return criterion
        }
    }

    public static func findVariables(text: String, page: Int, perPage: Int, sort: String, direction: String) -> [String: Any] {
        var find: [String: Any] = [
            "page": page,
            "per_page": perPage,
            "sort": sort,
            "direction": direction
        ]
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { find["q"] = trimmed }
        return ["filter": find]
    }

    public static func scanInput(
        rescan: Bool,
        covers: Bool,
        previews: Bool,
        imagePreviews: Bool,
        sprites: Bool,
        phashes: Bool,
        imagePhashes: Bool,
        thumbnails: Bool,
        clipPreviews: Bool
    ) -> [String: Any] {
        [
            "rescan": rescan,
            "scanGenerateCovers": covers,
            "scanGeneratePreviews": previews,
            "scanGenerateImagePreviews": imagePreviews,
            "scanGenerateSprites": sprites,
            "scanGeneratePhashes": phashes,
            "scanGenerateImagePhashes": imagePhashes,
            "scanGenerateThumbnails": thumbnails,
            "scanGenerateClipPreviews": clipPreviews
        ]
    }

    public static func generateInput(
        covers: Bool,
        sprites: Bool,
        previews: Bool,
        markers: Bool,
        phashes: Bool,
        imageThumbnails: Bool,
        overwrite: Bool
    ) -> [String: Any] {
        [
            "covers": covers,
            "sprites": sprites,
            "previews": previews,
            "markers": markers,
            "phashes": phashes,
            "imageThumbnails": imageThumbnails,
            "overwrite": overwrite
        ]
    }

    public static func autoTagInput(performers: Bool, studios: Bool, tags: Bool) -> [String: Any] {
        var input: [String: Any] = [:]
        if performers { input["performers"] = ["*"] }
        if studios { input["studios"] = ["*"] }
        if tags { input["tags"] = ["*"] }
        return input
    }

    public static func cleanInput(dryRun: Bool) -> [String: Any] {
        ["dryRun": dryRun]
    }

    public static func cleanGeneratedInput(dryRun: Bool) -> [String: Any] {
        [
            "sprites": true,
            "screenshots": true,
            "transcodes": true,
            "markers": false,
            "imageThumbnails": false,
            "blobFiles": false,
            "dryRun": dryRun
        ]
    }

    /// First matching source only, which is how Stash's identify task is defined.
    public static func identifyInput(scraperID: String?, stashBoxEndpoint: String?) -> [String: Any]? {
        var source: [String: Any] = [:]
        let scraper = scraperID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let endpoint = stashBoxEndpoint?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !scraper.isEmpty {
            source["scraper_id"] = scraper
        } else if !endpoint.isEmpty {
            source["stash_box_endpoint"] = endpoint
        } else {
            return nil
        }
        return [
            "sources": [["source": source]],
            "options": [
                "setCoverImage": true,
                "setOrganized": false,
                "skipMultipleMatches": true,
                "skipSingleNamePerformers": true
            ]
        ]
    }

    public static func wsConnectionInit() -> String {
        #"{"type":"connection_init","payload":{}}"#
    }

    public static func wsSubscribe(id: String, query: String) -> String {
        let payload: [String: Any] = ["query": query]
        let message: [String: Any] = ["id": id, "type": "subscribe", "payload": payload]
        return jsonString(message)
    }

    public static func wsPong() -> String {
        #"{"type":"pong"}"#
    }

    public enum WSEvent: Equatable {
        case ack
        case ping
        case next(id: String, payload: Data)
        case error(message: String)
        case complete
        case connectionError(message: String)
        case ignored(String)
    }

    public static func parseWS(_ text: String) -> WSEvent {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else {
            return .ignored("unreadable")
        }
        switch type {
        case "connection_ack":
            return .ack
        case "ping":
            return .ping
        case "pong", "ka":
            return .ignored(type)
        case "next":
            let id = json["id"] as? String ?? ""
            let payload = json["payload"] ?? [:]
            return .next(id: id, payload: jsonData(payload))
        case "error":
            return .error(message: StashHTTPFraming.redact(message(from: json["payload"])))
        case "complete":
            return .complete
        case "connection_error":
            return .connectionError(message: StashHTTPFraming.redact(message(from: json["payload"])))
        default:
            return .ignored(type)
        }
    }

    public static func operationLabel(_ document: String) -> String {
        let flat = document.replacingOccurrences(of: "\n", with: " ")
        if let range = flat.range(of: #"\b(query|mutation|subscription)\b\s+([A-Za-z0-9_]+)"#, options: .regularExpression) {
            return String(flat[range])
        }
        let trimmed = flat.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(48))
    }

    private static func message(from payload: Any?) -> String {
        if let text = payload as? String, !text.isEmpty { return text }
        if let object = payload as? [String: Any] {
            if let text = object["message"] as? String, !text.isEmpty { return text }
        }
        if let rows = payload as? [[String: Any]] {
            let texts = rows.compactMap { $0["message"] as? String }.filter { !$0.isEmpty }
            if !texts.isEmpty { return texts.joined(separator: "; ") }
        }
        return "the server rejected the subscription"
    }

    private static func jsonString(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else {
            return #"{"type":"subscribe"}"#
        }
        return text
    }

    private static func jsonData(_ object: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }
}
