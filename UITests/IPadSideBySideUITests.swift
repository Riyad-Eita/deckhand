import XCTest

/// iPad: the server's terminal opens next to the chat and closes again (button and ⌘J).
final class IPadSideBySideUITests: XCTestCase {
    func testTerminalBesideTheChat() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad only") }
        let app = XCUIApplication()
        app.launchEnvironment = [
            "DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1",
            "DECKHAND_SEED_HOST": "server.invalid", "DECKHAND_SEED_USER": "me", "DECKHAND_SEED_PASSWORD": "stand-in",
            "DECKHAND_SEED_NAME": "web-1", "DECKHAND_SEED_APIKEY": "stand-in-key", "DECKHAND_SEED_A2UI": "1",
        ]
        app.launch()
        let toggle = app.buttons["chat.toggleTerminal"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 30))
        if app.descendants(matching: .any)["chat.sideTerminal"].exists { toggle.tap() }   // remembered from an earlier run
        toggle.tap()
        XCTAssertTrue(app.descendants(matching: .any)["chat.sideTerminal"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["a2ui.surface.attention-1"].exists, "the chat stays")
        let s = XCTAttachment(screenshot: app.screenshot()); s.name = "side-by-side"; s.lifetime = .keepAlways; add(s)
        app.typeKey("j", modifierFlags: .command)
        XCTAssertTrue(app.descendants(matching: .any)["chat.sideTerminal"].waitForNonExistence(timeout: 5))
    }
}
