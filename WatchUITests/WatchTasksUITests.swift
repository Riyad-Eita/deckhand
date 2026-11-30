import XCTest

/// The watch app with seeded tasks (DECKHAND_SEED_WATCH=1, no iPhone): the request waiting for you comes first and
/// can be allowed; a risky one offers only Deny.
final class WatchTasksUITests: XCTestCase {
    func testAllowAndRiskyDenyOnly() {
        let app = XCUIApplication()
        app.launchEnvironment["DECKHAND_SEED_WATCH"] = "1"
        app.launch()

        let first = app.descendants(matching: .any)["watch.task.Fix the 502 on the shop"]
        XCTAssertTrue(first.waitForExistence(timeout: 20))
        attach(app, "watch-tasks")
        let allow = first.buttons["watch.allow"]
        XCTAssertTrue(allow.exists)
        allow.tap()
        XCTAssertTrue(first.staticTexts["Working…"].waitForExistence(timeout: 5), "allowed: the task runs on")
        XCTAssertFalse(first.buttons["watch.allow"].exists)

        let risky = app.descendants(matching: .any)["watch.task.Clean up old releases"]
        XCTAssertTrue(risky.waitForExistence(timeout: 5))
        XCTAssertTrue(risky.staticTexts["Check this one on your iPhone"].exists)
        XCTAssertFalse(risky.buttons["watch.allow"].exists, "risky calls can't be allowed on the watch")
        XCTAssertTrue(risky.buttons["watch.deny"].exists)
        // Bring the risky request into view with the Digital Crown.
        XCUIDevice.shared.rotateDigitalCrown(delta: 0.35)
        attach(app, "watch-risky")
    }

    /// With a paired iPhone simulator running the app with DECKHAND_SEED_WATCHBRIDGE=1 (TEST_RUNNER_WATCH_E2E=1;
    /// skipped without): the task arrives from the iPhone, and Allow goes back to it (it writes tmp/watch-answer.txt).
    func testAllowReachesIPhone() throws {
        guard ProcessInfo.processInfo.environment["WATCH_E2E"] == "1" else { throw XCTSkip("needs WATCH_E2E and a paired iPhone") }
        let app = XCUIApplication()
        app.launch()
        let task = app.descendants(matching: .any)["watch.task.Fix the 502 on the shop"]
        XCTAssertTrue(task.waitForExistence(timeout: 30), "the iPhone's task arrived")
        task.buttons["watch.allow"].tap()
        XCTAssertTrue(task.staticTexts["Working…"].waitForExistence(timeout: 15), "the iPhone took the answer")
        attach(app, "watch-e2e")
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
}
