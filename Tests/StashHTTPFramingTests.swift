import Foundation
import XCTest
@testable import StashFraming

final class StashHTTPFramingTests: XCTestCase {
    func testDirectLoadUnlessManualKeyOrTrustNeedsProxy() {
        XCTAssertFalse(StashHTTPFraming.shouldUseProxy(
            apiKeyIsSet: false, apiKeyWasTyped: false, hasCookieSession: false, trustCertificate: false, bypass: false
        ))
        XCTAssertFalse(StashHTTPFraming.shouldUseProxy(
            apiKeyIsSet: true, apiKeyWasTyped: false, hasCookieSession: true, trustCertificate: false, bypass: false
        ))
        XCTAssertTrue(StashHTTPFraming.shouldUseProxy(
            apiKeyIsSet: true, apiKeyWasTyped: true, hasCookieSession: false, trustCertificate: false, bypass: false
        ))
        XCTAssertFalse(StashHTTPFraming.shouldUseProxy(
            apiKeyIsSet: true, apiKeyWasTyped: true, hasCookieSession: true, trustCertificate: false, bypass: false
        ))
        XCTAssertTrue(StashHTTPFraming.shouldUseProxy(
            apiKeyIsSet: false, apiKeyWasTyped: false, hasCookieSession: false, trustCertificate: true, bypass: false
        ))
        XCTAssertFalse(StashHTTPFraming.shouldUseProxy(
            apiKeyIsSet: true, apiKeyWasTyped: true, hasCookieSession: false, trustCertificate: true, bypass: true
        ))
    }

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
        guard case .failure(let message) = failure else {
            return XCTFail("expected a failure")
        }
        XCTAssertFalse(message.contains("super-secret"))
    }

    func testCookieDropsDomainAndSecure() {
        let raw = "session=abc; Path=/; Domain=stash.example.com; Secure; HttpOnly; SameSite=None"
        XCTAssertEqual(
            StashHTTPFraming.rewriteCookie(raw),
            "session=abc; Path=/; HttpOnly; SameSite=Lax"
        )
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

    func testLargeGzipChunkedBodyUsesDecodedContentLength() throws {
        var original = Data(repeating: 0x61, count: 1_200_000)
        // Bytes a naive chunk parser would treat as the end of the body.
        original.replaceSubrange(100..<103, with: Data("0\r\n".utf8))
        let chunkedOriginal = StashHTTPFraming.encodeChunked(original, chunkSize: 8 * 1024)
        XCTAssertEqual(try StashHTTPFraming.decodeChunked(chunkedOriginal), original)

        let gzipped = try gzip(original)
        XCTAssertGreaterThan(original.count, 1_000_000)
        XCTAssertLessThan(gzipped.count, original.count)

        let chunked = StashHTTPFraming.encodeChunked(gzipped, chunkSize: 8 * 1024)
        let recoveredGzip = try StashHTTPFraming.decodeChunked(chunked)
        XCTAssertEqual(recoveredGzip, gzipped)

        let framed = StashHTTPFraming.bufferedResponse(
            status: 200,
            headers: [
                ("Content-Type", "application/javascript"),
                ("Content-Encoding", "gzip"),
                ("Content-Length", "\(gzipped.count)"),
                ("Transfer-Encoding", "chunked"),
                ("Connection", "keep-alive")
            ],
            body: original,
            networkBytes: gzipped.count
        )
        let head = framed.head.lowercased()
        XCTAssertTrue(framed.head.contains("Content-Length: \(original.count)\r\n"))
        XCTAssertFalse(head.contains("content-encoding"))
        XCTAssertFalse(head.contains("transfer-encoding"))
        XCTAssertFalse(framed.head.contains("Content-Length: \(gzipped.count)\r\n"))
        XCTAssertEqual(framed.body, original)

        let stillCompressed = StashHTTPFraming.bufferedResponse(
            status: 200,
            headers: [
                ("Content-Type", "application/javascript"),
                ("Content-Encoding", "gzip"),
                ("Content-Length", "\(gzipped.count)")
            ],
            body: gzipped,
            networkBytes: gzipped.count
        )
        XCTAssertTrue(stillCompressed.head.lowercased().contains("content-encoding: gzip"))
        XCTAssertTrue(stillCompressed.head.contains("Content-Length: \(gzipped.count)"))
        XCTAssertEqual(stillCompressed.body, gzipped)
    }

    private func gzip(_ data: Data) throws -> Data {
        let input = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: input)
        defer { try? FileManager.default.removeItem(at: input) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        process.arguments = ["-c", "-n", input.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let compressed = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(compressed.prefix(2), Data([0x1f, 0x8b]))
        return compressed
    }
}
