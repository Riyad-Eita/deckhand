import XCTest

/// Uptime with services and ports (seeded, no server): every kind shows its own state, and a service check is added
/// from the form.
final class HealthChecksUITests: XCTestCase {
    func testServiceAndPortChecks() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1", "DECKHAND_SEED_NOCARD": "1",
            "DECKHAND_SEED_HOST": "server.invalid", "DECKHAND_SEED_USER": "deploy", "DECKHAND_SEED_PASSWORD": "stand-in",
            "DECKHAND_SEED_NAME": "web-1", "DECKHAND_SEED_RUN": "server|", "DECKHAND_SEED_UPTIME": "1", "DECKHAND_SEED_SCREEN": "uptime",
        ]
        app.launch()
        XCTAssertTrue(app.staticTexts["Queue worker"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["Not active"].exists)
        XCTAssertTrue(app.staticTexts["Open"].exists)
        XCTAssertTrue(app.buttons["Investigate with an agent"].exists)
        attach(app, "health-checks")

        app.buttons["uptime.add"].tap()
        let kind = app.segmentedControls["check.kind"]
        XCTAssertTrue(kind.waitForExistence(timeout: 10))
        kind.buttons["Service"].tap()
        XCTAssertFalse(app.textFields["Expected status"].exists)
        let target = app.textFields["check.url"]
        target.tap(); target.typeText("postgresql.service")
        attach(app, "health-add-service")
        app.buttons["check.save"].tap()
        XCTAssertTrue(app.staticTexts["postgresql.service"].waitForExistence(timeout: 10))
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
}
