import AVFoundation
import Foundation
import SwiftDraw
import UIKit

enum StashPicture {
    case raster(UIImage)
    case svg(UIImage)
    case placeholder(reason: String, contentType: String)
}

final class PictureBox: NSObject {
    let picture: StashPicture
    init(_ picture: StashPicture) { self.picture = picture }
}

enum StashAPIError: LocalizedError {
    case noServer
    case unauthorized
    case message(String)

    var errorDescription: String? {
        switch self {
        case .noServer:
            return "Set a server address first."
        case .unauthorized:
            return "The server asked you to sign in."
        case .message(let message):
            return StashHTTPFraming.displayError(message)
        }
    }
}

final class StashClient: NSObject, URLSessionDelegate, URLSessionWebSocketDelegate {
    static let shared = StashClient()

    var onJob: ((String, StashJob) -> Void)?
    var onLogs: (([StashLogLine]) -> Void)?
    var onSocket: ((String) -> Void)?
    private let lastGraphQLAuth = StashHTTPFraming.LockedFlag()
    var lastGraphQLUsedAPIKey: Bool { lastGraphQLAuth.value }

    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.httpCookieStorage = HTTPCookieStorage.shared
        configuration.httpCookieAcceptPolicy = .always
        configuration.httpShouldSetCookies = true
        configuration.timeoutIntervalForRequest = 60
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    private let pictureCache = NSCache<NSURL, PictureBox>()
    private let socketLock = NSLock()
    private var socketTask: URLSessionWebSocketTask?
    private var socketGeneration = 0
    private var socketStopped = true
    private var socketFailed = false
    private var socketAcked = false
    private var tooLongStreak = 0
    private var liveConfirmItem: DispatchWorkItem?
    private var socketSessionFallback = false
    private var socketAccepting = true
    private var reconnectAttempt = 0
    private var reconnectItem: DispatchWorkItem?
    private var streamCounts: [String: Int] = [:]
    private var streamWindow = Date()
    private let networkLock = NSLock()
    private var networkOffline = false
    private var offlineNoted = false
    private var logCounter = 0

    private override init() {
        super.init()
        pictureCache.countLimit = 240
    }

    func server() throws -> URL {
        guard let url = StashSettings.serverURL.flatMap({ StashSettings.validatedServerURL(from: $0) }) else {
            throw StashAPIError.noServer
        }
        return url
    }

    func version() async throws -> (version: String, hash: String, usedAPIKey: Bool) {
        let tracked = try await graphqlTracking(query: StashGraphQL.versionQuery, variables: nil)
        let node = tracked.data["version"] as? [String: Any]
        let version = node?["version"] as? String ?? ""
        let hash = node?["hash"] as? String ?? ""
        if version.isEmpty && hash.isEmpty {
            throw StashAPIError.message("Stash didn't return a version.")
        }
        return (version, hash, tracked.usedAPIKey)
    }

    func login(username: String, password: String) async throws {
        let server = try server()
        var request = URLRequest(url: StashGraphQL.endpoint(server, suffix: "login"))
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = StashGraphQL.loginBody(username: username, password: password, returnURL: "/")
        StashDebugLog.shared.log(.info, "auth", "POST /login started")
        applyAuth(&request, includeKey: false)
        let started = Date()
        let (body, http) = try await send(request)
        if (200...299).contains(http.statusCode) {
            StashSettings.rememberSessionCookie(for: server)
        }
        let cookie = StashSettings.hasSessionCookie ? "yes" : "no"
        StashDebugLog.shared.log(
            (200...299).contains(http.statusCode) ? .info : .error,
            "auth",
            "POST /login \(http.statusCode) \(milliseconds(since: started))ms sessionCookie \(cookie)"
        )
        if http.statusCode == 401 {
            throw StashAPIError.message("Username or password is invalid.")
        }
        guard (200...299).contains(http.statusCode) else {
            throw StashAPIError.message(plainText(body) ?? "Sign-in failed (HTTP \(http.statusCode)).")
        }
        if !StashSettings.hasSessionCookie {
            StashDebugLog.shared.log(.warn, "auth", "sign-in returned success without a session cookie")
        }
    }

    func logout() async {
        guard let server = try? server() else { return }
        var request = URLRequest(url: StashGraphQL.endpoint(server, suffix: "logout"))
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        applyAuth(&request, includeKey: false)
        _ = try? await send(request)
        StashSettings.clearCookies(for: server)
        pictureCache.removeAllObjects()
    }

    /// `false` when `/login` redirects away, which is Stash with no password configured.
    func loginRequiresPassword() async throws -> Bool {
        let server = try server()
        let probe = RedirectProbe(server: server, allowUntrusted: StashSettings.trustServerCertificate)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.httpCookieAcceptPolicy = .never
        let session = URLSession(configuration: configuration, delegate: probe, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: StashGraphQL.endpoint(server, suffix: "login"))
        request.httpMethod = "GET"
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        StashDebugLog.shared.add(.request, "GET /login \(status)\(probe.redirected ? " redirect" : "")")
        if probe.redirected || (300...399).contains(status) { return false }
        if status == 200, let text = String(data: data, encoding: .utf8), text.contains("password") {
            return true
        }
        return status != 200
    }

    func readAPIKey() async throws -> String {
        let (body, _, _) = try await raw(query: StashHTTPFraming.readAPIKeyQuery, variables: nil, label: "read API key")
        switch StashHTTPFraming.configurationAPIKey(from: body) {
        case .success(let key):
            return key.trimmingCharacters(in: .whitespacesAndNewlines)
        case .failure(let error):
            throw StashAPIError.message(error.message)
        }
    }

    /// Sends `generateAPIKey(input: {})` only when the server has no key. It never sends `clear`.
    func generateAPIKey() async throws -> String {
        let existing = try await readAPIKey()
        if !existing.isEmpty {
            StashDebugLog.shared.add(.diagnostic, "Skipped generateAPIKey because a key already exists")
            return existing
        }
        StashDebugLog.shared.log(.debug, "auth", "creating an API key because the server has none")
        return try await sendGenerateAPIKey()
    }

    /// Replaces the server's only API key. Stash stores one key, so other clients lose the old one. Never sends `clear`.
    func replaceAPIKey() async throws -> String {
        StashDebugLog.shared.log(.debug, "auth", "generating a new API key to replace the existing one")
        return try await sendGenerateAPIKey()
    }

    private func sendGenerateAPIKey() async throws -> String {
        let (body, _, _) = try await raw(query: StashHTTPFraming.generateAPIKeyMutation, variables: nil, label: "generateAPIKey")
        switch StashHTTPFraming.generatedAPIKey(from: body) {
        case .success(let key):
            let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { throw StashAPIError.message("Stash didn't return an API key.") }
            return trimmed
        case .failure(let error):
            throw StashAPIError.message(error.message)
        }
    }

    func scenes(_ query: StashGraphQL.SceneQuery) async throws -> (count: Int, items: [StashScene]) {
        try await fetchPage(StashScene.self, query: Self.findScenes, variables: query.variables(), root: "findScenes", list: "scenes")
    }

    func scene(id: String) async throws -> (StashScene, [StreamEndpoint]) {
        let data = try await graphql(query: Self.findScene, variables: ["id": id])
        guard let node = data["findScene"], !(node is NSNull) else {
            throw StashAPIError.message("That scene is no longer on the server.")
        }
        let scene = try decode(StashScene.self, from: node)
        let streams = (data["sceneStreams"] as? [Any] ?? []).compactMap { try? decode(StreamEndpoint.self, from: $0) }
        return (scene, streams)
    }

    func deleteScene(id: String) async throws {
        let input: [String: Any] = ["id": id, "delete_file": false, "delete_generated": false]
        _ = try await graphql(query: Self.destroyScene, variables: ["input": input])
    }

    func identifyScene(id: String, scraperID: String) async throws {
        guard var input = StashGraphQL.identifyInput(scraperID: scraperID, stashBoxEndpoint: nil) else {
            throw StashAPIError.message("Choose a scraper first.")
        }
        input["sceneIDs"] = [id]
        _ = try await graphql(query: Self.identifyMutation, variables: ["input": input])
    }

