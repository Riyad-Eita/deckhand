import XCTest

/// Wake on LAN against a real server (TEST_RUNNER_WAKE_HOST/PORT/USER/PASSWORD, optional TEST_RUNNER_WAKE_MAP for
/// DECKHAND_DEMO_HOSTMAP and TEST_RUNNER_WAKE_SSHD for the port sshd listens on inside it): a machine that answers shows
/// as awake, one on a closed port as asleep; the form refuses a broken MAC address. Skipped without those settings.
final class WakeOnLANUITests: XCTestCase {
    func testAwakeAndAsleepMachines() throws {
        let env = ProcessInfo.processInfo.environment
        guard let host = env["WAKE_HOST"], let password = env["WAKE_PASSWORD"] else { throw XCTSkip("needs WAKE_HOST/WAKE_PASSWORD") }
        let app = XCUIApplication()
        app.launchEnvironment = [
            "DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1", "DECKHAND_SEED_NOCARD": "1",
            "DECKHAND_SEED_HOST": host, "DECKHAND_SEED_PORT": env["WAKE_PORT"] ?? "22", "DECKHAND_SEED_USER": env["WAKE_USER"] ?? "demo",
            "DECKHAND_SEED_PASSWORD": password, "DECKHAND_SEED_NAME": "pi", "DECKHAND_DEMO_HOSTMAP": env["WAKE_MAP"] ?? "",
        ]
        app.launch()
        let row = app.buttons["home.wake"]
        var t = 0
        while !row.waitForExistence(timeout: t == 0 ? 20 : 2) && t < 5 { app.swipeUp(); t += 1 }
        row.tap()

        func addMachine(_ name: String, mac: String, port: String) {
            app.buttons["wake.add"].tap()
            let n = app.textFields["wake.name"]; XCTAssertTrue(n.waitForExistence(timeout: 10)); n.tap(); n.typeText(name)
            let m = app.textFields["wake.mac"]; m.tap(); m.typeText(mac)
            let h = app.textFields["wake.host"]; h.tap(); h.typeText("127.0.0.1")
            let p = app.textFields["Port"]; p.tap(); p.press(forDuration: 1.0)
            if app.menuItems["Select All"].waitForExistence(timeout: 2) { app.menuItems["Select All"].tap() }
            p.typeText(XCUIKeyboardKey.delete.rawValue + port)
            app.buttons["wake.save"].tap()
        }

        // the form refuses a broken MAC address
        app.buttons["wake.add"].tap()
        let m = app.textFields["wake.mac"]; XCTAssertTrue(m.waitForExistence(timeout: 10)); m.tap(); m.typeText("12:34")
        XCTAssertTrue(app.staticTexts["Six pairs of hex digits, like 3c:22:fb:01:9a:4e."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["wake.save"].isEnabled)
        app.buttons["Cancel"].tap()

        addMachine("nas", mac: "3C-22-FB-01-9A-4E", port: env["WAKE_SSHD"] ?? "22")
        XCTAssertTrue(app.buttons["Awake"].waitForExistence(timeout: 40), "the machine that answers shows as awake")
        addMachine("desktop", mac: "3c22fb019a4f", port: "1")
        XCTAssertTrue(app.descendants(matching: .any)["Asleep or off"].waitForExistence(timeout: 40))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS '3c:22:fb:01:9a:4f'")).firstMatch.exists, "MAC normalized")
        let s = XCTAttachment(screenshot: app.screenshot()); s.name = "wake"; s.lifetime = .keepAlways; add(s)
    }
}
