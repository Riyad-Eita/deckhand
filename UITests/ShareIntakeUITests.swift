import XCTest

/// Something shared to Deckhand (as the share extension leaves it in the app group) becomes a task on the chosen
/// server that starts with the text and the picture.
final class ShareIntakeUITests: XCTestCase {
    func testSharedTextStartsATask() throws {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1",
            "DECKHAND_SEED_HOST": "server.invalid", "DECKHAND_SEED_USER": "me", "DECKHAND_SEED_PASSWORD": "stand-in",
            "DECKHAND_SEED_NAME": "web-1", "DECKHAND_SEED_APIKEY": "stand-in-key",
            "DECKHAND_SEED_SHARE": "Why does https://example.com/status return 502?",
        ]
        app.launch()
        XCTAssertTrue(app.staticTexts["Why does https://example.com/status return 502?"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.descendants(matching: .any)["chat.sentImages"].exists)
        let s = XCTAttachment(screenshot: app.screenshot()); s.name = "shared"; s.lifetime = .keepAlways; add(s)
    }
}
