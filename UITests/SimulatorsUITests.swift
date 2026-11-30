import XCTest

/// Xcode → Simulators with a seeded Mac (no Mac needed): running and stopped simulators, a screenshot of every
/// running one, and handing one to the agent.
final class SimulatorsUITests: XCTestCase {
    func testScreenshotsAndAsk() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1", "DECKHAND_SEED_NOCARD": "1",
            "DECKHAND_SEED_HOST": "server.invalid", "DECKHAND_SEED_USER": "me", "DECKHAND_SEED_PASSWORD": "stand-in",
            "DECKHAND_SEED_NAME": "build-mac", "DECKHAND_SEED_RUN": "server|", "DECKHAND_SEED_SCREEN": "simulators",
            "DECKHAND_SEED_SIMULATORS": "1", "DECKHAND_SEED_APIKEY": "test-placeholder-key",
        ]
        app.launch()
        let phone = app.buttons["sim.booted.iPhone 18 Pro"]
        XCTAssertTrue(phone.waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["Screenshot all running"].exists)
        app.buttons["Screenshot all running"].tap()
        XCTAssertTrue(app.buttons["sim.shot.iPad Pro 13-inch (M5)"].waitForExistence(timeout: 10))
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = "simulators"; a.lifetime = .keepAlways; add(a)
        app.buttons["sim.shot.iPhone 18 Pro"].tap()
        let ask = app.buttons["sim.ask"]
        XCTAssertTrue(ask.waitForExistence(timeout: 10))
        ask.tap()
        XCTAssertTrue(app.otherElements["chat.images"].waitForExistence(timeout: 15) || app.scrollViews["chat.images"].waitForExistence(timeout: 2))
    }
}
