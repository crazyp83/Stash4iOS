import AVFoundation
import AVKit
import Foundation
import SwiftDraw
import UIKit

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
        if StashSettings.authMode == .apiKey || StashSettings.usesAPIKey {
            await measure("API key header", "Auth") {
                guard let saved = StashKeychain.read(ignoringCache: true), !saved.isEmpty else {
                    throw StashAPIError.message("API key login is on, but the Keychain has no key.")
                }
                let info = try await client.version()
                guard info.usedAPIKey else {
                    throw StashAPIError.message("the version request did not keep the ApiKey header")
                }
                return "Keychain has a key and requests include the ApiKey header. The value is not shown."
            }
        } else {
            record("API key header", "Auth", .skip, 0, "API key login is off, so requests use the session.")
        }
    }

    private func sceneTests(includePlayback: Bool, includeSearch: Bool, includeList: Bool) async -> String? {
        if includePlayback {
            await measure("Play choice", "Playback") {
                let mp4 = StashHTTPFraming.directPlayDecision(format: "mov,mp4,m4a,3gp,3g2,mj2", videoCodec: "h264", audioCodec: "aac")
                let hevc = StashHTTPFraming.directPlayDecision(format: "mp4", videoCodec: "hevc", audioCodec: "alac")
                let mkv = StashHTTPFraming.directPlayDecision(format: "matroska,webm", videoCodec: "h264", audioCodec: "aac")
                let vp9 = StashHTTPFraming.directPlayDecision(format: "mov,mp4,m4a,3gp,3g2,mj2", videoCodec: "vp9", audioCodec: "aac")
                guard mp4.playDirect, hevc.playDirect, !mkv.playDirect, !vp9.playDirect else {
                    throw StashAPIError.message("direct play decision was wrong")
                }
                let streams = [
                    StashHTTPFraming.NamedStream(label: "MP4", mimeType: "video/mp4", url: "/scene/1/stream.mp4"),
                    StashHTTPFraming.NamedStream(label: "HLS 4K (2160p)", mimeType: "application/vnd.apple.mpegurl", url: "/scene/1/stream.m3u8?resolution=FOUR_K"),
                    StashHTTPFraming.NamedStream(label: "HLS", mimeType: "application/vnd.apple.mpegurl", url: "/scene/1/stream.m3u8?resolution=ORIGINAL"),
                    StashHTTPFraming.NamedStream(label: "Direct stream", mimeType: "video/mp4", url: "/scene/1/stream")
                ]
                guard StashHTTPFraming.directStreamURL(streams) == "/scene/1/stream" else {
                    throw StashAPIError.message("direct stream label was not selected")
                }
                guard StashHTTPFraming.hlsStreamURL(streams) == "/scene/1/stream.m3u8?resolution=ORIGINAL" else {
                    throw StashAPIError.message("original HLS label was not selected")
                }
                return "mp4/h264/aac and hevc/alac direct; mkv and vp9 use HLS"
            }
            await measure("Resume choice", "Playback") {
                let resume = StashHTTPFraming.resumeDecision(resume: 754, duration: 3600)
                let nearStart = StashHTTPFraming.resumeDecision(resume: 4, duration: 3600)
                let nearEnd = StashHTTPFraming.resumeDecision(resume: 3500, duration: 3600)
                let none = StashHTTPFraming.resumeDecision(resume: 0, duration: 3600)
                guard resume.showsResume, abs(resume.startAt - 754) < 0.1 else {
                    throw StashAPIError.message("a midpoint resume was not offered")
                }
                guard !nearStart.showsResume, nearStart.startAt == 0 else {
                    throw StashAPIError.message("a resume near the start was offered")
                }
                guard nearEnd.watched, !nearEnd.showsResume, nearEnd.startAt == 0 else {
                    throw StashAPIError.message("a resume near the end was not treated as watched")
                }
                guard !none.showsResume, StashHTTPFraming.resumeSavePoint(position: 3500, duration: 3600) == 0 else {
                    throw StashAPIError.message("a finished scene would still save a resume point")
                }
                return "resume 12:34; start over near the end"
            }
            await measure("Picture in picture", "Playback") {
                try StashPlayback.prepareSession()
                let session = AVAudioSession.sharedInstance()
                guard session.category == .playback else {
                    throw StashAPIError.message("audio session category is \(session.category.rawValue)")
                }
                if !AVPictureInPictureController.isPictureInPictureSupported() {
                    #if targetEnvironment(simulator)
                    throw SelfTestSkip("audio session is playback; this simulator reports picture in picture unsupported")
                    #else
                    throw StashAPIError.message("picture in picture is not supported on this device")
                    #endif
                }
                return "audio session playback; picture in picture supported"
            }
        }
        if includeList {
            await measure("Continue watching", "Scenes") {
                var query = StashGraphQL.SceneQuery()
                query.resumeGreaterThan = 0
                query.sort = "resume_time"
                let page = try await client.scenes(query)
                return "\(page.count) scenes with resume"
            }
        }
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
        await measure("SVG renderer", "Library") {
            let svg = Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"8\" height=\"8\"><rect width=\"8\" height=\"8\" fill=\"red\"/></svg>".utf8)
            guard let image = UIImage(svgData: svg), image.size.width > 0 else {
                throw StashAPIError.message("SVG did not render")
            }
            return "rendered a local SVG"
        }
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
            let found = try await scanImages { page in
                let result = try await client.performers(text: "", page: page, sort: "name", direction: "ASC")
                return result.items.map { ImageCandidate(id: $0.id, path: $0.imagePath) }
            }
            guard let id = found.detailID else { return "0 performers" }
            _ = try await client.performer(id: id)
            return try await describeImages(real: found.real, placeholder: found.placeholder)
        }
    }

    private func checkStudios() async {
        await measure("Studios", "Library") {
            let found = try await scanImages { page in
                let result = try await client.studios(text: "", page: page, sort: "name", direction: "ASC")
                return result.items.map { ImageCandidate(id: $0.id, path: $0.imagePath) }
            }
            guard let id = found.detailID else { return "0 studios" }
            _ = try await client.studio(id: id)
            return try await describeImages(real: found.real, placeholder: found.placeholder)
        }
    }

    private func checkTags() async {
        await measure("Tags", "Library") {
            let found = try await scanImages { page in
                let result = try await client.tags(text: "", page: page, sort: "name", direction: "ASC")
                return result.items.map { ImageCandidate(id: $0.id, path: $0.imagePath) }
            }
            guard let id = found.detailID else { return "0 tags" }
            _ = try await client.tag(id: id)
            return try await describeImages(real: found.real, placeholder: found.placeholder)
        }
    }

    private func checkGroups() async {
        await measure("Groups", "Library") {
            let found = try await scanImages { page in
                let result = try await client.groups(text: "", page: page, sort: "name", direction: "ASC")
                return result.items.map { ImageCandidate(id: $0.id, path: $0.frontImagePath) }
            }
            guard let id = found.detailID else { return "0 groups" }
            _ = try await client.group(id: id)
            return try await describeImages(real: found.real, placeholder: found.placeholder)
        }
    }

    private func checkGalleries() async {
        await measure("Galleries", "Library") {
            let found = try await scanImages { page in
                let result = try await client.galleries(text: "", page: page, sort: "date", direction: "DESC")
                return result.items.map { ImageCandidate(id: $0.id, path: $0.paths?.cover) }
            }
            guard let id = found.detailID else { return "0 galleries" }
            _ = try await client.gallery(id: id)
            return try await describeImages(real: found.real, placeholder: found.placeholder)
        }
    }

    private func checkImages() async {
        await measure("Images", "Library") {
            let found = try await scanImages { page in
                let result = try await client.images(text: "", page: page, sort: "date", direction: "DESC", galleryID: nil)
                return result.items.map { ImageCandidate(id: $0.id, path: $0.paths?.thumbnail ?? $0.paths?.image) }
            }
            guard let id = found.detailID else { return "0 images" }
            _ = try await client.image(id: id)
            return try await describeImages(real: found.real, placeholder: found.placeholder)
        }
    }

    private func checkMarkers() async {
        await measure("Markers", "Library") {
            let page = try await client.markers(text: "", page: 1)
            return "\(page.count) markers"
        }
    }

    private struct ImageCandidate {
        let id: String
        let path: String?
    }

    private func scanImages(load: (Int) async throws -> [ImageCandidate]) async throws -> (detailID: String?, real: String?, placeholder: String?) {
        var detailID: String?
        var real: String?
        var placeholder: String?
        for page in 1...3 {
            let items = try await load(page)
            if items.isEmpty { break }
            for item in items where detailID == nil {
                detailID = item.id
            }
            for item in items {
                guard let path = item.path, let url = client.mediaURL(path) else { continue }
                if StashHTTPFraming.isDefaultImageURL(url) {
                    if placeholder == nil { placeholder = path }
                } else if real == nil {
                    real = path
                    detailID = item.id
                }
                if real != nil, placeholder != nil { return (detailID, real, placeholder) }
            }
            if items.count < 40 { break }
        }
        return (detailID, real, placeholder)
    }

    private func describeImages(real: String?, placeholder: String?) async throws -> String {
        var notes: [String] = []
        if let real, let url = client.mediaURL(real) {
            switch await client.picture(url) {
            case .raster:
                notes.append("custom image raster")
            case .svg:
                notes.append("custom image SVG")
            case .placeholder(let reason, _):
                throw StashAPIError.message("custom image failed: \(reason)")
            }
        } else {
            notes.append("no custom image in the first pages")
        }
        if let placeholder, let url = client.mediaURL(placeholder) {
            switch await client.picture(url) {
            case .placeholder:
                notes.append("placeholder shown as a symbol")
            case .raster, .svg:
                throw StashAPIError.message("a default placeholder was decoded as a photo")
            }
        }
        return notes.joined(separator: ", ")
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
        await measure("Scraping settings", "Tasks") {
            _ = try await client.scrapingSettings()
            return "scraping settings loaded"
        }
        await measure("DLNA settings", "Tasks") {
            _ = try await client.dlnaSettings()
            return "dlna settings loaded"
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
        await measure("Websocket reconnect", "Tasks") {
            let delays = (1...7).map { StashHTTPFraming.reconnectDelay(attempt: $0) }
            guard delays == [1, 2, 4, 8, 16, 32, 32] else {
                throw StashAPIError.message("backoff was \(delays)")
            }
            let (line, failed) = await client.probeWebSocket()
            if failed {
                throw StashAPIError.message("backoff 1s–32s; socket did not connect (\(line))")
            }
            return "backoff 1s–32s; \(line)"
        }
        await measure("Log compression", "Tasks") {
            let sample = String(repeating: "websocket next jobsSubscribe line\n", count: 80)
            let capped = StashHTTPFraming.capNewestLog(sample + String(repeating: "z", count: 400), limit: 220)
            guard capped.truncated, capped.text.hasPrefix("[truncated]"), capped.text.utf8.count <= 220 else {
                throw StashAPIError.message("log cap did not keep the newest bytes")
            }
            guard !StashHTTPFraming.capNewestLog("short log", limit: 220).truncated else {
                throw StashAPIError.message("a short log was marked truncated")
            }
            let bytes = Data(sample.utf8)
            guard let gzip = StashGzip.compress(bytes),
                  gzip.count >= 2, gzip[0] == 0x1f, gzip[1] == 0x8b, gzip.count < bytes.count else {
                throw StashAPIError.message("gzip did not compress the log")
            }
            return "gzip \(bytes.count) bytes to \(gzip.count); cap \(capped.text.utf8.count)"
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
        await measure("Resume time", "Scenes") {
            let original = scene.resumeTime
            try await client.saveActivity(id: sceneID, resume: 42, playDuration: nil)
            let updated = try await client.scene(id: sceneID).0
            guard let saved = updated.resumeTime, abs(saved - 42) < 1 else {
                throw StashAPIError.message("resume_time was not saved")
            }
            try await client.saveActivity(id: sceneID, resume: original ?? 0, playDuration: nil)
            let restored = try await client.scene(id: sceneID).0.resumeTime ?? 0
            guard abs(restored - (original ?? 0)) < 1 else {
                throw StashAPIError.message("resume_time was not restored")
            }
            return "saved 42s and restored"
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
                let status = try? await client.streamAuthStatus(url, includeKey: true)
                let rejected = status.map(StashHTTPFraming.httpStatusLooksUnauthorized) ?? StashHTTPFraming.failureLooksUnauthorized(error.localizedDescription)
                if rejected, StashSettings.usesAPIKey, StashSettings.hasSessionCookie {
                    StashDebugLog.shared.log(.debug, "auth", "playback rejected the API key; retrying with the session cookie")
                    let fallback = AVPlayer(playerItem: client.playerItem(for: url, includeKey: false))
                    fallback.play()
                    let retry = Date()
                    while Date().timeIntervalSince(retry) < 8 {
                        if fallback.timeControlStatus == .playing {
                            logPlayer(fallback, "playing")
                            fallback.pause()
                            return
                        }
                        if fallback.currentItem?.error != nil {
                            logPlayer(fallback, "error")
                            throw error
                        }
                        try await Task.sleep(nanoseconds: 300_000_000)
                    }
                }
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
        } catch let skip as SelfTestSkip {
            record(name, area, .skip, milliseconds(since: started), skip.message)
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

private struct SelfTestSkip: Error {
    let message: String
    init(_ message: String) { self.message = message }
}