    func updateScene(id: String, fields: [String: Any]) async throws {
        var input = fields
        input["id"] = id
        _ = try await graphql(query: Self.updateScene, variables: ["input": input])
    }

    func sceneAddO(id: String) async throws -> Int { try await historyCount(Self.addO, id: id, root: "sceneAddO") }
    func sceneDeleteO(id: String) async throws -> Int { try await historyCount(Self.deleteO, id: id, root: "sceneDeleteO") }
    func sceneAddPlay(id: String) async throws -> Int { try await historyCount(Self.addPlay, id: id, root: "sceneAddPlay") }
    func sceneDeletePlay(id: String) async throws -> Int { try await historyCount(Self.deletePlay, id: id, root: "sceneDeletePlay") }

    func saveResume(id: String, seconds: Double) async throws {
        try await saveActivity(id: id, resume: seconds, playDuration: nil)
    }

    /// Stash v0.32.0 `sceneSaveActivity` sets `resume_time` and adds `playDuration` to `play_duration`.
    func saveActivity(id: String, resume: Double?, playDuration: Double?) async throws {
        var variables: [String: Any] = ["id": id]
        if let resume { variables["resume"] = resume }
        if let playDuration, playDuration > 0 { variables["playDuration"] = playDuration }
        _ = try await graphql(query: Self.saveActivity, variables: variables)
    }

    func createMarker(sceneID: String, title: String, seconds: Double, tagID: String) async throws {
        let input: [String: Any] = [
            "title": title,
            "seconds": seconds,
            "scene_id": sceneID,
            "primary_tag_id": tagID
        ]
        _ = try await graphql(query: Self.createMarker, variables: ["input": input])
    }

    func deleteMarker(id: String) async throws {
        _ = try await graphql(query: Self.deleteMarker, variables: ["id": id])
    }

    func performers(text: String, page: Int, sort: String, direction: String, gender: String? = nil) async throws -> (count: Int, items: [StashPerformer]) {
        var variables = StashGraphQL.findVariables(text: text, page: page, perPage: 40, sort: sort, direction: direction)
        let selected = gender?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !selected.isEmpty {
            variables["performer_filter"] = ["gender": ["value": selected, "modifier": "EQUALS"]]
        }
        return try await fetchPage(StashPerformer.self, query: Self.findPerformers, variables: variables, root: "findPerformers", list: "performers")
    }

    func performer(id: String) async throws -> StashPerformer {
        try await object(StashPerformer.self, query: Self.findPerformer, variables: ["id": id], root: "findPerformer")
    }

    func updatePerformer(id: String, fields: [String: Any]) async throws {
        var input = fields
        input["id"] = id
        _ = try await graphql(query: Self.updatePerformer, variables: ["input": input])
    }

    func studios(text: String, page: Int, sort: String, direction: String) async throws -> (count: Int, items: [StashStudio]) {
        try await fetchPage(StashStudio.self, query: Self.findStudios, variables: StashGraphQL.findVariables(text: text, page: page, perPage: 40, sort: sort, direction: direction), root: "findStudios", list: "studios")
    }

    func studio(id: String) async throws -> StashStudio {
        try await object(StashStudio.self, query: Self.findStudio, variables: ["id": id], root: "findStudio")
    }

    func updateStudio(id: String, fields: [String: Any]) async throws {
        var input = fields
        input["id"] = id
        _ = try await graphql(query: Self.updateStudio, variables: ["input": input])
    }

    func tags(text: String, page: Int, sort: String, direction: String) async throws -> (count: Int, items: [StashTag]) {
        try await fetchPage(StashTag.self, query: Self.findTags, variables: StashGraphQL.findVariables(text: text, page: page, perPage: 60, sort: sort, direction: direction), root: "findTags", list: "tags")
    }

    func tag(id: String) async throws -> StashTag {
        try await object(StashTag.self, query: Self.findTag, variables: ["id": id], root: "findTag")
    }

    func updateTag(id: String, fields: [String: Any]) async throws {
        var input = fields
        input["id"] = id
        _ = try await graphql(query: Self.updateTag, variables: ["input": input])
    }

    func groups(text: String, page: Int, sort: String, direction: String) async throws -> (count: Int, items: [StashGroup]) {
        try await fetchPage(StashGroup.self, query: Self.findGroups, variables: StashGraphQL.findVariables(text: text, page: page, perPage: 40, sort: sort, direction: direction), root: "findGroups", list: "groups")
    }

    func group(id: String) async throws -> StashGroup {
        try await object(StashGroup.self, query: Self.findGroup, variables: ["id": id], root: "findGroup")
    }

    func updateGroup(id: String, fields: [String: Any]) async throws {
        var input = fields
        input["id"] = id
        _ = try await graphql(query: Self.updateGroup, variables: ["input": input])
    }

    func galleries(text: String, page: Int, sort: String, direction: String) async throws -> (count: Int, items: [StashGallery]) {
        try await fetchPage(StashGallery.self, query: Self.findGalleries, variables: StashGraphQL.findVariables(text: text, page: page, perPage: 40, sort: sort, direction: direction), root: "findGalleries", list: "galleries")
    }

    func gallery(id: String) async throws -> StashGallery {
        try await object(StashGallery.self, query: Self.findGallery, variables: ["id": id], root: "findGallery")
    }

    func updateGallery(id: String, fields: [String: Any]) async throws {
        var input = fields
        input["id"] = id
        _ = try await graphql(query: Self.updateGallery, variables: ["input": input])
    }

    func images(text: String, page: Int, sort: String, direction: String, galleryID: String?) async throws -> (count: Int, items: [StashImage]) {
        var variables = StashGraphQL.findVariables(text: text, page: page, perPage: 40, sort: sort, direction: direction)
        if let galleryID {
            variables["image_filter"] = ["galleries": ["value": [galleryID], "modifier": "INCLUDES"]]
        }
        return try await fetchPage(StashImage.self, query: Self.findImages, variables: variables, root: "findImages", list: "images")
    }

    func image(id: String) async throws -> StashImage {
        try await object(StashImage.self, query: Self.findImage, variables: ["id": id], root: "findImage")
    }

    func updateImage(id: String, fields: [String: Any]) async throws {
        var input = fields
        input["id"] = id
        _ = try await graphql(query: Self.updateImage, variables: ["input": input])
    }

    func markers(text: String, page: Int) async throws -> (count: Int, items: [StashMarker]) {
        try await fetchPage(StashMarker.self, query: Self.findMarkers, variables: StashGraphQL.findVariables(text: text, page: page, perPage: 40, sort: "created_at", direction: "DESC"), root: "findSceneMarkers", list: "scene_markers")
    }

    func savedFilters(mode: String) async throws -> [SavedFilterItem] {
        let data = try await graphql(
            query: Self.findSavedFilters,
            variables: ["mode": mode]
        )
        let rows = data["findSavedFilters"] as? [Any] ?? []
        return rows.compactMap { row in
            guard let object = row as? [String: Any], let id = object["id"] as? String else { return nil }
            let find = object["find_filter"] as? [String: Any]
            let objectFilter = object["object_filter"] as? [String: Any] ?? [:]
            return SavedFilterItem(
                id: id,
                name: object["name"] as? String ?? "Saved filter",
                sort: find?["sort"] as? String,
                direction: find?["direction"] as? String,
                query: find?["q"] as? String,
                objectFilter: objectFilter
            )
        }
    }

    func configuration() async throws -> ServerConfig {
        let data = try await graphql(query: Self.configuration, variables: nil)
        guard let node = data["configuration"] else { throw StashAPIError.message("Stash didn't return settings.") }
        return try decode(ServerConfig.self, from: node)
    }

    func configureGeneral(_ input: [String: Any]) async throws {
        _ = try await graphql(query: Self.configureGeneral, variables: ["input": input])
    }

