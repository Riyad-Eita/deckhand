import XCTest

/// A reply can be read aloud from its menu, and hands-free is switched on from the composer's menu (and stays on).
final class HandsFreeUITests: XCTestCase {
    func testReadAloudAndHandsFreeSwitch() {
        let app = XCUIApplication()
        let base = [
            "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1", "DECKHAND_SEED_NOCARD": "1",
            "DECKHAND_SEED_HOST": "server.invalid", "DECKHAND_SEED_USER": "deploy", "DECKHAND_SEED_PASSWORD": "stand-in",
            "DECKHAND_SEED_NAME": "web-1",
            "DECKHAND_SEED_A2UI_REPLY": "All good. The **root** disk is at 61%.\n\n```\ndf -h /\n```",
            "DECKHAND_SEED_A2UI_PROMPT": "How is the disk?",
        ]
        app.launchEnvironment = base.merging(["DECKHAND_RESET": "1"]) { $1 }
        app.launch()
        let reply = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'is at 61%'")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 20))
        reply.press(forDuration: 1.2)
        let read = app.buttons["reply.readAloud"]
        XCTAssertTrue(read.waitForExistence(timeout: 5))
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = "read-aloud-menu"; a.lifetime = .keepAlways; add(a)
        read.tap()

        app.buttons["chat.attach"].tap()
        let toggle = app.switches["chat.handsFree"].exists ? app.switches["chat.handsFree"] : app.buttons["chat.handsFree"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.tap()
        app.buttons["chat.attach"].tap()
        let again = app.switches["chat.handsFree"].exists ? app.switches["chat.handsFree"] : app.buttons["chat.handsFree"]
        XCTAssertTrue(again.waitForExistence(timeout: 5))
        XCTAssertTrue((again.value as? String) == "1" || again.isSelected, "hands-free is on: \(String(describing: again.value))")
    }
}
