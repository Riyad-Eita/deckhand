import XCTest

/// A server where OpenCode is signed in offers it as a way to start a task, after Claude Code, Codex and Gemini CLI.
final class OpenCodeEngineUITests: XCTestCase {
    func testOpenCodeShowsOnceSignedIn() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1", "DECKHAND_SEED_NOCARD": "1",
            "DECKHAND_SEED_HOST": "server.invalid", "DECKHAND_SEED_USER": "deploy", "DECKHAND_SEED_PASSWORD": "stand-in",
            "DECKHAND_SEED_NAME": "web-1", "DECKHAND_SEED_SIGNEDIN": "claudeCode,codex,opencode,antigravity,aider",
        ]
        app.launch()
        let server = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'web-1'")).firstMatch
        XCTAssertTrue(server.waitForExistence(timeout: 30))
        server.tap()
        let oc = app.buttons["engine.opencode"]
        XCTAssertTrue(app.buttons["engine.antigravity"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["engine.aider"].exists)
        XCTAssertTrue(oc.waitForExistence(timeout: 15))
        XCTAssertTrue(oc.label.contains("OpenCode"), oc.label)
        XCTAssertFalse(app.buttons["engine.gemini"].exists, "Gemini CLI isn't signed in here")
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = "opencode-engine"; a.lifetime = .keepAlways; add(a)
    }
}
