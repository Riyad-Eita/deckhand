import XCTest

/// A server where Gemini CLI is signed in offers it as a fourth way to start a task, with its own mark and wording.
final class GeminiEngineUITests: XCTestCase {
    func testGeminiShowsOnceSignedIn() throws {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1", "DECKHAND_SEED_NOCARD": "1",
            "DECKHAND_SEED_HOST": "server.invalid", "DECKHAND_SEED_USER": "deploy", "DECKHAND_SEED_PASSWORD": "stand-in",
            "DECKHAND_SEED_NAME": "web-1", "DECKHAND_SEED_SIGNEDIN": "claudeCode,codex,gemini",
        ]
        app.launch()
        let server = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'web-1'")).firstMatch
        XCTAssertTrue(server.waitForExistence(timeout: 20))
        server.tap()
        let gemini = app.buttons["engine.gemini"]
        XCTAssertTrue(gemini.waitForExistence(timeout: 15))
        XCTAssertTrue(gemini.label.contains("Gemini CLI"), gemini.label)
        XCTAssertTrue(app.buttons["engine.claudeCode"].exists && app.buttons["engine.codex"].exists && app.buttons["engine.ownKey"].exists)
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = "engines"; a.lifetime = .keepAlways; add(a)

        app.terminate()
        app.launchEnvironment["DECKHAND_SEED_SIGNEDIN"] = "claudeCode,codex"
        app.launchEnvironment["DECKHAND_RESET"] = "0"
        app.launch()
        if !app.buttons["engine.claudeCode"].waitForExistence(timeout: 10) {
            let again = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'web-1'")).firstMatch
            XCTAssertTrue(again.waitForExistence(timeout: 20))
            again.tap()
        }
        XCTAssertTrue(app.buttons["engine.claudeCode"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["engine.gemini"].exists, "not signed in: not offered")
    }
}