    func configureInterface(_ input: [String: Any]) async throws {
        _ = try await graphql(query: Self.configureInterface, variables: ["input": input])
    }

    func plugins() async throws -> [StashPlugin] {
        let data = try await graphql(query: Self.plugins, variables: nil)
        return try (data["plugins"] as? [Any] ?? []).map { try decode(StashPlugin.self, from: $0) }
    }

    func scrapers() async throws -> [StashScraper] {
        let data = try await graphql(query: Self.scrapers, variables: nil)
        return try (data["listScrapers"] as? [Any] ?? []).map { try decode(StashScraper.self, from: $0) }
    }

    func pluginTasks() async throws -> [StashPluginTask] {
        let data = try await graphql(query: Self.pluginTasks, variables: nil)
        return try (data["pluginTasks"] as? [Any] ?? []).map { try decode(StashPluginTask.self, from: $0) }
    }

    func jobs() async throws -> [StashJob] {
        let data = try await graphql(query: Self.jobQueue, variables: nil)
        return try (data["jobQueue"] as? [Any] ?? []).map { try decode(StashJob.self, from: $0) }
    }

    func logs() async throws -> [StashLogLine] {
        let data = try await graphql(query: Self.logs, variables: nil)
        return logLines(from: data["logs"] as? [Any] ?? [], resetCounter: true)
    }

    func startJob(query: String, input: [String: Any], root: String) async throws -> String {
        let data = try await graphql(query: query, variables: ["input": input])
        if let text = data[root] as? String, !text.isEmpty { return text }
        if let number = data[root] as? NSNumber { return number.stringValue }
        throw StashAPIError.message("Stash didn't start the task.")
    }

    func runPluginTask(pluginID: String, taskName: String) async throws -> String {
        let data = try await graphql(
            query: Self.runPlugin,
            variables: ["plugin": pluginID, "task": taskName]
        )
        if let text = data["runPluginTask"] as? String { return text }
        if let number = data["runPluginTask"] as? NSNumber { return number.stringValue }
        throw StashAPIError.message("Stash didn't start the plugin task.")
    }

    func stopJob(id: String) async throws {
        _ = try await graphql(query: Self.stopJob, variables: ["id": id])
    }

    func stopAllJobs() async throws {
        _ = try await graphql(query: Self.stopAll, variables: nil)
    }

    func image(_ url: URL) async -> UIImage? {
        switch await picture(url) {
        case .raster(let image), .svg(let image):
            return image
        case .placeholder:
            return nil
        }
    }

    func picture(_ url: URL) async -> StashPicture {
        await picture(url, includeKey: true)
    }

