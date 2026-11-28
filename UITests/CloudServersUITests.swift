import XCTest

/// Cloud servers with a demo Hetzner account (DECKHAND_SEED_CLOUD=1, no network): list, the new-server form with
/// regions and prices, changing a plan, and deleting only after typing the name.
final class CloudServersUITests: XCTestCase {
    func shot(_ app: XCUIApplication, _ name: String) {
        let s = XCTAttachment(screenshot: app.screenshot()); s.name = name; s.lifetime = .keepAlways; add(s)
    }

    func open(_ style: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DECKHAND_RESET"] = "1"
        app.launchEnvironment["DECKHAND_SEED_EXTRA"] = "web-1|example.com|me"
        app.launchEnvironment["DECKHAND_SEED_CLOUD"] = "1"
        app.launchEnvironment["DECKHAND_APPEARANCE"] = style
        app.launch()
        let row = app.buttons["home.cloud"]
        var t = 0
        while !row.waitForExistence(timeout: t == 0 ? 20 : 2) && t < 5 { app.swipeUp(); t += 1 }
        row.tap()
        let hetzner = app.buttons["cloud.provider.hetzner"]
        XCTAssertTrue(hetzner.waitForExistence(timeout: 10))
        shot(app, "providers-\(style)")
        hetzner.tap()
        XCTAssertTrue(app.buttons["cloud.server.shop"].waitForExistence(timeout: 15))
        return app
    }

    func testListAndCreateForm() throws {
        for style in ["light", "dark"] {
            let app = open(style)
            XCTAssertTrue(app.buttons["cloud.server.staging"].exists)
            XCTAssertTrue(app.buttons["cloud.server.shop"].label.contains("192.0.2.10"), app.buttons["cloud.server.shop"].label)
            shot(app, "servers-\(style)")
            app.buttons["cloud.create"].tap()
            let create = app.buttons["cloud.createButton"]
            XCTAssertTrue(create.waitForExistence(timeout: 15))
            XCTAssertTrue(create.label.contains("4.51"), create.label)   // cheapest plan in Falkenstein, gross price
            XCTAssertTrue(app.descendants(matching: .any).containing(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "Ubuntu 24.04", "Ubuntu 24.04")).firstMatch.exists)
            shot(app, "create-\(style)")
            let name = app.textFields["cloud.name"]
            name.tap()
            name.typeText("_bad")
            XCTAssertTrue(app.staticTexts["Use letters, digits and dashes."].waitForExistence(timeout: 5))
            XCTAssertFalse(create.isEnabled)
            app.terminate()
        }
    }

    func testDeleteNeedsTheName() throws {
        let app = open("light")
        app.buttons["cloud.server.staging"].tap()
        let delete = app.buttons["cloud.delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 10))
        delete.tap()
        let confirm = app.buttons["cloud.deleteConfirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        XCTAssertFalse(confirm.isEnabled)
        let field = app.textFields["cloud.deleteName"]
        field.tap()
        field.typeText("stagin")
        XCTAssertFalse(confirm.isEnabled)
        field.typeText("g")
        XCTAssertTrue(confirm.isEnabled)
        shot(app, "delete")
        confirm.tap()
        // Back on the list after the (demo) delete.
        XCTAssertTrue(app.buttons["cloud.server.shop"].waitForExistence(timeout: 15))
    }

    func testChangePlan() throws {
        let app = open("light")
        app.buttons["cloud.server.shop"].tap()
        let change = app.buttons["Change plan"]
        XCTAssertTrue(change.waitForExistence(timeout: 10))
        change.tap()
        let bigger = app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'cx42'")).firstMatch
        XCTAssertTrue(bigger.waitForExistence(timeout: 15))
        bigger.tap()
        app.navigationBars.buttons["Change"].tap()
        XCTAssertTrue(app.staticTexts["The plan is now cx42."].waitForExistence(timeout: 30))
        shot(app, "resized")
    }
}
