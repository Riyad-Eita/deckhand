import XCTest

/// Server Tools → Other platforms against a real server (TEST_RUNNER_PLATFORM_HOST/PORT/USER/PASSWORD; skipped
/// without): the platforms show with their state, and a token the platform refuses never reaches the server.
final class PlatformLoginsUITests: XCTestCase {
    func testWrongTokenIsRefusedBeforeTheServer() throws {
        let env = ProcessInfo.processInfo.environment
        guard let host = env["PLATFORM_HOST"], let password = env["PLATFORM_PASSWORD"] else { throw XCTSkip("needs PLATFORM_HOST/PLATFORM_PASSWORD") }
        let app = XCUIApplication()
        app.launchEnvironment = [
            "DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1", "DECKHAND_SEED_NOCARD": "1",
            "DECKHAND_SEED_HOST": host, "DECKHAND_SEED_PORT": env["PLATFORM_PORT"] ?? "22", "DECKHAND_SEED_USER": env["PLATFORM_USER"] ?? "demo",
            "DECKHAND_SEED_PASSWORD": password, "DECKHAND_SEED_NAME": "web-1",
        ]
        app.launch()
        let server = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'web-1'")).firstMatch
        XCTAssertTrue(server.waitForExistence(timeout: 30))
        server.tap()
        let tools = app.buttons["Server Tools"]
        XCTAssertTrue(tools.waitForExistence(timeout: 15))
        tools.tap()
        let connect = app.buttons["platform.connect.gitlab"]
        var t = 0
        while !(connect.waitForExistence(timeout: t == 0 ? 60 : 2) && connect.isHittable) && t < 10 { app.swipeUp(); t += 1 }
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "platforms"; shot.lifetime = .keepAlways; add(shot)
        connect.tap()
        let token = app.secureTextFields["platform.token"]
        XCTAssertTrue(token.waitForExistence(timeout: 10))
        token.tap(); token.typeText("glpat-not-a-real-token-1234567890")
        app.buttons["platform.save"].tap()
        let refused = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS \"didn't accept the token\"")).firstMatch
        XCTAssertTrue(refused.waitForExistence(timeout: 30))
    }
}
