import XCTest

/// Runbooks: write one, and run one against a real server (TEST_RUNNER_RUNBOOK_HOST/PORT/USER/PASSWORD; skipped
/// without): a value is asked for, a step that asks first waits for the tap, a failed check stops the rest.
final class RunbookUITests: XCTestCase {
    private func launch(_ extra: [String: String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1", "DECKHAND_SEED_NOCARD": "1",
        ].merging(extra) { $1 }
        app.launch()
        let row = app.buttons["home.runbooks"]
        var t = 0
        while !row.waitForExistence(timeout: t == 0 ? 20 : 2) && t < 6 { app.swipeUp(); t += 1 }
        row.tap()
        return app
    }

    func testWriteARunbook() {
        let app = launch(["DECKHAND_SEED_HOST": "server.invalid", "DECKHAND_SEED_USER": "deploy", "DECKHAND_SEED_PASSWORD": "stand-in",
                          "DECKHAND_SEED_NAME": "web-1"])
        app.buttons["runbook.new"].tap()
        let title = app.textFields["runbook.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        title.tap(); title.typeText("Rotate logs")
        let command = app.textViews["runbook.step.command"].exists ? app.textViews["runbook.step.command"] : app.textFields["runbook.step.command"]
        command.tap(); command.typeText("sudo logrotate -f /etc/logrotate.conf")
        app.buttons["runbook.save"].tap()
        let saved = app.buttons["runbook.Rotate logs"]
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        saved.tap()
        XCTAssertTrue(app.staticTexts["sudo logrotate -f /etc/logrotate.conf"].waitForExistence(timeout: 10))
        attach(app, "runbook-detail")
    }

    func testRunStepByStep() throws {
        let env = ProcessInfo.processInfo.environment
        guard let host = env["RUNBOOK_HOST"], let password = env["RUNBOOK_PASSWORD"] else { throw XCTSkip("needs RUNBOOK_HOST/RUNBOOK_PASSWORD") }
        let app = launch(["DECKHAND_SEED_HOST": host, "DECKHAND_SEED_PORT": env["RUNBOOK_PORT"] ?? "22",
                          "DECKHAND_SEED_USER": env["RUNBOOK_USER"] ?? "demo", "DECKHAND_SEED_PASSWORD": password,
                          "DECKHAND_SEED_NAME": "web-1", "DECKHAND_SEED_RUNBOOKS": "1"])
        app.buttons["runbook.Check a release"].tap()
        app.buttons["runbook.run"].tap()
        let version = app.textFields["runbook.value.version"]
        XCTAssertTrue(version.waitForExistence(timeout: 10))
        version.tap()
        version.press(forDuration: 1.0)
        if app.menuItems["Select All"].waitForExistence(timeout: 2) { app.menuItems["Select All"].tap() }
        version.typeText(XCUIKeyboardKey.delete.rawValue + "2.5")
        attach(app, "runbook-setup")
        app.buttons["runbook.start"].tap()

        let gate = app.buttons["runbook.gate.run"]
        XCTAssertTrue(gate.waitForExistence(timeout: 60), "the second step asks first")
        XCTAssertTrue(app.staticTexts["released 2.5"].exists)
        gate.tap()
        let failed = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'The check failed'")).firstMatch
        XCTAssertTrue(failed.waitForExistence(timeout: 60))
        XCTAssertTrue(app.staticTexts["second step"].exists)
        XCTAssertFalse(app.staticTexts["never"].exists, "steps after a failed check don't run")
        XCTAssertTrue(app.buttons["runbook.again"].waitForExistence(timeout: 10))
        attach(app, "runbook-result")
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
}
