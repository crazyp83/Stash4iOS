import AVFoundation
import Foundation

struct SelfTestResult: Identifiable {
    enum Status: String {
        case pass, fail, skip
    }

    let id = UUID()
    let name: String
    let area: String
    var status: Status
    var milliseconds: Int
    var detail: String
}

@MainActor
final class StashSelfTest: ObservableObject {
    static let shared = StashSelfTest()

    @Published private(set) var results: [SelfTestResult] = []
    @Published private(set) var running = false
    @Published var includeWrites = false

    private let client = StashClient.shared

    func runAll() async {
        await run(areas: ["Auth", "Scenes", "Playback", "Library", "Tasks", "Search"])
    }

    func run(area: String) async {
        await run(areas: [area])
    }

    func reportText() -> String {
        let lines = results.map { result in
            "\(result.status.rawValue.uppercased()) \(result.area) \(result.name) \(result.milliseconds)ms \(result.detail)"
        }
        let passed = results.filter { $0.status == .pass }.count
        let failed = results.filter { $0.status == .fail }.count
        let skipped = results.filter { $0.status == .skip }.count
        let header = "Self-test write tests: \(includeWrites ? "on" : "off")\n\(passed) passed, \(failed) failed, \(skipped) skipped"
        return ([header] + lines).joined(separator: "\n")
    }

    private func run(areas: Set<String>) async {
        guard !running else { return }
        running = true
        results = []
        defer {
            running = false
            let text = reportText()
            StashDebugLog.shared.setSelfTestReport(text)
            StashDebugLog.shared.log(.info, "self-test", text, force: true)
        }
        guard (try? client.server()) != nil else {
            record("Server", "Auth", .skip, 0, "No server address is saved.")
            return
        }
        if areas.contains("Auth") { await authTests() }
        var sceneID: String?
        if areas.contains("Scenes") || areas.contains("Playback") || areas.contains("Search") {
            sceneID = await sceneTests(includePlayback: areas.contains("Playback"), includeSearch: areas.contains("Search"), includeList: areas.contains("Scenes"))
        }
        if areas.contains("Library") { await libraryTests() }
        if areas.contains("Tasks") { await taskTests() }
        if areas.contains("Scenes") {
            if includeWrites, let sceneID {
                await writeTests(sceneID: sceneID)
            } else {
                record("Write tests", "Scenes", .skip, 0, includeWrites ? "No scene was available." : "Include write tests is off.")
            }
        }
    }

    private func run(areas: [String]) async {
        await run(areas: Set(areas))
    }

    private func authTests() async {
        await measure("Version", "Auth") {
            let info = try await client.version()
            return "version \(info.version)"
        }
        await measure("System status", "Auth") {
            try await client.systemStatusText()
        }
        await measure("Configuration", "Auth") {
            _ = try await client.configuration()
            return "configuration read"
        }
        if StashSettings.hasSessionCookie {
            await measure("Session cookie", "Auth") {
                _ = try await client.version()
                return "session cookie present and version query succeeded"
            }
        } else {
            record("Session cookie", "Auth", .skip, 0, "No session cookie. Sign in with a password to set one.")
        }
        if StashSettings.apiKey != nil {
            record("API key", "Auth", .pass, 0, "A key is saved and sent as the ApiKey header. The value is not shown.")
        } else {
            record("API key", "Auth", .skip, 0, "No API key is saved.")
        }
    }

