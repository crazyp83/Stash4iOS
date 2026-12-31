import Foundation
import XCTest
@testable import StashFraming

final class StashHTTPFramingTests: XCTestCase {
    func testSessionCookieMatchesTheStashHost() {
        let server = URL(string: "https://stash.example.com")!
        XCTAssertTrue(StashHTTPFraming.isSessionCookie(name: "session", domain: "stash.example.com", server: server))
        XCTAssertTrue(StashHTTPFraming.isSessionCookie(name: "session", domain: ".stash.example.com", server: server))
        XCTAssertFalse(StashHTTPFraming.isSessionCookie(name: "other", domain: "stash.example.com", server: server))
        XCTAssertFalse(StashHTTPFraming.isSessionCookie(name: "session", domain: "example.com", server: server))
    }

    func testReadsAndGeneratesAPIKeyWithoutClearing() throws {
        XCTAssertFalse(StashHTTPFraming.generateAPIKeyMutation.contains("clear"))
        XCTAssertTrue(StashHTTPFraming.generateAPIKeyMutation.contains("input: {}"))

        let existing = Data(#"{"data":{"configuration":{"general":{"apiKey":"already-set"}}}}"#.utf8)
        guard case .success(let existingKey) = StashHTTPFraming.configurationAPIKey(from: existing) else {
            return XCTFail("expected the saved key")
        }
        XCTAssertEqual(existingKey, "already-set")

        let missing = Data(#"{"data":{"configuration":{"general":{"apiKey":""}}}}"#.utf8)
        guard case .success(let missingKey) = StashHTTPFraming.configurationAPIKey(from: missing) else {
            return XCTFail("expected an empty key")
        }
        XCTAssertEqual(missingKey, "")

        let created = Data(#"{"data":{"generateAPIKey":"new-key"}}"#.utf8)
        guard case .success(let createdKey) = StashHTTPFraming.generatedAPIKey(from: created) else {
            return XCTFail("expected a created key")
        }
        XCTAssertEqual(createdKey, "new-key")

        let denied = Data(#"{"errors":[{"message":"ApiKey: super-secret was denied"}]}"#.utf8)
        let failure = StashHTTPFraming.configurationAPIKey(from: denied)
        guard case .failure(let error) = failure else {
            return XCTFail("expected a failure")
        }
        XCTAssertFalse(error.message.contains("super-secret"))
    }

    func testRedactsAPIKeyAndCookies() {
        let line = "proxy GET /login ApiKey: super-secret Cookie: session=abc Set-Cookie: id=1; Secure authorization: Bearer tok"
        let redacted = StashHTTPFraming.redact(line)
        XCTAssertFalse(redacted.contains("super-secret"))
        XCTAssertFalse(redacted.contains("session=abc"))
        XCTAssertFalse(redacted.contains("id=1"))
        XCTAssertFalse(redacted.contains("Bearer tok"))
        XCTAssertTrue(redacted.contains("ApiKey: [redacted]"))
        XCTAssertTrue(redacted.contains("apikey=abc123") == false)
        let query = StashHTTPFraming.redact("https://stash.example.com/x?apikey=abc123&y=1")
        XCTAssertFalse(query.contains("abc123"))
        XCTAssertTrue(query.contains("apikey=[redacted]"))
        let underscored = StashHTTPFraming.redact("login failed api_key=plain-secret api-key: dashed-secret")
        XCTAssertFalse(underscored.contains("plain-secret"))
        XCTAssertFalse(underscored.contains("dashed-secret"))
        XCTAssertTrue(underscored.contains("api_key=[redacted]"))
        XCTAssertTrue(underscored.contains("api-key: [redacted]"))
    }

    func testRedactsPasswordsTokensAndVariableJSON() {
        let line = StashHTTPFraming.redact("password=hunter2 token: abc session=xyz")
        XCTAssertFalse(line.contains("hunter2"))
        XCTAssertFalse(line.contains("abc"))
        XCTAssertFalse(line.contains("xyz"))
        let json = StashHTTPFraming.redactJSON([
            "title": "keep",
            "password": "hunter2",
            "nested": ["apiKey": "super-secret"]
        ])
        XCTAssertTrue(json.contains("keep"))
        XCTAssertFalse(json.contains("hunter2"))
        XCTAssertFalse(json.contains("super-secret"))
        XCTAssertTrue(json.contains("[redacted]"))
    }

    func testDecodingPathNamesTheMissingField() {
        struct Box: Decodable { let name: String }
        do {
            _ = try JSONDecoder().decode(Box.self, from: Data("{}".utf8))
            XCTFail("expected a decode failure")
        } catch {
            let path = StashHTTPFraming.decodingPath(error)
            XCTAssertTrue(path.contains("name"))
        }
    }

    func testDefaultImageAndSVGDetection() {
        let placeholder = URL(string: "https://stash.example.com/performer/1/image?t=1&default=true")!
        let photo = URL(string: "https://stash.example.com/performer/2/image?t=1")!
        XCTAssertTrue(StashHTTPFraming.isDefaultImageURL(placeholder))
        XCTAssertFalse(StashHTTPFraming.isDefaultImageURL(photo))
        let svg = Data("<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>".utf8)
        XCTAssertTrue(StashHTTPFraming.isSVGPayload(contentType: "image/svg+xml", body: svg))
        XCTAssertTrue(StashHTTPFraming.isSVGPayload(contentType: "text/xml; charset=utf-8", body: svg))
        XCTAssertFalse(StashHTTPFraming.isSVGPayload(contentType: "image/jpeg", body: svg))
    }

    func testMaskedSecretShowsOnlyTheLastFourCharacters() {
        let masked = StashHTTPFraming.maskedSecret("abcdefghijklmnop")
        XCTAssertTrue(masked.hasSuffix("mnop"))
        XCTAssertFalse(masked.contains("abcdefghijkl"))
        XCTAssertEqual(StashHTTPFraming.maskedSecret("abcd"), "••••")
        XCTAssertEqual(StashHTTPFraming.maskedSecret("  "), "")
    }

    func testResumeChoiceSkipsTheStartAndTheEnd() {
        let resume = StashHTTPFraming.resumeDecision(resume: 754, duration: 3600)
        XCTAssertTrue(resume.showsResume)
        XCTAssertEqual(resume.startAt, 754)
        let nearStart = StashHTTPFraming.resumeDecision(resume: 4, duration: 3600)
        XCTAssertFalse(nearStart.showsResume)
        XCTAssertEqual(nearStart.startAt, 0)
        let nearEnd = StashHTTPFraming.resumeDecision(resume: 3500, duration: 3600)
        XCTAssertTrue(nearEnd.watched)
        XCTAssertFalse(nearEnd.showsResume)
        XCTAssertEqual(StashHTTPFraming.resumeSavePoint(position: 3500, duration: 3600), 0)
        XCTAssertEqual(StashHTTPFraming.resumeSavePoint(position: 754, duration: 3600), 754)
    }

    func testCloseResumeKeepsNearEndNormalization() {
        XCTAssertEqual(StashHTTPFraming.closeResumePoint(position: 3500, duration: 3600), 0)
        XCTAssertEqual(StashHTTPFraming.closeResumePoint(position: 754, duration: 3600), 754)
        XCTAssertNil(StashHTTPFraming.closeResumePoint(position: 0.4, duration: 3600))
        XCTAssertNil(StashHTTPFraming.closeResumePoint(position: .nan, duration: 3600))
        // A follow-up close save must not replace a cleared 0 with the raw playhead.
        let flushed = StashHTTPFraming.resumeSavePoint(position: 3500, duration: 3600)
        let closed = StashHTTPFraming.closeResumePoint(position: 3500, duration: 3600)
        XCTAssertEqual(flushed, 0)
        XCTAssertEqual(closed, flushed)
        XCTAssertNotEqual(closed, 3500)
    }

    func testPictureInPictureRestoreUsesTheLivePlayhead() {
        XCTAssertEqual(StashHTTPFraming.pipRestoreOffset(initialStart: 120, currentTime: 845), 845)
        XCTAssertEqual(StashHTTPFraming.pipRestoreOffset(initialStart: 120, currentTime: nil), 120)
        XCTAssertEqual(StashHTTPFraming.pipRestoreOffset(initialStart: 120, currentTime: .nan), 120)
        XCTAssertEqual(StashHTTPFraming.pipRestoreOffset(initialStart: 120, currentTime: 0), 120)
        XCTAssertNotEqual(StashHTTPFraming.pipRestoreOffset(initialStart: 120, currentTime: 845), 120)
    }

    func testFaceIDUnlockFailsClosedAndCoversTheSwitcher() {
        let unavailable = StashHTTPFraming.deviceUnlockDecision(canEvaluate: false, succeeded: false)
        XCTAssertFalse(unavailable.unlocked)
        XCTAssertEqual(unavailable.message, "Set a device passcode to unlock Stash4iOS.")
        let declined = StashHTTPFraming.deviceUnlockDecision(canEvaluate: true, succeeded: false)
        XCTAssertFalse(declined.unlocked)
        XCTAssertEqual(declined.message, "Unlock failed. Try again.")
        let opened = StashHTTPFraming.deviceUnlockDecision(canEvaluate: true, succeeded: true)
        XCTAssertTrue(opened.unlocked)
        XCTAssertNil(opened.message)
        XCTAssertTrue(StashHTTPFraming.shouldCoverLibrary(faceIDLock: true, sceneIsActive: false, locked: false))
        XCTAssertTrue(StashHTTPFraming.shouldCoverLibrary(faceIDLock: true, sceneIsActive: true, locked: true))
        XCTAssertFalse(StashHTTPFraming.shouldCoverLibrary(faceIDLock: true, sceneIsActive: true, locked: false))
        XCTAssertFalse(StashHTTPFraming.shouldCoverLibrary(faceIDLock: false, sceneIsActive: false, locked: true))
    }

    func testUIErrorsAndCrashRecordsAreRedacted() {
        let ui = StashHTTPFraming.displayError("ApiKey: super-secret was denied")
        XCTAssertFalse(ui.contains("super-secret"))
        XCTAssertTrue(ui.contains("[redacted]"))
        let crash = StashHTTPFraming.crashRecord("exception NSInvalidArgumentException: password=hunter2 token: abc123")
        XCTAssertFalse(crash.contains("hunter2"))
        XCTAssertFalse(crash.contains("abc123"))
        XCTAssertTrue(crash.contains("[redacted]"))
        XCTAssertEqual(StashHTTPFraming.displayError("   "), "The server returned an error.")
    }

    func testLockedFlagStaysConsistentAcrossConcurrentUpdates() {
        let flag = StashHTTPFraming.LockedFlag()
        DispatchQueue.concurrentPerform(iterations: 500) { index in
            flag.record(index.isMultiple(of: 2))
            _ = flag.value
        }
        flag.record(true)
        XCTAssertTrue(flag.value)
        flag.record(false)
        XCTAssertFalse(flag.value)

        let group = DispatchGroup()
        let queue = DispatchQueue(label: "stash.flag", attributes: .concurrent)
        for _ in 0..<200 {
            group.enter()
            queue.async {
                flag.record(true)
                _ = flag.value
                group.leave()
            }
            group.enter()
            queue.async {
                flag.record(false)
                _ = flag.value
                group.leave()
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 5), .success)
        flag.record(true)
        XCTAssertTrue(flag.value)
    }

    func testDirectPlayUsesIOSContainersAndCodecs() {
        let mp4 = StashHTTPFraming.directPlayDecision(format: "mov,mp4,m4a,3gp,3g2,mj2", videoCodec: "h264", audioCodec: "aac")
        XCTAssertTrue(mp4.playDirect)
        let hevc = StashHTTPFraming.directPlayDecision(format: "mp4", videoCodec: "hevc", audioCodec: "alac")
        XCTAssertTrue(hevc.playDirect)
        let silent = StashHTTPFraming.directPlayDecision(format: "m4v", videoCodec: "h264", audioCodec: "")
        XCTAssertTrue(silent.playDirect)
        let mkv = StashHTTPFraming.directPlayDecision(format: "matroska,webm", videoCodec: "h264", audioCodec: "aac")
        XCTAssertFalse(mkv.playDirect)
        let opus = StashHTTPFraming.directPlayDecision(format: "mov,mp4,m4a,3gp,3g2,mj2", videoCodec: "h264", audioCodec: "opus")
        XCTAssertFalse(opus.playDirect)
        let streams = [
            StashHTTPFraming.NamedStream(label: "Direct stream", mimeType: "video/mp4", url: "/scene/1/stream"),
            StashHTTPFraming.NamedStream(label: "HLS 4K (2160p)", mimeType: "application/vnd.apple.mpegurl", url: "/scene/1/stream.m3u8?resolution=FOUR_K"),
            StashHTTPFraming.NamedStream(label: "HLS", mimeType: "application/vnd.apple.mpegurl", url: "/scene/1/stream.m3u8?resolution=ORIGINAL")
        ]
        XCTAssertEqual(StashHTTPFraming.directStreamURL(streams), "/scene/1/stream")
        XCTAssertEqual(StashHTTPFraming.hlsStreamURL(streams), "/scene/1/stream.m3u8?resolution=ORIGINAL")
    }

    func testScenePlayDecisionLooksPastTheFirstFile() {
        let files = [
            StashHTTPFraming.FilePlayInfo(format: "matroska,webm", videoCodec: "h264", audioCodec: "aac"),
            StashHTTPFraming.FilePlayInfo(format: "mp4", videoCodec: "h264", audioCodec: "aac")
        ]
        let decision = StashHTTPFraming.sceneDirectPlayDecision(files: files)
        XCTAssertTrue(decision.playDirect)
        XCTAssertEqual(StashHTTPFraming.preferredPlayFileIndex(files: files), 1)
        let hlsOnly = [
            StashHTTPFraming.FilePlayInfo(format: "matroska,webm", videoCodec: "vp9", audioCodec: "opus")
        ]
        XCTAssertFalse(StashHTTPFraming.sceneDirectPlayDecision(files: hlsOnly).playDirect)
    }

    func testAuthFallbackIgnoresTimeoutsAndDrops() {
        XCTAssertTrue(StashHTTPFraming.httpStatusLooksUnauthorized(401))
        XCTAssertTrue(StashHTTPFraming.failureLooksUnauthorized("HTTP 401"))
        XCTAssertTrue(StashHTTPFraming.failureLooksUnauthorized("unauthorized"))
        XCTAssertFalse(StashHTTPFraming.failureLooksUnauthorized("timed out waiting for connection_ack"))
        XCTAssertFalse(StashHTTPFraming.failureLooksUnauthorized("The network connection was lost."))
        XCTAssertFalse(StashHTTPFraming.failureLooksUnauthorized("Message too long"))
        XCTAssertEqual(StashHTTPFraming.statusMentioned(in: "server returned HTTP 403"), 403)
        XCTAssertNil(StashHTTPFraming.statusMentioned(in: "scene 401 finished"))
    }

    func testTrackWatchWaitsForASlowDirectStart() {
        XCTAssertEqual(
            StashHTTPFraming.trackWatchAction(elapsed: 4, playing: false, itemFailed: false, tracksLoaded: false, hasPlayableVideo: false, hasHLSFallback: true),
            .keepWatching
        )
        XCTAssertEqual(
            StashHTTPFraming.trackWatchAction(elapsed: 5, playing: false, itemFailed: false, tracksLoaded: true, hasPlayableVideo: true, hasHLSFallback: true),
            .keepWatching
        )
        XCTAssertEqual(
            StashHTTPFraming.trackWatchAction(elapsed: 5, playing: false, itemFailed: false, tracksLoaded: true, hasPlayableVideo: false, hasHLSFallback: true),
            .fallbackToHLS
        )
        XCTAssertEqual(
            StashHTTPFraming.trackWatchAction(elapsed: 5, playing: false, itemFailed: false, tracksLoaded: true, hasPlayableVideo: false, hasHLSFallback: false),
            .showRecovery
        )
        XCTAssertEqual(
            StashHTTPFraming.trackWatchAction(elapsed: 16, playing: false, itemFailed: false, tracksLoaded: false, hasPlayableVideo: false, hasHLSFallback: false),
            .showRecovery
        )
        XCTAssertEqual(
            StashHTTPFraming.trackWatchAction(elapsed: 2, playing: true, itemFailed: false, tracksLoaded: true, hasPlayableVideo: true, hasHLSFallback: true),
            .stop
        )
        XCTAssertGreaterThan(StashHTTPFraming.trackWatchGiveUpSeconds, 4)
    }

    func testSceneEditRollbackOnlyWhenMetadataWasNotSaved() {
        XCTAssertTrue(StashHTTPFraming.sceneEditShouldRollback(metadataSaved: false))
        XCTAssertFalse(StashHTTPFraming.sceneEditShouldRollback(metadataSaved: true))
    }

    func testLogCapKeepsTheNewestBytes() {
        let short = StashHTTPFraming.capNewestLog("short log", limit: 220)
        XCTAssertFalse(short.truncated)
        XCTAssertEqual(short.text, "short log")
        let bulky = String(repeating: "x", count: 1000)
        let capped = StashHTTPFraming.capNewestLog(bulky, limit: 220)
        XCTAssertTrue(capped.truncated)
        XCTAssertTrue(capped.text.hasPrefix("[truncated]"))
        XCTAssertLessThanOrEqual(capped.text.utf8.count, 220)
        XCTAssertTrue(capped.text.hasSuffix("x"))
    }

    func testErrorLogsStayWhenDebugLoggingIsOff() {
        XCTAssertTrue(StashHTTPFraming.recordsLog(levelRank: 4, debugEnabled: false, force: false))
        XCTAssertTrue(StashHTTPFraming.recordsLog(levelRank: 3, debugEnabled: false, force: false))
        XCTAssertFalse(StashHTTPFraming.recordsLog(levelRank: 2, debugEnabled: false, force: false))
        XCTAssertFalse(StashHTTPFraming.recordsLog(levelRank: 1, debugEnabled: false, force: false))
        XCTAssertFalse(StashHTTPFraming.recordsLog(levelRank: 0, debugEnabled: true, force: false))
        XCTAssertTrue(StashHTTPFraming.recordsLog(levelRank: 0, debugEnabled: false, force: true))
        XCTAssertTrue(StashHTTPFraming.recordsLog(levelRank: 1, debugEnabled: true, force: false))
    }

    func testReconnectDelayBacksOffAndCaps() {
        let delays = (1...7).map { StashHTTPFraming.reconnectDelay(attempt: $0) }
        XCTAssertEqual(delays, [1, 2, 4, 8, 16, 32, 32])
    }

    func testOversizedSocketStaysOnPolling() {
        XCTAssertEqual(StashHTTPFraming.socketMessageBytes, 16 * 1024 * 1024)
        XCTAssertEqual(StashHTTPFraming.socketStableSeconds, 5)
        XCTAssertFalse(StashHTTPFraming.messageTooLong("timed out waiting for connection_ack"))
        XCTAssertTrue(StashHTTPFraming.messageTooLong("The operation couldn’t be completed. Message too long"))
        XCTAssertTrue(StashHTTPFraming.messageTooLong("POSIX error 40 EMSGSIZE"))
        XCTAssertEqual(StashHTTPFraming.socketRetryDelay(attempt: 1, tooLongStreak: 1, reason: "Message too long"), 1)
        XCTAssertEqual(StashHTTPFraming.socketRetryDelay(attempt: 2, tooLongStreak: 2, reason: "Message too long"), 2)
        XCTAssertEqual(StashHTTPFraming.socketRetryDelay(attempt: 1, tooLongStreak: 3, reason: "Message too long"), 60)
        XCTAssertEqual(StashHTTPFraming.socketRetryDelay(attempt: 4, tooLongStreak: 3, reason: "timed out"), 8)
    }

    func testBlobBackupFlagStartsAtStash031() {
        XCTAssertFalse(StashHTTPFraming.stashAllowsBlobBackup("v0.28.1"))
        XCTAssertFalse(StashHTTPFraming.stashAllowsBlobBackup("v0.30.1"))
        XCTAssertTrue(StashHTTPFraming.stashAllowsBlobBackup("v0.31.0"))
        XCTAssertTrue(StashHTTPFraming.stashAllowsBlobBackup("v0.32.0"))
        XCTAssertTrue(StashHTTPFraming.stashAllowsBlobBackup("0.31"))
        XCTAssertFalse(StashHTTPFraming.stashAllowsBlobBackup("development"))
        XCTAssertFalse(StashHTTPFraming.stashAllowsBlobBackup(""))
    }

    func testSecretSettingNamesStayHidden() {
        XCTAssertTrue(StashHTTPFraming.settingNameLooksSecret("api_key"))
        XCTAssertTrue(StashHTTPFraming.settingNameLooksSecret("API-Key"))
        XCTAssertTrue(StashHTTPFraming.settingNameLooksSecret("password"))
        XCTAssertTrue(StashHTTPFraming.settingNameLooksSecret("access_token"))
        XCTAssertTrue(StashHTTPFraming.settingNameLooksSecret("client_secret"))
        XCTAssertFalse(StashHTTPFraming.settingNameLooksSecret("serverName"))
        XCTAssertFalse(StashHTTPFraming.settingNameLooksSecret("maxSessionAge"))
        let redacted = StashHTTPFraming.redactJSON(["scraper_api_key": "hidden-value", "maxSessionAge": 1200])
        XCTAssertFalse(redacted.contains("hidden-value"))
        XCTAssertTrue(redacted.contains("1200"))
    }

    func testReferencedAssetsSkipIconAndKeepModuleScript() {
        let html = """
        <link rel="shortcut icon" href="data:,">
        <link rel="stylesheet" href="login/login.css">
        <link rel="stylesheet" href="css">
        <script src="login/locale"></script>
        <script type="module" src="/assets/index-abc.js"></script>
        """
        XCTAssertEqual(
            StashHTTPFraming.referencedAssets(in: html),
            ["login/locale", "/assets/index-abc.js", "login/login.css", "css"]
        )
    }
}
