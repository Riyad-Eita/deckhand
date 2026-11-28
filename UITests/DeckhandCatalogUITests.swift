import XCTest

/// Deckhand's own A2UI components (metric tiles, service rows, a log excerpt, a port list) render in the chat.
final class DeckhandCatalogUITests: XCTestCase {
    func testServerComponents() throws {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1",
            "DECKHAND_SEED_HOST": "server.invalid", "DECKHAND_SEED_USER": "me", "DECKHAND_SEED_PASSWORD": "stand-in",
            "DECKHAND_SEED_NAME": "web-1", "DECKHAND_SEED_APIKEY": "stand-in-key", "DECKHAND_SEED_A2UI": "deckhand",
        ]
        app.launch()
        let surface = app.descendants(matching: .any)["a2ui.surface.status-1"].firstMatch
        if !surface.waitForExistence(timeout: 15) {
            // The very first launch after an install can land on the home screen: open the task by hand.
            app.staticTexts["web-1"].firstMatch.tap()
            let task = app.staticTexts["What needs attention?"].firstMatch
            if task.waitForExistence(timeout: 10) { task.tap() }
        }
        XCTAssertTrue(surface.waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Disk /var'")).firstMatch.exists || app.otherElements.containing(NSPredicate(format: "label CONTAINS 'Disk /var'")).firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any).containing(NSPredicate(format: "label CONTAINS 'nginx, failed'")).firstMatch.exists)
        let s = XCTAttachment(screenshot: app.screenshot()); s.name = "catalog"; s.lifetime = .keepAlways; add(s)
        app.swipeUp(); app.swipeUp()
        XCTAssertTrue(app.descendants(matching: .any).containing(NSPredicate(format: "label CONTAINS '5432'")).firstMatch.waitForExistence(timeout: 5), "the port list shows its ports")
        let s2 = XCTAttachment(screenshot: app.screenshot()); s2.name = "catalog-2"; s2.lifetime = .keepAlways; add(s2)
    }
}
