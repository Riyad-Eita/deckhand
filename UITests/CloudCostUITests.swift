import XCTest

/// Costs this month with a seeded Hetzner account (no network): estimate, unused resources, a budget that's passed.
final class CloudCostUITests: XCTestCase {
    func testCostsAndBudget() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1", "DECKHAND_SEED_NOCARD": "1",
            "DECKHAND_SEED_HOST": "server.invalid", "DECKHAND_SEED_USER": "deploy", "DECKHAND_SEED_PASSWORD": "stand-in",
            "DECKHAND_SEED_NAME": "web-1", "DECKHAND_SEED_CLOUD": "1",
        ]
        app.launch()
        let row = app.buttons["home.cloud"]
        var t = 0
        while !row.waitForExistence(timeout: t == 0 ? 20 : 2) && t < 6 { app.swipeUp(); t += 1 }
        row.tap()
        let costs = app.buttons["cloud.costs"]
        XCTAssertTrue(costs.waitForExistence(timeout: 10))
        costs.tap()
        XCTAssertTrue(app.staticTexts["old-backups"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["staging"].exists)
        let budget = app.textFields["cost.budget.hetzner"]
        budget.tap(); budget.typeText("0.01")
        // "So far" grows with the day of the month: right after the 1st it may still be under even this budget,
        // and then the month's rate is over it.
        let over = app.staticTexts["Over budget"], heading = app.staticTexts["Heading over budget at this rate"]
        XCTAssertTrue(over.waitForExistence(timeout: 5) || heading.exists)
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = "cloud-costs"; a.lifetime = .keepAlways; add(a)
    }
}