    private func sceneTests(includePlayback: Bool, includeSearch: Bool, includeList: Bool) async -> String? {
        var firstID: String?
        if includeList || includeSearch || includePlayback {
            let list: (count: Int, items: [StashScene])? = await measureValue("Scene list", "Scenes") {
                let page = try await client.scenes(StashGraphQL.SceneQuery())
                return "\(page.count) scenes"
            } value: {
                try await client.scenes(StashGraphQL.SceneQuery())
            }
            firstID = list?.items.first?.id
            await measure("Scene sort", "Scenes") {
                var query = StashGraphQL.SceneQuery()
                query.sort = "title"
                query.direction = "ASC"
                let page = try await client.scenes(query)
                return "sorted \(page.items.count)"
            }
        }
        if includeSearch {
            await measure("Scene search", "Search") {
                var query = StashGraphQL.SceneQuery()
                query.text = "a"
                let page = try await client.scenes(query)
                return "search returned \(page.count)"
            }
            await measure("Scene filter", "Search") {
                var query = StashGraphQL.SceneQuery()
                query.ratingAtLeast = 1
                query.sort = "rating"
                let page = try await client.scenes(query)
                return "rating filter returned \(page.count)"
            }
        }
        guard let id = firstID else {
            if includeList { record("Scene detail", "Scenes", .skip, 0, "The server has no scenes.") }
            if includePlayback { record("Playback", "Playback", .skip, 0, "The server has no scenes.") }
            return nil
        }
        if includeList || includePlayback {
            let detail: (StashScene, [StreamEndpoint])? = await measureValue("Scene detail", "Scenes") {
                _ = try await client.scene(id: id)
                return "loaded \(id)"
            } value: {
                try await client.scene(id: id)
            }
            if let scene = detail?.0 {
                if includeList {
                    if let shot = client.mediaURL(scene.paths?.screenshot) {
                        await measure("Screenshot", "Scenes") {
                            guard await client.image(shot) != nil else { throw StashAPIError.message("The screenshot did not load.") }
                            return "image loaded"
                        }
                    } else {
                        record("Screenshot", "Scenes", .skip, 0, "This scene has no screenshot path.")
                    }
                }
                if includePlayback {
                    let fromStreams = detail?.1.compactMap { client.mediaURL($0.url) }.first
                    let stream = client.mediaURL(scene.paths?.stream) ?? fromStreams
                    if let stream {
                        await measure("Stream headers", "Playback") {
                            let status = try await client.responseStatus(stream)
                            guard (200...299).contains(status) || status == 206 else {
                                throw StashAPIError.message("HTTP \(status)")
                            }
                            return "HTTP \(status)"
                        }
                        await measure("AVPlayer", "Playback") {
                            try await confirmPlaying(stream)
                            return "played"
                        }
                    } else {
                        record("Stream headers", "Playback", .skip, 0, "This scene has no stream URL.")
                        record("AVPlayer", "Playback", .skip, 0, "This scene has no stream URL.")
                    }
                }
            }
        }
        return id
    }

    private func libraryTests() async {
        await checkPerformers()
        await checkStudios()
        await checkTags()
        await checkGroups()
        await checkGalleries()
        await checkImages()
        await checkMarkers()
    }

    private func checkPerformers() async {
        await measure("Performers", "Library") {
            let page = try await client.performers(text: "", page: 1, sort: "name", direction: "ASC")
            guard let first = page.items.first else { return "0 performers" }
            _ = try await client.performer(id: first.id)
            try await loadImage(first.imagePath)
            return "\(page.count) performers, detail loaded"
        }
    }

    private func checkStudios() async {
        await measure("Studios", "Library") {
            let page = try await client.studios(text: "", page: 1, sort: "name", direction: "ASC")
            guard let first = page.items.first else { return "0 studios" }
            _ = try await client.studio(id: first.id)
            try await loadImage(first.imagePath)
            return "\(page.count) studios, detail loaded"
        }
    }

    private func checkTags() async {
        await measure("Tags", "Library") {
            let page = try await client.tags(text: "", page: 1, sort: "name", direction: "ASC")
            guard let first = page.items.first else { return "0 tags" }
            _ = try await client.tag(id: first.id)
            try await loadImage(first.imagePath)
            return "\(page.count) tags, detail loaded"
        }
    }

