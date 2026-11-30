import XCTest

/// Settings → Files app. The screen with a seeded server (no network), and against a real server
/// (TEST_RUNNER_FILES_HOST/PORT/USER/PASSWORD; skipped without): turn the server on, then browse it in Apple's Files app.
final class FilesAppUITests: XCTestCase {
    private func launch(_ extra: [String: String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1", "DECKHAND_SEED_NOCARD": "1",
            "DECKHAND_SEED_SCREEN": "filesApp",
        ].merging(extra) { $1 }
        app.launch()
        return app
    }

    func testScreen() {
        let app = launch(["DECKHAND_SEED_HOST": "server.invalid", "DECKHAND_SEED_USER": "me", "DECKHAND_SEED_PASSWORD": "stand-in",
                          "DECKHAND_SEED_NAME": "shop"])
        let toggle = app.switches["filesApp.shop"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 30))
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Locations in the Files app'")).firstMatch.exists)
        attach(app, "files-app-settings")
    }

    func testBrowseInFilesApp() throws {
        let env = ProcessInfo.processInfo.environment
        guard let host = env["FILES_HOST"], let password = env["FILES_PASSWORD"] else { throw XCTSkip("needs FILES_HOST/FILES_PASSWORD") }
        let app = launch(["DECKHAND_SEED_HOST": host, "DECKHAND_SEED_PORT": env["FILES_PORT"] ?? "22",
                          "DECKHAND_SEED_USER": env["FILES_USER"] ?? "demo", "DECKHAND_SEED_PASSWORD": password,
                          "DECKHAND_SEED_NAME": "web-1"])
        let toggle = app.switches["filesApp.web-1"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 30))
        if toggle.value as? String != "1" { toggle.switches.firstMatch.tap() }
        XCTAssertTrue(NSPredicate(format: "value == '1' AND isEnabled == true").evaluate(with: toggle) || waitFor(toggle, "value == '1' AND isEnabled == true", 40))

        let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")
        files.launch()
        let browse = files.tabBars.buttons["Browse"]
        if browse.waitForExistence(timeout: 10) { browse.tap(); browse.tap() }
        // One shared server is listed under the app's name, several under their own names.
        let location = files.staticTexts.matching(NSPredicate(format: "label IN {'web-1', 'Deckhand'}")).firstMatch
        XCTAssertTrue(location.waitForExistence(timeout: 20), "the server is listed under Locations")
        location.tap()
        // The first time, the Files app asks to turn the provider on.
        let turnOn = files.buttons["Turn On"]
        if turnOn.waitForExistence(timeout: 5) {
            turnOn.tap()
            if location.waitForExistence(timeout: 3), location.isHittable { location.tap() }
        }
        XCTAssertFalse(files.alerts.firstMatch.waitForExistence(timeout: 3), "no error alert")
        // Inside the server's home folder: the Locations list is gone and entries are shown.
        XCTAssertTrue(waitFor(files.staticTexts["Locations"], "exists == false", 20), "opened the location")
        let entry = files.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'DOC.' OR elementType == %d", XCUIElement.ElementType.cell.rawValue)).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 30), "the home folder lists")
        sleep(2)
        attach(files, "files-app-browse")

        // Turn it off again: the location disappears.
        app.activate()
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        toggle.switches.firstMatch.tap()
        XCTAssertTrue(waitFor(toggle, "value == '0' AND isEnabled == true", 20))
    }

    private func waitFor(_ element: XCUIElement, _ format: String, _ timeout: TimeInterval) -> Bool {
        let e = expectation(for: NSPredicate(format: format), evaluatedWith: element)
        return XCTWaiter().wait(for: [e], timeout: timeout) == .completed
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
}
