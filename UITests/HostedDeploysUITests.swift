import XCTest

/// Hosted deploys with a seeded Vercel account (no network): project, deployments with their state, the build log,
/// and Deploy now.
final class HostedDeploysUITests: XCTestCase {
    func testVercelProject() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1", "DECKHAND_SEED_NOCARD": "1",
            "DECKHAND_SEED_HOST": "server.invalid", "DECKHAND_SEED_USER": "deploy", "DECKHAND_SEED_PASSWORD": "stand-in",
            "DECKHAND_SEED_NAME": "web-1", "DECKHAND_SEED_HOSTED": "1",
        ]
        app.launch()
        let row = app.buttons["home.hosted"]
        var t = 0
        while !row.waitForExistence(timeout: t == 0 ? 20 : 2) && t < 6 { app.swipeUp(); t += 1 }
        row.tap()
        app.buttons["hosted.vercel"].tap()
        let project = app.buttons["hosted.project.shop"]
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        project.tap()
        XCTAssertTrue(app.staticTexts["One-page checkout"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Faster product pages"].exists)
        attach(app, "hosted-project")

        app.buttons["hosted.deploy"].tap()
        let confirm = app.buttons["Deploy"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()

        app.buttons["hosted.deployment.dpl_3"].tap()
        let log = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Compiled successfully'")).firstMatch
        XCTAssertTrue(log.waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["hosted.preview"].exists)
        attach(app, "hosted-deployment")
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
}
