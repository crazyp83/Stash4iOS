import XCTest
@testable import StashApp

final class PlaybackLogicTests: XCTestCase {
    func testDirectPlayChoosesHLSForMatroska() {
        let mp4 = StashHTTPFraming.directPlayDecision(format: "mov,mp4,m4a,3gp,3g2,mj2", videoCodec: "h264", audioCodec: "aac")
        let hevc = StashHTTPFraming.directPlayDecision(format: "mp4", videoCodec: "hevc", audioCodec: "aac")
        let mkv = StashHTTPFraming.directPlayDecision(format: "matroska,webm", videoCodec: "h264", audioCodec: "aac")
        XCTAssertTrue(mp4.playDirect)
        XCTAssertTrue(hevc.playDirect)
        XCTAssertFalse(mkv.playDirect)
    }

    func testResumeButtonStaysAwayFromTheEnds() {
        let resume = StashHTTPFraming.resumeDecision(resume: 15, duration: 60)
        let nearStart = StashHTTPFraming.resumeDecision(resume: 4, duration: 60)
        let nearEnd = StashHTTPFraming.resumeDecision(resume: 50, duration: 60)
        XCTAssertTrue(resume.showsResume)
        XCTAssertEqual(resume.startAt, 15)
        XCTAssertFalse(nearStart.showsResume)
        XCTAssertTrue(nearEnd.watched)
        XCTAssertEqual(StashHTTPFraming.resumeSavePoint(position: 50, duration: 60), 0)
    }

    func testErrorsAreRecordedWhenDebugLoggingIsOff() {
        XCTAssertTrue(StashHTTPFraming.recordsLog(levelRank: 4, debugEnabled: false, force: false))
        XCTAssertFalse(StashHTTPFraming.recordsLog(levelRank: 1, debugEnabled: false, force: false))
        XCTAssertTrue(StashHTTPFraming.recordsLog(levelRank: 1, debugEnabled: true, force: false))
    }

    func testScenePlayDecisionUsesALaterPlayableFile() {
        let files = [
            StashHTTPFraming.FilePlayInfo(format: "matroska,webm", videoCodec: "h264", audioCodec: "aac"),
            StashHTTPFraming.FilePlayInfo(format: "mov,mp4,m4a,3gp,3g2,mj2", videoCodec: "hevc", audioCodec: "aac")
        ]
        XCTAssertTrue(StashHTTPFraming.sceneDirectPlayDecision(files: files).playDirect)
        XCTAssertEqual(StashHTTPFraming.preferredPlayFileIndex(files: files), 1)
    }

    func testSlowDirectStartDoesNotGiveUpAtFourSeconds() {
        XCTAssertEqual(
            StashHTTPFraming.trackWatchAction(
                elapsed: 4,
                playing: false,
                itemFailed: false,
                tracksLoaded: false,
                hasPlayableVideo: false,
                hasHLSFallback: true
            ),
            .keepWatching
        )
    }

    func testPlaybackAndSocketFallbackOnlyOnAuthFailure() {
        XCTAssertTrue(StashHTTPFraming.failureLooksUnauthorized("unauthorized", status: nil))
        XCTAssertTrue(StashHTTPFraming.failureLooksUnauthorized("closed", status: 401))
        XCTAssertFalse(StashHTTPFraming.failureLooksUnauthorized("timed out waiting for connection_ack"))
        XCTAssertFalse(StashHTTPFraming.httpStatusLooksUnauthorized(500))
    }

    func testSessionCookieFlagFollowsTheLiveCookieJar() {
        let previousServer = StashSettings.serverURL
        let previousFlag = UserDefaults.standard.bool(forKey: StashSettings.hasSessionCookieKey)
        defer {
            StashSettings.serverURL = previousServer
            StashSettings.hasSessionCookie = previousFlag
            if let server = previousServer.flatMap({ StashSettings.validatedServerURL(from: $0) }) {
                StashSettings.clearCookies(for: server)
            }
        }

        StashSettings.serverURL = "https://stash.example.com"
        StashSettings.hasSessionCookie = true
        if let server = StashSettings.validatedServerURL(from: "https://stash.example.com") {
            StashSettings.clearCookies(for: server)
        }
        XCTAssertFalse(StashSettings.hasSessionCookie)

        let cookie = HTTPCookie(properties: [
            .domain: "stash.example.com",
            .path: "/",
            .name: "session",
            .value: "live-cookie",
            .secure: "TRUE"
        ])
        XCTAssertNotNil(cookie)
        if let cookie {
            HTTPCookieStorage.shared.setCookie(cookie)
        }
        XCTAssertTrue(StashSettings.hasSessionCookie)
        if let server = StashSettings.validatedServerURL(from: "https://stash.example.com") {
            StashSettings.clearCookies(for: server)
        }
        XCTAssertFalse(StashSettings.hasSessionCookie)
    }
}
