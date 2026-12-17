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
}
