import XCTest

/// Pick a server from the catalog, test it, save it.
final class ConnectionCatalogUITests: XCTestCase {
    func testAddFromCatalog() throws {
        let app = XCUIApplication()
        app.launchEnvironment["DECKHAND_RESET"] = "1"
        app.launchEnvironment["DECKHAND_SEED_SCREEN"] = "connections"
        app.launch()
        let preset = app.buttons["preset.cfdocs"]
        var t = 0
        while !preset.exists && t < 8 { app.swipeUp(); t += 1 }
        XCTAssertTrue(preset.waitForExistence(timeout: 20))
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = "catalog"; a.lifetime = .keepAlways; add(a)
        preset.tap()
        XCTAssertTrue(app.staticTexts["Searches Cloudflare's documentation. No account needed."].waitForExistence(timeout: 10))
        app.buttons["Test Connection"].tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "tool")).firstMatch.waitForExistence(timeout: 60))
        let b = XCTAttachment(screenshot: app.screenshot()); b.name = "tested"; b.lifetime = .keepAlways; add(b)
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["Cloudflare Docs"].waitForExistence(timeout: 10))
    }

    /// Platforms whose MCP servers sign in with OAuth: the address is filled in and Sign in is offered.
    func testPlatformSignInPresets() throws {
        let app = XCUIApplication()
        app.launchEnvironment["DECKHAND_RESET"] = "1"
        app.launchEnvironment["DECKHAND_SEED_SCREEN"] = "connections"
        app.launch()
        for id in ["gitlab", "vercel", "cfobservability"] {
            let preset = app.buttons["preset.\(id)"]
            var t = 0
            while !preset.exists && t < 8 { app.swipeUp(); t += 1 }
            XCTAssertTrue(preset.waitForExistence(timeout: 20), id)
            if id == "gitlab" { let a = XCTAttachment(screenshot: app.screenshot()); a.name = "catalog-platforms"; a.lifetime = .keepAlways; add(a) }
            preset.tap()
            let signIn = app.buttons["connection.signIn"]
            XCTAssertTrue(signIn.waitForExistence(timeout: 10), id)
            XCTAssertTrue(signIn.isEnabled, id)
            if id == "gitlab" {
                XCTAssertTrue(app.textFields.matching(NSPredicate(format: "value == 'https://gitlab.com/api/v4/mcp'")).firstMatch.exists)
                let b = XCTAttachment(screenshot: app.screenshot()); b.name = "gitlab"; b.lifetime = .keepAlways; add(b)
            }
            app.buttons["Cancel"].tap()
        }
    }
}
