import XCTest

/// Private SSH with a seeded Tailscale state (no server needed): each step shows the right next action.
final class PrivateSSHUITests: XCTestCase {
    func open(_ seed: String, style: String = "light") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1",
            "DECKHAND_SEED_HOST": "server.invalid", "DECKHAND_SEED_USER": "me", "DECKHAND_SEED_PASSWORD": "stand-in",
            "DECKHAND_SEED_NAME": "sandbox", "DECKHAND_SEED_SCREEN": "privateSSH",
            "DECKHAND_SEED_PRIVATE_SSH": seed, "DECKHAND_APPEARANCE": style,
        ]
        app.launch()
        let server = app.staticTexts["sandbox"]
        XCTAssertTrue(server.waitForExistence(timeout: 20))
        server.tap()
        // The seeded screen opens from the server's dashboard; on some layouts the dashboard tab must be picked first.
        let marker = app.navigationBars["Private SSH"]
        if !marker.waitForExistence(timeout: 10) { app.buttons["Server"].firstMatch.tap() }
        if !marker.waitForExistence(timeout: 10) { shot(app, "not-opened") }
        return app
    }

    func shot(_ app: XCUIApplication, _ name: String) {
        let s = XCTAttachment(screenshot: app.screenshot()); s.name = name; s.lifetime = .keepAlways; add(s)
    }

    func testNotInstalledOffersInstall() throws {
        let app = open("@@missing")
        XCTAssertTrue(app.buttons["private.install"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["Not installed"].exists || app.descendants(matching: .any).containing(NSPredicate(format: "label CONTAINS 'Not installed'")).firstMatch.exists)
        shot(app, "install")
    }

    func testRunningOffersTheTailnetPath() throws {
        let running = #"@@installed {"BackendState":"Running","Self":{"DNSName":"sandbox.tail1234.ts.net.","TailscaleIPs":["100.101.102.103"]}}"#
        for style in ["light", "dark"] {
            let app = open(running, style: style)
            XCTAssertTrue(app.buttons["private.use"].waitForExistence(timeout: 20))
            XCTAssertTrue(app.descendants(matching: .any).containing(NSPredicate(format: "label CONTAINS '100.101.102.103'")).firstMatch.exists)
            XCTAssertFalse(app.buttons["private.close"].exists)   // never before this device reached it over Tailscale
            shot(app, "use-\(style)")
            app.terminate()
        }
    }
}
