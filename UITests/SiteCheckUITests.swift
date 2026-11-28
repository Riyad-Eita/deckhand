import XCTest

/// A tapped site-check push opens the app with the failed check and one tap back to the release before (seeded).
final class SiteCheckUITests: XCTestCase {
    func testProblemShowsWithRollback() throws {
        let status = "@@app web~https://github.com/acme/web.git~main~5~http://127.0.0.1:3000/~npm ci~npm start|@@checks https://acme.example/ https://acme.example/login|@@check 1795870000 20261128-120000 problem|@@current 20261128-115900-b2c3d4e|@@running|@@release 20261128-115900-b2c3d4e|@@release 20261127-090000-a1b2c3d|@@deploy 1795869900 20261128-115900 b2c3d4e live New checkout button"
        let check = "@@stamp 20261128-120000|" + #"{"ok":false,"pages":[{"url":"https://acme.example/","status":200,"errors":[],"changed":0.62},{"url":"https://acme.example/login","status":500,"errors":["TypeError: cannot read properties of undefined (reading 'user')"],"changed":null}]}"#
        let app = XCUIApplication()
        app.launchEnvironment = [
            "DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1",
            "DECKHAND_SEED_HOST": "server.invalid", "DECKHAND_SEED_USER": "me", "DECKHAND_SEED_PASSWORD": "stand-in",
            "DECKHAND_SEED_NAME": "sandbox", "DECKHAND_SEED_DEPLOYLINK": "web",
            "DECKHAND_SEED_DEPLOYSTATUS": status, "DECKHAND_SEED_SITECHECK": check,
        ]
        app.launch()
        let state = app.descendants(matching: .any)["sitecheck.state"].firstMatch
        var t = 0
        while !state.exists && t < 6 { if app.staticTexts["Releases"].exists || t > 1 { app.swipeUp() }; _ = state.waitForExistence(timeout: 3); t += 1 }
        XCTAssertTrue(state.exists)
        XCTAssertTrue(app.staticTexts["Something looked wrong"].exists)
        XCTAssertTrue(app.staticTexts["62 % changed"].exists)
        let rollback = app.buttons["sitecheck.rollback"]
        XCTAssertTrue(rollback.exists)
        let s = XCTAttachment(screenshot: app.screenshot()); s.name = "sitecheck"; s.lifetime = .keepAlways; add(s)
        rollback.tap()
        XCTAssertTrue(app.buttons["Roll back"].waitForExistence(timeout: 5))
    }
}
