import XCTest

/// Uptime → Status page (seeded, no server): choose checks, publish on a port, post an update and resolve it.
final class StatusPageUITests: XCTestCase {
    func testPublishAndPostAnUpdate() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1", "DECKHAND_SEED_NOCARD": "1",
            "DECKHAND_SEED_HOST": "server.invalid", "DECKHAND_SEED_USER": "deploy", "DECKHAND_SEED_PASSWORD": "stand-in",
            "DECKHAND_SEED_NAME": "web-1", "DECKHAND_SEED_RUN": "server|", "DECKHAND_SEED_UPTIME": "1", "DECKHAND_SEED_SCREEN": "uptime",
        ]
        app.launch()
        let link = app.buttons["uptime.statusPage"]
        var tries = 0
        while !(link.waitForExistence(timeout: tries == 0 ? 30 : 2) && link.isHittable) && tries < 6 { app.swipeUp(); tries += 1 }
        link.tap()
        let title = app.textFields["status.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.value as? String, "web-1 status")
        app.switches["status.check.Database"].tap()   // leave the database off the page
        attach(app, "status-setup")
        let save = app.buttons["status.save"]
        while !save.isHittable && tries < 12 { app.swipeUp(); tries += 1 }
        save.tap()
        XCTAssertTrue(app.buttons["status.open"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'server.invalid:8090'")).firstMatch.exists)

        let add = app.buttons["status.addNote"]
        while !add.isHittable && tries < 18 { app.swipeUp(); tries += 1 }
        add.tap()
        let noteTitle = app.textFields["note.title"]
        XCTAssertTrue(noteTitle.waitForExistence(timeout: 10))
        noteTitle.tap(); noteTitle.typeText("Queue worker restarted")
        app.buttons["note.post"].tap()
        XCTAssertTrue(app.staticTexts["Queue worker restarted"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Investigating"].exists)
        attach(app, "status-live")
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
}
