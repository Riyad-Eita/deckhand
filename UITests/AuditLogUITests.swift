import XCTest

/// The team audit log with seeded entries (no network): everyone's actions by day, filtered to one person.
final class AuditLogUITests: XCTestCase {
    func testFilterByPerson() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1", "DECKHAND_SEED_NOCARD": "1",
            "DECKHAND_SEED_HOST": "server.invalid", "DECKHAND_SEED_USER": "me", "DECKHAND_SEED_PASSWORD": "stand-in",
            "DECKHAND_SEED_NAME": "shop", "DECKHAND_SEED_RUN": "server|", "DECKHAND_SEED_SCREEN": "audit", "DECKHAND_SEED_AUDIT": "1",
        ]
        app.launch()
        XCTAssertTrue(app.staticTexts["systemctl reload nginx"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["npm run migrate"].exists)
        attach(app, "audit-everyone")
        app.buttons["audit.person"].tap()
        app.buttons["ben"].tap()
        XCTAssertTrue(app.staticTexts["npm run migrate"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["systemctl reload nginx"].exists, "only ben's actions")
        attach(app, "audit-ben")
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
}