    private func picture(_ url: URL, includeKey: Bool) async -> StashPicture {
        if includeKey, let cached = pictureCache.object(forKey: url as NSURL) {
            return cached.picture
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let sendKey = includeKey && StashSettings.usesAPIKey
        applyAuth(&request, includeKey: sendKey)
        let safeURL = StashHTTPFraming.sanitizedURLString(url)
        do {
            let (data, http) = try await send(request)
            if http.statusCode == 401, sendKey, StashSettings.hasSessionCookie {
                StashDebugLog.shared.log(.debug, "auth", "API key was rejected for an image; retrying with the session cookie")
                return await picture(url, includeKey: false)
            }
            let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? ""
            let picture = decodePicture(url: url, data: data, status: http.statusCode, contentType: contentType)
            switch picture {
            case .placeholder(let reason, let type):
                StashDebugLog.shared.log(.warn, "image", "\(reason) type=\(type.isEmpty ? "unknown" : type) \(safeURL) \(data.count) bytes")
                if !reason.hasPrefix("HTTP") {
                    pictureCache.setObject(PictureBox(picture), forKey: url as NSURL)
                }
            case .svg:
                StashDebugLog.shared.log(.debug, "image", "rendered SVG type=\(contentType) \(safeURL) \(data.count) bytes")
                pictureCache.setObject(PictureBox(picture), forKey: url as NSURL)
            case .raster:
                StashDebugLog.shared.log(.trace, "image", "loaded \(safeURL) \(data.count) bytes")
                pictureCache.setObject(PictureBox(picture), forKey: url as NSURL)
            }
            return picture
        } catch {
            StashDebugLog.shared.log(.warn, "image", "failed \(safeURL) \(error.localizedDescription)")
            return .placeholder(reason: error.localizedDescription, contentType: "")
        }
    }

    private func decodePicture(url: URL, data: Data, status: Int, contentType: String) -> StashPicture {
        guard (200...299).contains(status) else {
            return .placeholder(reason: "HTTP \(status)", contentType: contentType)
        }
        if StashHTTPFraming.isDefaultImageURL(url) {
            return .placeholder(reason: "Stash default placeholder", contentType: contentType)
        }
        if StashHTTPFraming.isSVGPayload(contentType: contentType, body: data) {
            if let image = UIImage(svgData: data), image.size.width > 0 {
                return .svg(image)
            }
            return .placeholder(reason: "SVG did not render", contentType: contentType)
        }
        if let image = UIImage(data: data), image.size.width > 0 {
            return .raster(image)
        }
        return .placeholder(reason: "could not decode", contentType: contentType)
    }

    /// Reads response headers and cancels before a stream body is downloaded.
    func responseStatus(_ url: URL) async throws -> Int {
        let status = try await responseStatus(url, includeKey: true)
        if status == 401, StashSettings.usesAPIKey, StashSettings.hasSessionCookie {
            StashDebugLog.shared.log(.debug, "auth", "API key was rejected for a stream; retrying with the session cookie")
            return try await responseStatus(url, includeKey: false)
        }
        return status
    }

    /// Stream status for the chosen auth mode. Does not retry with the session cookie.
    func streamAuthStatus(_ url: URL, includeKey: Bool) async throws -> Int {
        try await responseStatus(url, includeKey: includeKey)
    }

    private func responseStatus(_ url: URL, includeKey: Bool) async throws -> Int {
        let server = try server()
        let probe = HeaderProbe(server: server, allowUntrusted: StashSettings.trustServerCertificate)
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 20
        configuration.httpCookieStorage = HTTPCookieStorage.shared
        let session = URLSession(configuration: configuration, delegate: probe, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        applyAuth(&request, includeKey: includeKey)
        let started = Date()
        let status = try await probe.run(session: session, request: request)
        logHTTP(request, response: probe.response, bytes: 0, started: started, variables: nil, failed: !(200...299).contains(status) && status != 206)
        return status
    }

    func playerItem(for url: URL, includeKey: Bool = true) -> AVPlayerItem {
        var headers: [String: String] = [:]
        if includeKey, StashSettings.usesAPIKey, let key = StashSettings.apiKey, !key.isEmpty {
            headers["ApiKey"] = key
        }
        if let cookies = HTTPCookieStorage.shared.cookies(for: url), !cookies.isEmpty {
            let fields = HTTPCookie.requestHeaderFields(with: cookies)
            if let cookie = fields["Cookie"], !cookie.isEmpty {
                headers["Cookie"] = cookie
            }
        }
        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        return AVPlayerItem(asset: asset)
    }

    func mediaURL(_ raw: String?) -> URL? {
        guard let server = try? server() else { return nil }
        return StashGraphQL.resolveMedia(raw, server: server)
    }

    func setNetworkOffline(_ offline: Bool) {
        networkLock.lock()
        let was = networkOffline
        networkOffline = offline
        if !offline { offlineNoted = false }
        networkLock.unlock()
        guard was != offline else { return }
        if offline {
            reconnectItem?.cancel()
            reconnectItem = nil
            StashDebugLog.shared.log(.info, "network", "offline; websocket reconnect and job polling paused")
            return
        }
        reconnectItem?.cancel()
        reconnectItem = nil
        socketLock.lock()
        reconnectAttempt = 0
        let accepting = socketAccepting
        let stopped = socketStopped
        socketLock.unlock()
        StashDebugLog.shared.log(.info, "network", "online; reconnecting now")
        guard accepting, !stopped else { return }
        openSocket(includeKey: !socketSessionFallback)
    }

    func isNetworkOffline() -> Bool {
        networkLock.lock()
        defer { networkLock.unlock() }
        return networkOffline
    }

    func connectSocket() {
        openFresh(reason: "connect", includeKey: true)
    }

    /// Closes the socket without scheduling a retry. Used when the app is in the background.
    func suspendSocket() {
        flushStreamSummary(reason: "before background")
        reconnectItem?.cancel()
        reconnectItem = nil
        socketLock.lock()
        socketAccepting = false
        socketLock.unlock()
        StashDebugLog.shared.log(.info, "websocket", "closed for background")
        disconnectSocket(accepting: false)
    }

    /// Opens a new socket after the app returns to the foreground.
    func resumeSocket() {
        StashDebugLog.shared.log(.info, "websocket", "reconnecting after foreground")
        openFresh(reason: "foreground", includeKey: true)
    }

    private func openFresh(reason: String, includeKey: Bool) {
        reconnectItem?.cancel()
        reconnectItem = nil
        socketLock.lock()
        socketAccepting = true
        reconnectAttempt = 0
        socketLock.unlock()
        if includeKey { socketSessionFallback = false }
        StashDebugLog.shared.log(.info, "websocket", "opening socket \(reason)")
        openSocket(includeKey: includeKey)
    }

    private func reconnectSocketWithoutKey(generation: Int) {
        socketLock.lock()
        let current = socketGeneration
        socketLock.unlock()
        guard current == generation else { return }
        openSocket(includeKey: false)
    }

    private func openSocket(includeKey: Bool) {
        guard let server = try? server() else { return }
        socketLock.lock()
        let previous = socketTask
        socketTask = nil
        socketGeneration += 1
        let generation = socketGeneration
        socketStopped = false
        socketFailed = false
        socketAcked = false
        socketLock.unlock()
        previous?.cancel(with: .goingAway, reason: nil)

        let url = websocketURL(server)
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        applyAuth(&request, includeKey: includeKey)
        // Stash v0.32.0 negotiates graphql-transport-ws. ApiKey is the handshake header, not connection_init.
        // KeepAlivePingInterval is only for the graphql-ws subprotocol, so this socket is not server-pinged.
        request.setValue("graphql-transport-ws", forHTTPHeaderField: "Sec-WebSocket-Protocol")
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = StashHTTPFraming.socketMessageBytes
        liveConfirmItem?.cancel()
        liveConfirmItem = nil
        socketLock.lock()
        socketTask = task
        socketLock.unlock()
        task.resume()
        let auth = includeKey && StashSettings.usesAPIKey ? "ApiKey header" : "session cookie"
        StashDebugLog.shared.log(.debug, "auth", "websocket connecting with \(auth)")
        StashDebugLog.shared.add(.request, "websocket connecting \(StashHTTPFraming.sanitizedURLString(url))")
        sendSocket(StashGraphQL.wsConnectionInit(), generation: generation)
        receiveSocket(generation)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            self?.timeoutAck(generation)
        }
    }

    func disconnectSocket() {
        disconnectSocket(accepting: false)
    }

    private func disconnectSocket(accepting: Bool) {
        reconnectItem?.cancel()
        reconnectItem = nil
        socketLock.lock()
        socketGeneration += 1
        socketStopped = true
        socketFailed = true
        socketAccepting = accepting
        let task = socketTask
        socketTask = nil
        socketLock.unlock()
        task?.cancel(with: .normalClosure, reason: nil)
    }

    func probeWebSocket() async -> (String, Bool) {
        guard let server = try? server() else {
            return ("FAIL websocket no server is saved", true)
        }
        let probe = SocketProbe(server: server, allowUntrusted: StashSettings.trustServerCertificate)
        let key = StashSettings.usesAPIKey ? StashSettings.apiKey : nil
        return await probe.run(url: websocketURL(server), apiKey: key)
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let server = try? self.server()
        StashTrust.decide(
            challenge: challenge,
            server: server,
            allowUntrusted: StashSettings.trustServerCertificate,
            completion: completionHandler
        )
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        socketLock.lock()
        let current = socketTask
        let generation = socketGeneration
        socketLock.unlock()
        guard current === webSocketTask else { return }
        let text = reason.flatMap { String(data: $0, encoding: .utf8) } ?? "closed \(closeCode.rawValue)"
        failSocket(text, generation: generation)
    }

    private func graphql(query: String, variables: [String: Any]?) async throws -> [String: Any] {
        try await graphqlTracking(query: query, variables: variables).data
    }

    private func graphqlTracking(query: String, variables: [String: Any]?) async throws -> (data: [String: Any], usedAPIKey: Bool) {
        let (body, _, usedAPIKey) = try await raw(query: query, variables: variables, label: StashGraphQL.operationLabel(query))
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            throw StashAPIError.message("Stash didn't return JSON.")
        }
        let message = (json["errors"] as? [[String: Any]])?.compactMap { $0["message"] as? String }.first
        let data = json["data"] as? [String: Any]
        let useful = data?.contains { _, value in !(value is NSNull) } == true
        if let message, !useful {
            let clean = StashHTTPFraming.displayError(message)
            if message.localizedCaseInsensitiveContains("unauthorized") || clean.localizedCaseInsensitiveContains("unauthorized") {
                throw StashAPIError.unauthorized
            }
            throw StashAPIError.message(clean)
        }
        if let message {
            StashDebugLog.shared.log(.error, "graphql", "\(StashGraphQL.operationLabel(query)) \(StashHTTPFraming.displayError(message))")
        }
        return (data ?? [:], usedAPIKey)
    }

    private func raw(query: String, variables: [String: Any]?, label: String, includeKey: Bool = true, allowFallback: Bool = true) async throws -> (Data, HTTPURLResponse, Bool) {
        let server = try server()
        var request = URLRequest(url: StashGraphQL.endpoint(server, suffix: "graphql"))
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let sendKey = includeKey && StashSettings.usesAPIKey
        applyAuth(&request, includeKey: sendKey)
        var payload: [String: Any] = ["query": query]
        if let variables, !variables.isEmpty { payload["variables"] = variables }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let started = Date()
        do {
            let (body, http) = try await send(request)
            logHTTP(request, response: http, bytes: body.count, started: started, variables: variables, failed: !(200...299).contains(http.statusCode))
            if http.statusCode == 401, allowFallback, sendKey, StashSettings.hasSessionCookie {
                StashDebugLog.shared.log(.debug, "auth", "API key was rejected; retrying with the session cookie")
                return try await raw(query: query, variables: variables, label: label, includeKey: false, allowFallback: false)
            }
            if http.statusCode == 401 { throw StashAPIError.unauthorized }
            if !(200...299).contains(http.statusCode) {
                throw StashAPIError.message(plainText(body) ?? "The server returned HTTP \(http.statusCode).")
            }
            if body.isEmpty { throw StashAPIError.message("The server returned an empty response.") }
            lastGraphQLAuth.record(sendKey)
            return (body, http, sendKey)
        } catch let error as StashAPIError {
            throw error
        } catch {
            StashDebugLog.shared.add(.error, "POST /graphql \(label) \(error.localizedDescription)", isError: true)
            throw error
        }
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await withCheckedThrowingContinuation { continuation in
            session.dataTask(with: request) { data, response, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let http = response as? HTTPURLResponse else {
                    continuation.resume(throwing: StashAPIError.message("The server didn't answer."))
                    return
                }
                continuation.resume(returning: (data ?? Data(), http))
            }.resume()
        }
    }

    private func applyAuth(_ request: inout URLRequest, includeKey: Bool) {
        request.setValue("Stash4iOS/2.0.8", forHTTPHeaderField: "User-Agent")
        if includeKey, StashSettings.usesAPIKey, let key = StashSettings.apiKey, !key.isEmpty {
            request.setValue(key, forHTTPHeaderField: "ApiKey")
        }
    }

