import XCTest

/// Four-eyes approvals with a seeded server (no network): a teammate's request waits for this account, which
/// approves it; the log shows both sides; the rules open in the editor.
final class FourEyesUITests: XCTestCase {
    func testApproveARequest() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1", "DECKHAND_SEED_NOCARD": "1",
            "DECKHAND_SEED_HOST": "server.invalid", "DECKHAND_SEED_USER": "me", "DECKHAND_SEED_PASSWORD": "stand-in",
            "DECKHAND_SEED_NAME": "shop", "DECKHAND_SEED_RUN": "server|", "DECKHAND_SEED_SCREEN": "fourEyes", "DECKHAND_SEED_FOUREYES": "1",
        ]
        app.launch()
        let approve = app.buttons["fourEyes.approve"]
        XCTAssertTrue(approve.waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["docker compose -f /srv/shop/compose.yaml down"].exists)
        attach(app, "foureyes-waiting")
        approve.tap()
        XCTAssertTrue(app.staticTexts["Nothing is waiting for you."].waitForExistence(timeout: 10))
        app.swipeUp()
        XCTAssertTrue(app.staticTexts["me approved"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["anna approved"].exists, "the earlier request shows both sides")
        attach(app, "foureyes-log")

        app.swipeDown(); app.swipeDown()
        let edit = app.buttons["fourEyes.edit"]
        if !edit.exists { app.swipeUp() }
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
        XCTAssertTrue(app.switches["fourEyes.approver.anna"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.switches["fourEyes.approver.anna"].value as? String, "1")
        attach(app, "foureyes-editor")
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
}
