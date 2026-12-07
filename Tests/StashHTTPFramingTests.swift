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