    private func fetchPage<T: Decodable>(
        _ type: T.Type,
        query: String,
        variables: [String: Any],
        root: String,
        list: String
    ) async throws -> (count: Int, items: [T]) {
        let data = try await graphql(query: query, variables: variables)
        guard let node = data[root] as? [String: Any] else {
            throw StashAPIError.message("Stash didn't return \(root).")
        }
        let count = node["count"] as? Int ?? (node["count"] as? NSNumber)?.intValue ?? 0
        let rows = node[list] as? [Any] ?? []
        let items = try rows.map { try decode(T.self, from: $0) }
        return (count, items)
    }

    private func object<T: Decodable>(_ type: T.Type, query: String, variables: [String: Any], root: String) async throws -> T {
        let data = try await graphql(query: query, variables: variables)
        guard let node = data[root], !(node is NSNull) else {
            throw StashAPIError.message("Stash didn't return \(root).")
        }
        return try decode(T.self, from: node)
    }

    private func historyCount(_ query: String, id: String, root: String) async throws -> Int {
        let data = try await graphql(query: query, variables: ["id": id])
        let node = data[root] as? [String: Any]
        if let count = node?["count"] as? Int { return count }
        if let count = node?["count"] as? NSNumber { return count.intValue }
        throw StashAPIError.message("Stash didn't return a count.")
    }

