import XCTest

/// Docker → container → Rehearse a change, with a seeded Docker host (no network): the change runs on the twin,
/// the checks pass, and only then can it be applied to the real container.
final class TwinUITests: XCTestCase {
    func testRehearseThenApply() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1", "DECKHAND_SEED_NOCARD": "1",
            "DECKHAND_SEED_HOST": "server.invalid", "DECKHAND_SEED_USER": "me", "DECKHAND_SEED_PASSWORD": "stand-in",
            "DECKHAND_SEED_NAME": "shop", "DECKHAND_SEED_RUN": "server|", "DECKHAND_SEED_SCREEN": "twin", "DECKHAND_SEED_TWIN": "1",
        ]
        app.launch()
        let rehearse = app.buttons["twin.rehearse"]
        XCTAssertTrue(rehearse.waitForExistence(timeout: 30))
        attach(app, "twin-setup")
        rehearse.tap()
        XCTAssertTrue(app.staticTexts["Result"].waitForExistence(timeout: 20))
        app.swipeUp()
        let verdict = app.descendants(matching: .any).matching(identifier: "twin.verdict").firstMatch
        XCTAssertTrue(verdict.waitForExistence(timeout: 5))
        XCTAssertTrue(verdict.label.contains("worked"), verdict.label)
        attach(app, "twin-result")
        let apply = app.buttons["twin.apply"]
        XCTAssertTrue(apply.waitForExistence(timeout: 5))
        XCTAssertTrue(apply.isEnabled)
        apply.tap()
        let confirm = app.buttons.matching(NSPredicate(format: "label == 'Apply to the real service' AND identifier != 'twin.apply'")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Applied.'")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(apply.isEnabled, "applied once")
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
}
