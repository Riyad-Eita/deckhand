import XCTest

/// `deckhand://agents` (the In-App Event's deep link) opens the last used server on its agent picker.
final class AgentsLinkUITests: XCTestCase {
    func testAgentsLinkOpensThePicker() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1", "DECKHAND_SEED_NOCARD": "1",
            "DECKHAND_SEED_HOST": "server.invalid", "DECKHAND_SEED_USER": "deploy", "DECKHAND_SEED_PASSWORD": "stand-in",
            "DECKHAND_SEED_NAME": "web-1", "DECKHAND_SEED_SIGNEDIN": "claudeCode,codex",
            "DECKHAND_SEED_OPEN_URL": "deckhand://agents",
        ]
        app.launch()
        XCTAssertTrue(app.buttons["engine.claudeCode"].waitForExistence(timeout: 30), "the agent picker didn't open")
        XCTAssertTrue(app.buttons["engine.codex"].exists)
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = "agents-link"; a.lifetime = .keepAlways; add(a)
    }

    func testAgentsLinkWithoutServersStaysHome() {
        let app = XCUIApplication()
        app.launchEnvironment = ["DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_OPEN_URL": "deckhand://agents"]
        app.launchArguments = ["-onboarding.done", "YES"]
        app.launch()
        sleep(4)
        XCTAssertFalse(app.buttons["engine.claudeCode"].exists)
        XCTAssertEqual(app.state, .runningForeground)
    }
}