    private func decode<T: Decodable>(_ type: T.Type, from object: Any) throws -> T {
        let data = try JSONSerialization.data(withJSONObject: object)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            StashDebugLog.shared.log(.error, "decode", "\(T.self) \(StashHTTPFraming.decodingPath(error))")
            throw StashAPIError.message("The server reply could not be read.")
        }
    }

    private func plainText(_ data: Data) -> String? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.contains("<html") { return nil }
        return String(StashHTTPFraming.redact(trimmed).prefix(240))
    }

    private func milliseconds(since date: Date) -> Int {
        Int(Date().timeIntervalSince(date) * 1000)
    }

    private func logHTTP(
        _ request: URLRequest,
        response: HTTPURLResponse?,
        bytes: Int,
        started: Date,
        variables: [String: Any]?,
        failed: Bool
    ) {
        let url = request.url.map { StashHTTPFraming.sanitizedURLString($0) } ?? ""
        let encoding = response?.value(forHTTPHeaderField: "Content-Encoding") ?? "identity"
        var line = "\(request.httpMethod ?? "GET") \(url) status=\(response?.statusCode ?? 0) \(milliseconds(since: started))ms \(bytes) bytes encoding=\(encoding)"
        if let variables, !variables.isEmpty {
            line += " variables=\(StashHTTPFraming.redactJSON(variables))"
        }
        StashDebugLog.shared.log(failed ? .error : .debug, "network", line)
    }

    func systemStatusText() async throws -> String {
        let data = try await graphql(query: "{ systemStatus { status } }", variables: nil)
        return (data["systemStatus"] as? [String: Any])?["status"] as? String ?? "unknown"
    }

    private func jsonBool(_ value: Any?, fallback: Bool) -> Bool {
        if let flag = value as? Bool { return flag }
        if let number = value as? NSNumber { return number.boolValue }
        return fallback
    }

    func systemDetails() async throws -> [String: String] {
        let query = "{ systemStatus { status os appSchema databaseSchema databasePath configPath ffmpegPath ffprobePath } }"
        let data = try await graphql(query: query, variables: nil)
        let node = data["systemStatus"] as? [String: Any] ?? [:]
        func text(_ key: String) -> String {
            if let value = node[key] as? String, !value.isEmpty { return value }
            if let number = node[key] as? NSNumber { return number.stringValue }
            return "—"
        }
        return [
            "Status": text("status"),
            "OS": text("os"),
            "App schema": text("appSchema"),
            "Database schema": text("databaseSchema"),
            "Database": text("databasePath"),
            "Config": text("configPath"),
            "ffmpeg": text("ffmpegPath"),
            "ffprobe": text("ffprobePath")
        ]
    }

    func scrapingSettings() async throws -> (userAgent: String, certCheck: Bool, excludeTags: [String]) {
        let query = "{ configuration { scraping { scraperUserAgent scraperCertCheck excludeTagPatterns } } }"
        let data = try await graphql(query: query, variables: nil)
        let node = ((data["configuration"] as? [String: Any])?["scraping"] as? [String: Any]) ?? [:]
        let tags = node["excludeTagPatterns"] as? [String] ?? []
        return (node["scraperUserAgent"] as? String ?? "", jsonBool(node["scraperCertCheck"], fallback: true), tags)
    }

    func configureScraping(_ input: [String: Any]) async throws {
        let query = "mutation($input: ConfigScrapingInput!) { configureScraping(input: $input) { scraperCertCheck } }"
        _ = try await graphql(query: query, variables: ["input": input])
    }

    func dlnaSettings() async throws -> (name: String, enabled: Bool, port: Int, sort: String) {
        let query = "{ configuration { dlna { serverName enabled port videoSortOrder } } }"
        let data = try await graphql(query: query, variables: nil)
        let node = ((data["configuration"] as? [String: Any])?["dlna"] as? [String: Any]) ?? [:]
        let port = (node["port"] as? NSNumber)?.intValue ?? (node["port"] as? Int) ?? 0
        return (
            node["serverName"] as? String ?? "",
            jsonBool(node["enabled"], fallback: false),
            port,
            node["videoSortOrder"] as? String ?? ""
        )
    }

    func configureDLNA(_ input: [String: Any]) async throws {
        let query = "mutation($input: ConfigDLNAInput!) { configureDLNA(input: $input) { enabled } }"
        _ = try await graphql(query: query, variables: ["input": input])
    }

    func setPluginsEnabled(_ enabled: [String: Bool]) async throws {
        let query = "mutation($enabledMap: BoolMap!) { setPluginsEnabled(enabledMap: $enabledMap) }"
        _ = try await graphql(query: query, variables: ["enabledMap": enabled])
    }

    func pluginConfigMap() async throws -> [String: [String: Any]] {
        let data = try await graphql(query: "{ configuration { plugins } }", variables: nil)
        let plugins = (data["configuration"] as? [String: Any])?["plugins"] as? [String: Any] ?? [:]
        var maps: [String: [String: Any]] = [:]
        for (id, value) in plugins {
            maps[id] = value as? [String: Any] ?? [:]
        }
        return maps
    }

    func configurePlugin(id: String, input: [String: Any]) async throws {
        let query = "mutation($plugin_id: ID!, $input: Map!) { configurePlugin(plugin_id: $plugin_id, input: $input) }"
        _ = try await graphql(query: query, variables: ["plugin_id": id, "input": input])
    }

    func apiKeyIsSet() async throws -> Bool {
        let key = try await readAPIKey()
        return !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// `includeBlobs` is sent only when the server version is Stash 0.31 or newer.
    func backupDatabase(includeBlobs: Bool) async throws -> String {
        var input: [String: Any] = ["download": false]
        if includeBlobs {
            let info = try await version()
            guard StashHTTPFraming.stashAllowsBlobBackup(info.version) else {
                throw StashAPIError.message("This server is older than Stash 0.31, so a backup cannot include blob files.")
            }
            input["includeBlobs"] = true
        }
        let query = "mutation($input: BackupDatabaseInput!) { backupDatabase(input: $input) }"
        let data = try await graphql(query: query, variables: ["input": input])
        if let text = data["backupDatabase"] as? String, !text.isEmpty { return text }
        return "Backup finished."
    }

    func startBareJob(query: String, root: String) async throws -> String {
        let data = try await graphql(query: query, variables: nil)
        if let text = data[root] as? String, !text.isEmpty { return text }
        if let number = data[root] as? NSNumber { return number.stringValue }
        throw StashAPIError.message("Stash didn't start the task.")
    }

    func createTag(name: String) async throws -> String {
        let data = try await graphql(query: Self.createTagMutation, variables: ["input": ["name": name]])
        if let id = (data["tagCreate"] as? [String: Any])?["id"] as? String, !id.isEmpty { return id }
        throw StashAPIError.message("Stash didn't return the new tag.")
    }

    func deleteTag(id: String) async throws {
        _ = try await graphql(query: Self.deleteTagMutation, variables: ["id": id])
    }

    private func websocketURL(_ server: URL) -> URL {
        let http = StashGraphQL.endpoint(server, suffix: "graphql")
        guard var components = URLComponents(url: http, resolvingAgainstBaseURL: false) else { return http }
        components.scheme = server.scheme?.lowercased() == "https" ? "wss" : "ws"
        return components.url ?? http
    }

    private func sendSocket(_ text: String, generation: Int) {
        socketLock.lock()
        let task = socketTask
        let current = socketGeneration
        socketLock.unlock()
        guard current == generation else { return }
        task?.send(.string(text)) { [weak self] error in
            if let error {
                self?.failSocket(StashHTTPFraming.socketFailureReason(error), generation: generation)
            }
        }
    }

    private func receiveSocket(_ generation: Int) {
        socketLock.lock()
        let task = socketTask
        let current = socketGeneration
        socketLock.unlock()
        guard current == generation, let task else { return }
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                self.failSocket(StashHTTPFraming.socketFailureReason(error), generation: generation)
            case .success(let message):
                let text: String
                switch message {
                case .string(let value):
                    text = value
                case .data(let data):
                    text = String(decoding: data, as: UTF8.self)
                @unknown default:
                    text = ""
                }
                self.handleSocket(text, generation: generation)
                self.receiveSocket(generation)
            }
        }
    }

    private func handleSocket(_ text: String, generation: Int) {
        switch StashGraphQL.parseWS(text) {
        case .ack:
            socketLock.lock()
            socketAcked = true
            socketLock.unlock()
            StashDebugLog.shared.log(.info, "websocket", "connection_ack")
            sendSocket(StashGraphQL.wsSubscribe(id: "jobs", query: StashGraphQL.jobsSubscription), generation: generation)
            sendSocket(StashGraphQL.wsSubscribe(id: "logs", query: StashGraphQL.logsSubscription), generation: generation)
            scheduleLiveConfirmation(generation)
        case .ping:
            sendSocket(StashGraphQL.wsPong(), generation: generation)
        case .next(let id, let payload):
            noteStreamEvent(id)
            deliver(payload)
        case .error(let message), .connectionError(let message):
            failSocket(message, generation: generation)
        case .complete, .ignored:
            break
        }
    }

    private func deliver(_ payload: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let data = json["data"] as? [String: Any] else { return }
        if let update = data["jobsSubscribe"] as? [String: Any],
           let type = update["type"] as? String,
           let jobObject = update["job"],
           let job = try? decode(StashJob.self, from: jobObject) {
            DispatchQueue.main.async { [weak self] in self?.onJob?(type, job) }
        }
        if let rows = data["loggingSubscribe"] as? [Any] {
            let lines = logLines(from: rows, resetCounter: false)
            guard !lines.isEmpty else { return }
            DispatchQueue.main.async { [weak self] in self?.onLogs?(lines) }
        }
    }

    private func logLines(from rows: [Any], resetCounter: Bool) -> [StashLogLine] {
        if resetCounter { logCounter = 0 }
        return rows.compactMap { row in
            guard let object = row as? [String: Any] else { return nil }
            logCounter += 1
            let time = Self.text(object["time"])
            let level = Self.text(object["level"])
            let message = Self.text(object["message"])
            return StashLogLine(id: "\(logCounter)|\(time)|\(level)|\(UUID().uuidString)", time: time, level: level, message: message)
        }
    }

    private func scheduleLiveConfirmation(_ generation: Int) {
        liveConfirmItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.socketLock.lock()
            let current = self.socketGeneration
            let acked = self.socketAcked
            let failed = self.socketFailed
            let stopped = self.socketStopped
            self.socketLock.unlock()
            guard current == generation, acked, !failed, !stopped else { return }
            self.socketLock.lock()
            self.tooLongStreak = 0
            self.socketLock.unlock()
            StashDebugLog.shared.log(.info, "websocket", "socket stayed up after connection_ack")
            self.onSocket?("live")
        }
        liveConfirmItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + StashHTTPFraming.socketStableSeconds, execute: item)
    }

    private func timeoutAck(_ generation: Int) {
        socketLock.lock()
        let acked = socketAcked
        let current = socketGeneration
        let stopped = socketStopped
        socketLock.unlock()
        guard current == generation, !acked, !stopped else { return }
        failSocket("timed out waiting for connection_ack", generation: generation)
    }

    private func failSocket(_ reason: String, generation: Int) {
        let clean = StashHTTPFraming.redact(reason)
        liveConfirmItem?.cancel()
        socketLock.lock()
        let current = socketGeneration
        let stopped = socketStopped
        let already = socketFailed
        if generation == current { socketFailed = true }
        let task = socketTask
        socketLock.unlock()
        guard generation == current, !stopped, !already else { return }
        socketLock.lock()
        let accepting = socketAccepting
        socketLock.unlock()
        guard accepting else {
            StashDebugLog.shared.log(.debug, "websocket", "ignored close while in background")
            task?.cancel(with: .goingAway, reason: nil)
            return
        }
        if isNetworkOffline() {
            networkLock.lock()
            let noted = offlineNoted
            if !noted { offlineNoted = true }
            networkLock.unlock()
            if !noted {
                StashDebugLog.shared.log(.info, "network", "offline; websocket error ignored")
            }
            task?.cancel(with: .goingAway, reason: nil)
            return
        }
        if StashHTTPFraming.messageTooLong(clean) {
            socketLock.lock()
            tooLongStreak += 1
            socketLock.unlock()
        } else if StashSettings.usesAPIKey, StashSettings.hasSessionCookie, !socketSessionFallback {
            task?.cancel(with: .goingAway, reason: nil)
            Task { [weak self] in
                await self?.fallbackSocketIfKeyRejected(reason: clean, generation: generation)
            }
            return
        } else {
            socketLock.lock()
            tooLongStreak = 0
            socketLock.unlock()
        }
        StashDebugLog.shared.add(.error, "websocket \(clean)", isError: true)
        DispatchQueue.main.async { [weak self] in self?.onSocket?("polling: \(clean)") }
        task?.cancel(with: .goingAway, reason: nil)
        scheduleReconnect(reason: clean)
    }

    /// Cookie fallback is only for a rejected API key. Timeouts and drops reconnect with the same key.
    private func fallbackSocketIfKeyRejected(reason: String, generation: Int) async {
        socketLock.lock()
        let current = socketGeneration
        let stopped = socketStopped
        let accepting = socketAccepting
        socketLock.unlock()
        guard current == generation, !stopped, accepting else { return }

        var rejected = StashHTTPFraming.failureLooksUnauthorized(reason)
        if !rejected {
            do {
                let info = try await version()
                rejected = StashSettings.usesAPIKey && !info.usedAPIKey
            } catch StashAPIError.unauthorized {
                rejected = true
            } catch {
                rejected = false
            }
        }

        socketLock.lock()
        let stillCurrent = socketGeneration == generation && !socketStopped && socketAccepting
        socketLock.unlock()
        guard stillCurrent else { return }

        if rejected {
            socketSessionFallback = true
            StashDebugLog.shared.log(.debug, "auth", "websocket API key was rejected; retrying with the session cookie")
            reconnectSocketWithoutKey(generation: generation)
            return
        }

        StashDebugLog.shared.add(.error, "websocket \(reason)", isError: true)
        DispatchQueue.main.async { [weak self] in self?.onSocket?("polling: \(reason)") }
        scheduleReconnect(reason: reason)
    }

    private func scheduleReconnect(reason: String) {
        socketLock.lock()
        let accepting = socketAccepting
        let stopped = socketStopped
        if accepting && !stopped {
            reconnectAttempt += 1
        }
        let attempt = reconnectAttempt
        let streak = tooLongStreak
        socketLock.unlock()
        guard accepting, !stopped else { return }
        if isNetworkOffline() { return }
        let delay = StashHTTPFraming.socketRetryDelay(attempt: attempt, tooLongStreak: streak, reason: reason)
        if StashHTTPFraming.messageTooLong(reason), streak >= 3 {
            StashDebugLog.shared.log(.info, "websocket", "staying on polling; retrying the socket in \(Int(delay))s after \(streak) oversized messages")
        }
        StashDebugLog.shared.log(.info, "websocket", "reconnect in \(Int(delay))s attempt \(attempt) after \(reason)")
        reconnectItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.socketLock.lock()
            let ok = self.socketAccepting && !self.socketStopped
            let includeKey = !self.socketSessionFallback
            self.socketLock.unlock()
            guard ok, !self.isNetworkOffline() else { return }
            StashDebugLog.shared.log(.info, "websocket", "reconnecting attempt \(attempt)")
            self.openSocket(includeKey: includeKey)
        }
        reconnectItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func noteStreamEvent(_ id: String) {
        socketLock.lock()
        streamCounts[id, default: 0] += 1
        let elapsed = Date().timeIntervalSince(streamWindow)
        var summary: [String: Int]?
        if elapsed >= 60 {
            summary = streamCounts
            streamCounts = [:]
            streamWindow = Date()
        }
        socketLock.unlock()
        if let summary {
            logStreamSummary(summary, reason: "in the last minute")
        }
    }

    private func flushStreamSummary(reason: String) {
        socketLock.lock()
        let summary = streamCounts
        streamCounts = [:]
        streamWindow = Date()
        socketLock.unlock()
        guard !summary.isEmpty else { return }
        logStreamSummary(summary, reason: reason)
    }

    private func logStreamSummary(_ summary: [String: Int], reason: String) {
        let jobs = summary["jobs"] ?? 0
        let logs = summary["logs"] ?? 0
        StashDebugLog.shared.log(.debug, "websocket", "events \(reason) jobs=\(jobs) logs=\(logs)")
    }

    private static func text(_ value: Any?) -> String {
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        return ""
    }
}

