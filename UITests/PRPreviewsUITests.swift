import XCTest

/// Pull request previews with a seeded server (no network): live, building and waiting previews, a preview's
/// detail with both ways to open it and its build log, and adding a repository.
final class PRPreviewsUITests: XCTestCase {
    func testPreviews() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1", "DECKHAND_SEED_NOCARD": "1",
            "DECKHAND_SEED_HOST": "server.invalid", "DECKHAND_SEED_USER": "me", "DECKHAND_SEED_PASSWORD": "stand-in",
            "DECKHAND_SEED_NAME": "shop", "DECKHAND_SEED_RUN": "server|", "DECKHAND_SEED_SCREEN": "previews", "DECKHAND_SEED_PREVIEWS": "1",
        ]
        app.launch()
        let live = app.buttons["preview.42"]
        XCTAssertTrue(live.waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["preview.44"].exists && app.buttons["preview.39"].exists)
        XCTAssertTrue(app.staticTexts["Live"].exists && app.staticTexts["Building"].exists && app.staticTexts["Waiting"].exists)
        attach(app, "previews-list")

        live.tap()
        XCTAssertTrue(app.buttons["preview.openLink"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["preview.openTunnel"].exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'docker build -q'")).firstMatch.waitForExistence(timeout: 10))
        attach(app, "previews-detail")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        app.buttons["previews.add"].tap()
        let repo = app.textFields["previews.repo"]
        XCTAssertTrue(repo.waitForExistence(timeout: 10))
        repo.tap(); repo.typeText("acme/docs")
        attach(app, "previews-add")
        app.buttons["previews.save"].tap()
        XCTAssertTrue(repo.waitForNonExistence(timeout: 10), "the sheet closes once it's on")
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
}
