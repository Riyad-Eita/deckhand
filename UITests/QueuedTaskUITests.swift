import XCTest

/// Offline, Send queues the task on the phone: it shows as waiting, can be taken back to edit, and stays queued
/// across launches while its server can't be reached.
final class QueuedTaskUITests: XCTestCase {
    func testQueueWhileOffline() {
        let app = XCUIApplication()
        let base = [
            "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1", "DECKHAND_SEED_NOCARD": "1",
            "DECKHAND_SEED_HOST": "server.invalid", "DECKHAND_SEED_USER": "deploy", "DECKHAND_SEED_PASSWORD": "stand-in",
            "DECKHAND_SEED_NAME": "web-1", "DECKHAND_SEED_APIKEY": "test-placeholder-key",
        ]
        app.launchEnvironment = base.merging(["DECKHAND_RESET": "1", "DECKHAND_SEED_EMPTYTASK": "1", "DECKHAND_SEED_OFFLINE": "1"]) { $1 }
        app.launch()
        let input = app.textViews["chat.input"].exists ? app.textViews["chat.input"] : app.textFields["chat.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 20))
        input.tap()
        input.typeText("Rotate the nginx logs")
        let send = app.buttons["chat.send"]
        XCTAssertEqual(send.label, "Queue")
        send.tap()
        let card = app.otherElements["chat.queued"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Rotate the nginx logs"].exists)
        XCTAssertFalse(app.buttons["chat.queue.try"].isEnabled, "offline: nothing to try yet")
        attach(app, "queued-offline")

        // Edit takes it back into the composer; queue it again.
        app.buttons["chat.queue.edit"].tap()
        XCTAssertFalse(card.waitForExistence(timeout: 2))
        XCTAssertEqual(input.value as? String, "Rotate the nginx logs")
        send.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 10))

        // Back online, but the server still can't be reached: the task keeps waiting.
        app.terminate()
        app.launchEnvironment = base.merging(["DECKHAND_RESET": "0"]) { $1 }
        app.launch()
        let server = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'web-1'")).firstMatch
        XCTAssertTrue(server.waitForExistence(timeout: 20))
        server.tap()
        let task = app.buttons["task.Rotate the nginx logs"]
        XCTAssertTrue(task.waitForExistence(timeout: 15))
        XCTAssertTrue(task.label.contains("Queued"), task.label)
        attach(app, "queued-list")
        task.tap()
        XCTAssertTrue(app.otherElements["chat.queued"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["chat.queue.try"].waitForExistence(timeout: 30))
        let tryNow = app.buttons["chat.queue.try"]
        // The launch's own attempt to start it runs first (the button is busy meanwhile), then it waits again.
        let deadline = Date().addingTimeInterval(60)
        while !tryNow.isEnabled && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(1)) }
        XCTAssertTrue(tryNow.isEnabled)
        XCTAssertTrue(app.otherElements["chat.queued"].exists, "still queued: web-1 can't be reached")
        attach(app, "queued-waiting")
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
}
