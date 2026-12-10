import XCTest

final class StashFlowUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        executionTimeAllowance = 1500
    }

    func testDisposableLocalServer() throws {
        let env = ProcessInfo.processInfo.environment
        guard let server = env["STASH_UI_URL"],
              let username = env["STASH_UI_USER"],
              let password = env["STASH_UI_PASSWORD"],
              let host = URL(string: server)?.host?.lowercased(),
              host == "127.0.0.1" || host == "localhost" else {
            XCTFail("STASH_UI_URL, STASH_UI_USER, and STASH_UI_PASSWORD must name the disposable localhost server")
            return
        }

        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "-stashServer", server, "-stashUser", username, "-stashPassword", password]
        app.launch()

        let serverField = element("serverAddress", in: app)
        XCTAssertTrue(serverField.waitForExistence(timeout: 20))
        XCTAssertEqual(serverField.value as? String, server)
        let userField = element("username", in: app)
        XCTAssertEqual(userField.value as? String, username)
        tap(id: "signIn", in: app)
        let useKey = app.buttons["Use the existing key"]
        let visible = app.staticTexts.allElementsBoundByIndex.prefix(8).map(\.label).joined(separator: " | ")
        XCTAssertTrue(useKey.waitForExistence(timeout: 40), "the API key prompt did not appear after the password login. On screen: \(visible)")
        capture("signed-in-api-key", app)
        useKey.tap()

        XCTAssertTrue(app.staticTexts["All scenes"].waitForExistence(timeout: 40))
        XCTAssertTrue(app.staticTexts["Recently added"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.descendants(matching: .any)["seeAllRecent"].waitForExistence(timeout: 10))
        tap(id: "allScenes", in: app)
        openScene("uitest-h264", in: app)
        XCTAssertTrue(app.buttons["resumeButton"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["startFromBeginning"].exists)
        tap(id: "resumeButton", in: app)
        XCTAssertTrue(app.staticTexts["Direct"].waitForExistence(timeout: 15))
        tap(id: "playerStartOver", in: app)
        tap(id: "closePlayer", in: app)
        if app.buttons["startFromBeginning"].waitForExistence(timeout: 3) {
            tap(id: "startFromBeginning", in: app)
        } else {
            tap(id: "playButton", in: app)
        }
        XCTAssertTrue(app.staticTexts["Direct"].waitForExistence(timeout: 15))
        tap(id: "closePlayer", in: app)
        capture("h264-direct", app)

        back(in: app)
        openScene("uitest-hevc", in: app)
        tap(id: "playButton", in: app)
        XCTAssertTrue(app.staticTexts["Direct"].waitForExistence(timeout: 15))
        tap(id: "closePlayer", in: app)

        back(in: app)
        openScene("uitest-mkv", in: app)
        tap(id: "playButton", in: app)
        XCTAssertTrue(app.staticTexts["HLS"].waitForExistence(timeout: 15))
        capture("mkv-hls", app)
        tap(id: "closePlayer", in: app)

        back(in: app)
        openScene("uitest-h264", in: app)
        replaceTitle("uitest-h264-edited", in: app)
        XCTAssertTrue(app.staticTexts["uitest-h264-edited"].waitForExistence(timeout: 20))
        replaceTitle("uitest-h264", in: app)
        XCTAssertTrue(app.staticTexts["uitest-h264"].waitForExistence(timeout: 20))
        capture("edited-restored", app)

        XCUIDevice.shared.press(.home)
        sleep(2)
        app.activate()
        XCTAssertTrue(app.buttons["editScene"].waitForExistence(timeout: 20))

        app.tabBars.buttons["Settings"].tap()
        var foundSettings = app.descendants(matching: .any)["openServerSettings"].waitForExistence(timeout: 2)
        if !foundSettings {
            for _ in 0..<4 {
                app.swipeUp()
                if app.descendants(matching: .any)["openServerSettings"].waitForExistence(timeout: 2) {
                    foundSettings = true
                    break
                }
            }
        }
        XCTAssertTrue(foundSettings, "Stash settings row was not on the Settings screen")
        tap(id: "openServerSettings", in: app)
        let save = app.descendants(matching: .any)["saveGeneral"]
        XCTAssertTrue(save.waitForExistence(timeout: 30))
        let enabled = expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: save)
        wait(for: [enabled], timeout: 30)
        let access = app.switches["logAccess"]
        XCTAssertTrue(access.waitForExistence(timeout: 10))
        let startedOn = (access.value as? String) == "1"
        access.tap()
        let firstSave = waitForSave(in: app)
        XCTAssertNotEqual((access.value as? String) == "1", startedOn)
        access.tap()
        waitForSave(in: app, previous: firstSave)
        XCTAssertEqual((access.value as? String) == "1", startedOn)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        for _ in 0..<3 { app.swipeUp() }
        tap(id: "openAdvanced", in: app)
        XCTAssertTrue(app.staticTexts["lastError"].waitForExistence(timeout: 10))
        let selfTest = app.segmentedControls.buttons["Self-test"]
        XCTAssertTrue(selfTest.waitForExistence(timeout: 10))
        selfTest.tap()
        let writes = app.switches["includeWriteTests"]
        XCTAssertTrue(writes.waitForExistence(timeout: 10))
        if (writes.value as? String) != "1" {
            writes.tap()
        }
        tap(id: "runAllTests", in: app)
        let deadline = Date().addingTimeInterval(900)
        var sawRunning = false
        while Date() < deadline {
            let button = app.descendants(matching: .any)["runAllTests"]
            if button.label == "Running" { sawRunning = true }
            if sawRunning && button.label == "Run all tests" { break }
            sleep(2)
        }
        let finished = app.descendants(matching: .any)["runAllTests"]
        XCTAssertEqual(finished.label, "Run all tests", "self-test did not finish")
        for _ in 0..<6 { app.swipeUp() }
        let failures = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'FAIL'"))
        if failures.count > 0 {
            let lines = failures.allElementsBoundByIndex.map(\.label).joined(separator: "\n")
            XCTFail("self-test failed:\n\(lines)")
        }
        capture("self-test", app)

        tap(id: "simulateOffline", in: app)
        XCTAssertTrue(app.staticTexts["offlineBanner"].waitForExistence(timeout: 5))
        capture("offline", app)
        tap(id: "simulateOnline", in: app)
        let banner = app.staticTexts["offlineBanner"]
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: banner)
        wait(for: [gone], timeout: 5)
    }

    private func waitForSave(in app: XCUIApplication, previous: String = "") -> String {
        tap(id: "saveGeneral", in: app)
        let notice = app.descendants(matching: .any)["saveNotice"]
        let changed = expectation(
            for: NSPredicate(format: "label != %@ AND label BEGINSWITH 'Saved'", previous),
            evaluatedWith: notice
        )
        wait(for: [changed], timeout: 30)
        return notice.label
    }

    private func tap(id: String, in app: XCUIApplication) {
        let matches = app.descendants(matching: .any).matching(identifier: id)
        XCTAssertTrue(matches.firstMatch.waitForExistence(timeout: 20), "missing \(id)")
        let visible = matches.allElementsBoundByIndex.reversed().first { $0.isHittable }
        let control = visible ?? matches.firstMatch
        if !control.isHittable {
            app.swipeUp()
        }
        control.tap()
    }

    private func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    private func openScene(_ title: String, in app: XCUIApplication) {
        let scene = element("scene-\(title)", in: app)
        XCTAssertTrue(scene.waitForExistence(timeout: 30), "missing scene \(title)")
        scene.tap()
        let edit = app.descendants(matching: .any)["editScene"]
        let editLabel = app.buttons["Edit"]
        let opened = edit.waitForExistence(timeout: 20) || editLabel.waitForExistence(timeout: 5)
        let labels = app.buttons.allElementsBoundByIndex.prefix(12).map(\.label).joined(separator: " | ")
        XCTAssertTrue(opened, "Edit did not appear for \(title). Buttons: \(labels)")
    }

    private func back(in app: XCUIApplication) {
        app.navigationBars.buttons.element(boundBy: 0).tap()
    }

    private func replaceTitle(_ title: String, in app: XCUIApplication) {
        tap(id: "editScene", in: app)
        let field = element("sceneTitle", in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        let existing = (field.value as? String) ?? ""
        if !existing.isEmpty && existing != "Title" && existing != title {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count))
        }
        if (field.value as? String) != title {
            field.typeText(title)
        }
        tap(id: "saveScene", in: app)
    }

    private func capture(_ name: String, _ app: XCUIApplication) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let directory = ProcessInfo.processInfo.environment["STASH_UI_ARTIFACTS"], !directory.isEmpty else { return }
        let url = URL(fileURLWithPath: directory).appendingPathComponent("\(name).png")
        try? FileManager.default.createDirectory(at: URL(fileURLWithPath: directory), withIntermediateDirectories: true)
        try? screenshot.pngRepresentation.write(to: url)
    }
}
