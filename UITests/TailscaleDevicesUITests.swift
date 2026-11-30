import XCTest

/// Add Server → Pick from Tailscale with a seeded tailnet (no network): computers before phones, a machine that is
/// already a server shows as added, and a tap fills in its MagicDNS name and short name.
final class TailscaleDevicesUITests: XCTestCase {
    func testPickADeviceFillsTheForm() throws {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1", "DECKHAND_SEED_NOCARD": "1",
            "DECKHAND_SEED_TAILSCALE": "1",
            "DECKHAND_SEED_HOST": "web-1.tail1234.ts.net", "DECKHAND_SEED_USER": "deploy", "DECKHAND_SEED_PASSWORD": "stand-in",
            "DECKHAND_SEED_NAME": "web-1",
        ]
        app.launch()
        let add = app.buttons["Add Server"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 20))
        add.tap()
        let pick = app.buttons["editor.tailscale"]
        XCTAssertTrue(pick.waitForExistence(timeout: 10))
        pick.tap()

        let db = app.buttons["tailscale.device.db"]
        XCTAssertTrue(db.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Phones and tablets"].exists || app.staticTexts["PHONES AND TABLETS"].exists)
        let web = app.buttons["tailscale.device.web-1"]
        XCTAssertTrue(web.exists)
        XCTAssertFalse(web.isEnabled, "web-1 is already a server")
        XCTAssertTrue(app.staticTexts["Added"].exists)
        attach(app, "tailscale-devices")

        db.tap()
        let host = app.textFields["Host or IP"]
        XCTAssertTrue(host.waitForExistence(timeout: 10))
        XCTAssertEqual(host.value as? String, "db.tail1234.ts.net")
        XCTAssertEqual(app.textFields["Name (optional)"].value as? String, "db")
        attach(app, "tailscale-filled")
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
}