private final class RedirectProbe: NSObject, URLSessionTaskDelegate, URLSessionDelegate {
    var redirected = false
    let server: URL
    let allowUntrusted: Bool

    init(server: URL, allowUntrusted: Bool) {
        self.server = server
        self.allowUntrusted = allowUntrusted
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        redirected = true
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        StashTrust.decide(challenge: challenge, server: server, allowUntrusted: allowUntrusted, completion: completionHandler)
    }
}

private final class SocketProbe: NSObject, URLSessionDelegate, URLSessionWebSocketDelegate {
    let server: URL
    let allowUntrusted: Bool
    private var continuation: CheckedContinuation<(String, Bool), Never>?
    private var finished = false

    init(server: URL, allowUntrusted: Bool) {
        self.server = server
        self.allowUntrusted = allowUntrusted
    }

    func run(url: URL, apiKey: String?) async -> (String, Bool) {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 15
        configuration.httpCookieStorage = HTTPCookieStorage.shared
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        var request = URLRequest(url: url)
        request.setValue("graphql-transport-ws", forHTTPHeaderField: "Sec-WebSocket-Protocol")
        if let apiKey, !apiKey.isEmpty {
            request.setValue(apiKey, forHTTPHeaderField: "ApiKey")
        }
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = StashHTTPFraming.socketMessageBytes
        task.resume()
        let result: (String, Bool) = await withCheckedContinuation { continuation in
            self.continuation = continuation
            task.send(.string(StashGraphQL.wsConnectionInit())) { [weak self] error in
                if let error { self?.finish(task, session, "FAIL websocket \(error.localizedDescription)", true) }
            }
            self.receive(task, session)
            DispatchQueue.global().asyncAfter(deadline: .now() + 8) { [weak self] in
                self?.finish(task, session, "FAIL websocket timed out waiting for connection_ack", true)
            }
        }
        return result
    }

    private func receive(_ task: URLSessionWebSocketTask, _ session: URLSession) {
        task.receive { [weak self] result in
            switch result {
            case .failure(let error):
                self?.finish(task, session, "FAIL websocket \(error.localizedDescription)", true)
            case .success(let message):
                let text: String
                switch message {
                case .string(let value): text = value
                case .data(let data): text = String(decoding: data, as: UTF8.self)
                @unknown default: text = ""
                }
                switch StashGraphQL.parseWS(text) {
                case .ack:
                    self?.finish(task, session, "PASS websocket graphql-transport-ws connection_ack", false)
                case .ping:
                    task.send(.string(StashGraphQL.wsPong())) { _ in }
                    self?.receive(task, session)
                case .error(let message), .connectionError(let message):
                    self?.finish(task, session, "FAIL websocket \(message)", true)
                default:
                    self?.receive(task, session)
                }
            }
        }
    }

    private func finish(_ task: URLSessionWebSocketTask, _ session: URLSession, _ line: String, _ failed: Bool) {
        objc_sync_enter(self)
        let already = finished
        finished = true
        objc_sync_exit(self)
        guard !already else { return }
        task.cancel(with: .normalClosure, reason: nil)
        session.finishTasksAndInvalidate()
        continuation?.resume(returning: (StashHTTPFraming.redact(line), failed))
        continuation = nil
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        StashTrust.decide(challenge: challenge, server: server, allowUntrusted: allowUntrusted, completion: completionHandler)
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        let text = reason.flatMap { String(data: $0, encoding: .utf8) } ?? "closed \(closeCode.rawValue)"
        finish(webSocketTask, session, "FAIL websocket \(text)", true)
    }
}

extension StashClient {
    static let scanMutation = "mutation Scan($input: ScanMetadataInput!) { metadataScan(input: $input) }"
    static let generateMutation = "mutation Generate($input: GenerateMetadataInput!) { metadataGenerate(input: $input) }"
    static let autoTagMutation = "mutation AutoTag($input: AutoTagMetadataInput!) { metadataAutoTag(input: $input) }"
    static let cleanMutation = "mutation Clean($input: CleanMetadataInput!) { metadataClean(input: $input) }"
    static let cleanGeneratedMutation = "mutation CleanGenerated($input: CleanGeneratedInput!) { metadataCleanGenerated(input: $input) }"
    static let identifyMutation = "mutation Identify($input: IdentifyMetadataInput!) { metadataIdentify(input: $input) }"

    fileprivate static let findScenes = """
    query FindScenes($filter: FindFilterType, $scene_filter: SceneFilterType) {
      findScenes(filter: $filter, scene_filter: $scene_filter) {
        count
        scenes {
          id title date rating100 organized o_counter resume_time
          studio { id name }
          performers { id name }
          tags { id name }
          files { id duration width height }
          paths { screenshot preview stream }
        }
      }
    }
    """

    fileprivate static let findScene = """
    query Scene($id: ID!) {
      findScene(id: $id) {
        id title code details date rating100 organized o_counter
        resume_time play_count play_duration
        studio { id name }
        performers { id name }
        tags { id name }
        groups { scene_index group { id name } }
        files { id path basename duration width height format video_codec audio_codec }
        paths { screenshot preview stream sprite vtt }
        scene_markers { id title seconds end_seconds primary_tag { id name } tags { id name } screenshot preview stream }
      }
      sceneStreams(id: $id) { url mime_type label }
    }
    """

    fileprivate static let updateScene = "mutation UpdateScene($input: SceneUpdateInput!) { sceneUpdate(input: $input) { id } }"
    fileprivate static let destroyScene = "mutation DestroyScene($input: SceneDestroyInput!) { sceneDestroy(input: $input) }"
    fileprivate static let addO = "mutation AddO($id: ID!) { sceneAddO(id: $id) { count } }"
    fileprivate static let deleteO = "mutation DeleteO($id: ID!) { sceneDeleteO(id: $id) { count } }"
    fileprivate static let addPlay = "mutation AddPlay($id: ID!) { sceneAddPlay(id: $id) { count } }"
    fileprivate static let deletePlay = "mutation DeletePlay($id: ID!) { sceneDeletePlay(id: $id) { count } }"
    fileprivate static let saveActivity = "mutation SaveActivity($id: ID!, $resume: Float, $playDuration: Float) { sceneSaveActivity(id: $id, resume_time: $resume, playDuration: $playDuration) }"
    fileprivate static let createMarker = "mutation CreateMarker($input: SceneMarkerCreateInput!) { sceneMarkerCreate(input: $input) { id } }"
    fileprivate static let deleteMarker = "mutation DeleteMarker($id: ID!) { sceneMarkerDestroy(id: $id) }"