    private func checkGroups() async {
        await measure("Groups", "Library") {
            let page = try await client.groups(text: "", page: 1, sort: "name", direction: "ASC")
            guard let first = page.items.first else { return "0 groups" }
            _ = try await client.group(id: first.id)
            try await loadImage(first.frontImagePath)
            return "\(page.count) groups, detail loaded"
        }
    }

    private func checkGalleries() async {
        await measure("Galleries", "Library") {
            let page = try await client.galleries(text: "", page: 1, sort: "date", direction: "DESC")
            guard let first = page.items.first else { return "0 galleries" }
            _ = try await client.gallery(id: first.id)
            try await loadImage(first.paths?.cover)
            return "\(page.count) galleries, detail loaded"
        }
    }

    private func checkImages() async {
        await measure("Images", "Library") {
            let page = try await client.images(text: "", page: 1, sort: "date", direction: "DESC", galleryID: nil)
            guard let first = page.items.first else { return "0 images" }
            _ = try await client.image(id: first.id)
            try await loadImage(first.paths?.thumbnail ?? first.paths?.image)
            return "\(page.count) images, detail loaded"
        }
    }

    private func checkMarkers() async {
        await measure("Markers", "Library") {
            let page = try await client.markers(text: "", page: 1)
            return "\(page.count) markers"
        }
    }

    private func loadImage(_ path: String?) async throws {
        guard let path, let url = client.mediaURL(path) else { return }
        guard await client.image(url) != nil else {
            throw StashAPIError.message("The image did not load.")
        }
    }

    private func taskTests() async {
        await measure("Saved filters", "Tasks") {
            let filters = try await client.savedFilters(mode: "SCENES")
            return "\(filters.count) saved scene filters"
        }
        await measure("Plugins", "Tasks") {
            let plugins = try await client.plugins()
            return "\(plugins.count) plugins"
        }
        await measure("Scrapers", "Tasks") {
            let scrapers = try await client.scrapers()
            return "\(scrapers.count) scrapers"
        }
        await measure("Job queue", "Tasks") {
            let jobs = try await client.jobs()
            return "\(jobs.count) jobs"
        }
        await measure("Logs", "Tasks") {
            let logs = try await client.logs()
            return "\(logs.count) log lines"
        }
        await measure("Websocket", "Tasks") {
            let (line, failed) = await client.probeWebSocket()
            if failed {
                let jobs = try await client.jobs()
                return "socket failed (\(line)); jobQueue polling returned \(jobs.count) jobs"
            }
            return line
        }
    }

