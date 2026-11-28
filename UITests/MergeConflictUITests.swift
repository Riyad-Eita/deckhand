import XCTest

/// A conflicted file (seeded): both sides per conflict, a pick per conflict and a suggestion from the model (canned),
/// then saving is possible.
final class MergeConflictUITests: XCTestCase {
    func testPickPerConflict() throws {
        let file = "let a = 1|<<<<<<< HEAD|let timeout = 30|=======|let timeout = 60|let retries = 3|>>>>>>> feature/retry|print(a)|<<<<<<< HEAD|log(\"ours\")|=======|log(\"theirs\")|>>>>>>> feature/retry|"
        let app = XCUIApplication()
        app.launchEnvironment = [
            "DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1",
            "DECKHAND_SEED_HOST": "server.invalid", "DECKHAND_SEED_USER": "me", "DECKHAND_SEED_PASSWORD": "stand-in",
            "DECKHAND_SEED_NAME": "sandbox", "DECKHAND_SEED_SCREEN": "conflict", "DECKHAND_SEED_CONFLICT": file,
            "DECKHAND_SEED_EXPLAIN": "let timeout = 60\nlet retries = 3",
        ]
        app.launch()
        let server = app.staticTexts["sandbox"]
        XCTAssertTrue(server.waitForExistence(timeout: 20))
        server.tap()
        let save = app.buttons["conflict.save"]
        if !save.waitForExistence(timeout: 10) { app.buttons["Server"].firstMatch.tap() }
        XCTAssertTrue(save.waitForExistence(timeout: 15))
        XCTAssertFalse(save.isEnabled)
        app.buttons["conflict.suggest.0"].tap()
        XCTAssertTrue(app.staticTexts["Suggested"].waitForExistence(timeout: 10))
        app.buttons["Both"].firstMatch.tap()   // first "Both" belongs to conflict 1; scroll to conflict 2
        app.swipeUp()
        let both = app.buttons.matching(identifier: "Both").element(boundBy: 1)
        if both.exists { both.tap() }
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "conflict"; shot.lifetime = .keepAlways; add(shot)
        XCTAssertTrue(save.isEnabled)
    }
}
