import XCTest

/// Home lab with seeded data (no network): Proxmox guests with an action, Home Assistant toggles, Synology storage.
final class HomeLabUITests: XCTestCase {
    func testHomeLab() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1", "DECKHAND_SEED_NOCARD": "1",
            "DECKHAND_SEED_HOST": "server.invalid", "DECKHAND_SEED_USER": "root", "DECKHAND_SEED_PASSWORD": "stand-in",
            "DECKHAND_SEED_NAME": "pve", "DECKHAND_SEED_RUN": "server|", "DECKHAND_SEED_SCREEN": "homelab", "DECKHAND_SEED_HOMELAB": "1",
        ]
        app.launch()
        let proxmox = app.buttons["homelab.proxmox"]
        XCTAssertTrue(proxmox.waitForExistence(timeout: 30))
        proxmox.tap()
        XCTAssertTrue(app.staticTexts["windows-test"].waitForExistence(timeout: 10))
        attach(app, "homelab-proxmox")
        app.staticTexts["windows-test"].press(forDuration: 1.0)
        XCTAssertTrue(app.buttons["Start"].waitForExistence(timeout: 5))
        app.buttons["Start"].tap()
        let confirm = app.buttons["Start"].firstMatch
        if confirm.waitForExistence(timeout: 5) { confirm.tap() }
        app.navigationBars.buttons.element(boundBy: 0).tap()

        app.buttons["homelab.ha"].tap()
        let desk = app.switches["ha.toggle.light.desk"]
        XCTAssertTrue(desk.waitForExistence(timeout: 10))
        XCTAssertEqual(desk.value as? String, "0")
        desk.tap()
        let on = NSPredicate(format: "value == '1'")
        let deadline = Date().addingTimeInterval(10)
        while !on.evaluate(with: desk) && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.5)) }
        XCTAssertEqual(desk.value as? String, "1")
        attach(app, "homelab-ha")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        app.buttons["homelab.synology"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'DS920+' OR value CONTAINS 'DS920+'")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Healthy'")).firstMatch.exists)
        attach(app, "homelab-synology")
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
}