    fileprivate static let findPerformers = """
    query FindPerformers($filter: FindFilterType, $performer_filter: PerformerFilterType) {
      findPerformers(filter: $filter, performer_filter: $performer_filter) {
        count
        performers { id name disambiguation gender country favorite rating100 image_path scene_count }
      }
    }
    """
    fileprivate static let findPerformer = """
    query Performer($id: ID!) {
      findPerformer(id: $id) {
        id name disambiguation gender birthdate ethnicity country eye_color hair_color height_cm
        details favorite rating100 image_path scene_count alias_list urls tags { id name }
      }
    }
    """
    fileprivate static let updatePerformer = "mutation UpdatePerformer($input: PerformerUpdateInput!) { performerUpdate(input: $input) { id } }"

    fileprivate static let findStudios = """
    query FindStudios($filter: FindFilterType) {
      findStudios(filter: $filter) {
        count
        studios { id name favorite rating100 image_path scene_count }
      }
    }
    """
    fileprivate static let findStudio = """
    query Studio($id: ID!) {
      findStudio(id: $id) {
        id name details rating100 favorite organized image_path scene_count aliases urls parent_studio { id name }
      }
    }
    """
    fileprivate static let updateStudio = "mutation UpdateStudio($input: StudioUpdateInput!) { studioUpdate(input: $input) { id } }"

    fileprivate static let findTags = """
    query FindTags($filter: FindFilterType) {
      findTags(filter: $filter) {
        count
        tags { id name favorite image_path scene_count }
      }
    }
    """
    fileprivate static let findTag = """
    query Tag($id: ID!) {
      findTag(id: $id) { id name sort_name description favorite image_path scene_count aliases parents { id name } }
    }
    """
    fileprivate static let updateTag = "mutation UpdateTag($input: TagUpdateInput!) { tagUpdate(input: $input) { id } }"

    fileprivate static let findGroups = """
    query FindGroups($filter: FindFilterType) {
      findGroups(filter: $filter) {
        count
        groups { id name date rating100 front_image_path scene_count studio { id name } }
      }
    }
    """
    fileprivate static let findGroup = """
    query Group($id: ID!) {
      findGroup(id: $id) {
        id name synopsis date director duration rating100 front_image_path scene_count aliases studio { id name }
      }
    }
    """
    fileprivate static let updateGroup = "mutation UpdateGroup($input: GroupUpdateInput!) { groupUpdate(input: $input) { id } }"

    fileprivate static let findGalleries = """
    query FindGalleries($filter: FindFilterType) {
      findGalleries(filter: $filter) {
        count
        galleries { id title date rating100 organized image_count paths { cover } studio { id name } }
      }
    }
    """
    fileprivate static let findGallery = """
    query Gallery($id: ID!) {
      findGallery(id: $id) {
        id title code details date photographer rating100 organized image_count
        paths { cover preview }
        studio { id name }
        tags { id name }
        performers { id name }
      }
    }
    """
    fileprivate static let updateGallery = "mutation UpdateGallery($input: GalleryUpdateInput!) { galleryUpdate(input: $input) { id } }"

    fileprivate static let findImages = """
    query FindImages($filter: FindFilterType, $image_filter: ImageFilterType) {
      findImages(filter: $filter, image_filter: $image_filter) {
        count
        images { id title date rating100 organized paths { thumbnail preview image } }
      }
    }
    """
    fileprivate static let findImage = """
    query Image($id: ID!) {
      findImage(id: $id) {
        id title code details date photographer rating100 organized o_counter
        paths { thumbnail preview image }
        studio { id name }
        tags { id name }
        performers { id name }
      }
    }
    """
    fileprivate static let updateImage = "mutation UpdateImage($input: ImageUpdateInput!) { imageUpdate(input: $input) { id } }"

    fileprivate static let findMarkers = """
    query FindMarkers($filter: FindFilterType) {
      findSceneMarkers(filter: $filter) {
        count
        scene_markers { id title seconds primary_tag { id name } scene { id title } screenshot }
      }
    }
    """

    fileprivate static let findSavedFilters = """
    query Saved($mode: FilterMode!) {
      findSavedFilters(mode: $mode) { id name find_filter { q sort direction } object_filter }
    }
    """

    fileprivate static let configuration = """
    query Config {
      configuration {
        general {
          stashes { path excludeVideo excludeImage }
          excludes imageExcludes
          databasePath generatedPath cachePath blobsPath metadataPath scrapersPath pluginsPath
          parallelTasks calculateMD5 videoFileNamingAlgorithm
          previewAudio previewSegments previewSegmentDuration previewExcludeStart previewExcludeEnd
          writeImageThumbnails createGalleriesFromFolders
          username maxSessionAge logLevel logAccess logOut
          stashBoxes { name endpoint }
        }
        interface {
          language wallShowTitle soundOnPreview showScrubber maximumLoopDuration autostartVideo
          showStudioAsText disableCustomizations noBrowser notificationsEnabled cssEnabled javascriptEnabled
        }
      }
    }
    """

    fileprivate static let configureGeneral = "mutation ConfigureGeneral($input: ConfigGeneralInput!) { configureGeneral(input: $input) { parallelTasks } }"
    fileprivate static let configureInterface = "mutation ConfigureInterface($input: ConfigInterfaceInput!) { configureInterface(input: $input) { language } }"
    fileprivate static let plugins = "{ plugins { id name description version enabled tasks { name description } settings { name display_name description type } } }"
    fileprivate static let scrapers = "{ listScrapers(types: [SCENE, GALLERY, IMAGE, GROUP, PERFORMER]) { id name } }"
    fileprivate static let pluginTasks = "{ pluginTasks { name description plugin { id name } } }"
    fileprivate static let jobQueue = "{ jobQueue { id status description progress error subTasks } }"
    fileprivate static let logs = "{ logs { time level message } }"
    fileprivate static let runPlugin = "mutation RunPlugin($plugin: ID!, $task: String) { runPluginTask(plugin_id: $plugin, task_name: $task) }"
    fileprivate static let stopJob = "mutation Stop($id: ID!) { stopJob(job_id: $id) }"
    fileprivate static let stopAll = "mutation { stopAllJobs }"
    fileprivate static let createTagMutation = "mutation CreateTag($input: TagCreateInput!) { tagCreate(input: $input) { id } }"
    fileprivate static let deleteTagMutation = "mutation DeleteTag($id: ID!) { tagDestroy(input: { id: $id }) }"
}

private final class HeaderProbe: NSObject, URLSessionDataDelegate, URLSessionTaskDelegate {
    let server: URL
    let allowUntrusted: Bool
    private var continuation: CheckedContinuation<Int, Error>?
    private(set) var response: HTTPURLResponse?
    private var finished = false

    init(server: URL, allowUntrusted: Bool) {
        self.server = server
        self.allowUntrusted = allowUntrusted
    }

    func run(session: URLSession, request: URLRequest) async throws -> Int {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            session.dataTask(with: request).resume()
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        self.response = response as? HTTPURLResponse
        completionHandler(.cancel)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let status = response?.statusCode ?? 0
        finish(status: status, error: status == 0 ? error : nil)
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        StashTrust.decide(challenge: challenge, server: server, allowUntrusted: allowUntrusted, completion: completionHandler)
    }

    private func finish(status: Int, error: Error?) {
        objc_sync_enter(self)
        let already = finished
        finished = true
        let continuation = self.continuation
        self.continuation = nil
        objc_sync_exit(self)
        guard !already else { return }
        if let error, status == 0 {
            continuation?.resume(throwing: error)
        } else {
            continuation?.resume(returning: status)
        }
    }
}