    private func writeTests(sceneID: String) async {
        let original: (StashScene, [StreamEndpoint])
        do {
            original = try await client.scene(id: sceneID)
        } catch {
            record("Write setup", "Scenes", .fail, 0, error.localizedDescription)
            return
        }
        let scene = original.0
        let organized = scene.organized ?? false
        let rating = scene.rating100
        let tags = scene.tags?.map(\.id) ?? []
        await measure("Toggle organized", "Scenes") {
            try await client.updateScene(id: sceneID, fields: ["organized": !organized])
            let updated = try await client.scene(id: sceneID).0
            guard updated.organized == !organized else { throw StashAPIError.message("Organized did not change.") }
            try await client.updateScene(id: sceneID, fields: ["organized": organized])
            let restored = try await client.scene(id: sceneID).0
            guard restored.organized == organized else { throw StashAPIError.message("Organized was not restored.") }
            return "restored"
        }
        await measure("Rating", "Scenes") {
            let temporary = rating == 40 ? 60 : 40
            try await client.updateScene(id: sceneID, fields: ["rating100": temporary])
            let updated = try await client.scene(id: sceneID).0
            guard updated.rating100 == temporary else { throw StashAPIError.message("Rating did not change.") }
            var restore: [String: Any] = [:]
            if let rating {
                restore["rating100"] = rating
            } else {
                restore["rating100"] = NSNull()
            }
            try await client.updateScene(id: sceneID, fields: restore)
            let restored = try await client.scene(id: sceneID).0
            guard restored.rating100 == rating else { throw StashAPIError.message("Rating was not restored.") }
            return "restored"
        }
        await measure("Temporary tag", "Scenes") {
            let created = try await client.createTag(name: "stash4ios-selftest")
            do {
                try await client.updateScene(id: sceneID, fields: ["tag_ids": tags + [created]])
                try await client.updateScene(id: sceneID, fields: ["tag_ids": tags])
            } catch {
                try? await client.deleteTag(id: created)
                try? await client.updateScene(id: sceneID, fields: ["tag_ids": tags])
                throw error
            }
            try await client.deleteTag(id: created)
            return "added and removed"
        }
        await measure("Temporary marker", "Scenes") {
            let tagsPage = try await client.tags(text: "", page: 1, sort: "name", direction: "ASC")
            guard let tag = tagsPage.items.first else { throw StashAPIError.message("No tag is available for a marker.") }
            try await client.createMarker(sceneID: sceneID, title: "stash4ios-selftest", seconds: 1, tagID: tag.id)
            let detail = try await client.scene(id: sceneID).0
            guard let marker = detail.sceneMarkers?.first(where: { $0.title == "stash4ios-selftest" }) else {
                throw StashAPIError.message("The new marker was not found.")
            }
            try await client.deleteMarker(id: marker.id)
            return "created and deleted"
        }
    }

    private func confirmPlaying(_ url: URL) async throws {
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let player = AVPlayer(playerItem: client.playerItem(for: url))
        StashDebugLog.shared.log(.info, "player", "self-test starting")
        player.play()
        let started = Date()
        while Date().timeIntervalSince(started) < 8 {
            if player.timeControlStatus == .playing {
                logPlayer(player, "playing")
                player.pause()
                StashDebugLog.shared.log(.info, "player", "self-test paused")
                return
            }
            if let error = player.currentItem?.error {
                logPlayer(player, "error")
                throw error
            }
            try await Task.sleep(nanoseconds: 300_000_000)
        }
        logPlayer(player, "timed out")
        player.pause()
        throw StashAPIError.message("The player did not reach playing within 8 seconds.")
    }

    private func logPlayer(_ player: AVPlayer, _ state: String) {
        var line = "state=\(state) timeControl=\(player.timeControlStatus.rawValue)"
        if let event = player.currentItem?.accessLog()?.events.last {
            line += " stalls=\(event.numberOfStalls)"
        }
        if let event = player.currentItem?.errorLog()?.events.last {
            line += " error=\(event.errorStatusCode) \(event.errorComment ?? "")"
        }
        StashDebugLog.shared.log(state == "error" || state == "timed out" ? .error : .info, "player", line)
    }

    private func measure(_ name: String, _ area: String, work: () async throws -> String) async {
        let started = Date()
        do {
            let detail = try await work()
            record(name, area, .pass, milliseconds(since: started), detail)
        } catch {
            record(name, area, .fail, milliseconds(since: started), error.localizedDescription)
        }
    }

    private func measureValue<T>(_ name: String, _ area: String, detail: () async throws -> String, value: () async throws -> T) async -> T? {
        let started = Date()
        do {
            let result = try await value()
            let text = try await detail()
            record(name, area, .pass, milliseconds(since: started), text)
            return result
        } catch {
            record(name, area, .fail, milliseconds(since: started), error.localizedDescription)
            return nil
        }
    }

    private func record(_ name: String, _ area: String, _ status: SelfTestResult.Status, _ milliseconds: Int, _ detail: String) {
        results.append(SelfTestResult(name: name, area: area, status: status, milliseconds: milliseconds, detail: StashHTTPFraming.redact(detail)))
    }

    private func milliseconds(since date: Date) -> Int {
        Int(Date().timeIntervalSince(date) * 1000)
    }
}
