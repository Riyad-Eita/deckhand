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
        _ = read.waitForNonExistence(timeout: 5)

        let toggle = openHandsFreeItem(app)
        toggle.tap()
        // The menu closes with an animation: reopen it only once it's gone, or the closing one is read.
        _ = toggle.waitForNonExistence(timeout: 5)
        let again = openHandsFreeItem(app)
        let on = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in (again.value as? String) == "1" || again.isSelected }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [on], timeout: 5), .completed, "hands-free is on: \(String(describing: again.value))")
    }

    /// Opens the composer's menu and returns the hands-free item once it can be tapped (a switch or a button, by iOS version).
    private func openHandsFreeItem(_ app: XCUIApplication) -> XCUIElement {
        app.buttons["chat.attach"].tap()
        let item = app.descendants(matching: .any).matching(identifier: "chat.handsFree")
            .matching(NSPredicate(format: "elementType == %d OR elementType == %d",
                                  XCUIElement.ElementType.switch.rawValue, XCUIElement.ElementType.button.rawValue)).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: item)
        _ = XCTWaiter().wait(for: [ready], timeout: 3)
        return item
    }
}
