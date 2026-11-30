import XCTest

/// Webhook inspector with a seeded running receiver (the receiver itself is tested end to end in WebhookInspectorTests):
/// the URL with the secret path, the live list, and a request's headers and pretty JSON body.
final class WebhookInspectorUITests: XCTestCase {
    func testRequestsAndDetail() throws {
        let line = #"{"t": 1796000000.5, "m": "POST", "p": "/github", "q": "x=1", "h": [["Content-Type", "application/json"], ["X-GitHub-Event", "push"]], "b": "eyJyZWYiOiJyZWZzL2hlYWRzL21haW4iLCJjb21taXRzIjoyfQ==", "n": 38}"#
        let app = XCUIApplication()
        app.launchEnvironment = [
            "DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1",
            "DECKHAND_SEED_HOST": "web-1.example.com", "DECKHAND_SEED_USER": "me", "DECKHAND_SEED_PASSWORD": "stand-in",
            "DECKHAND_SEED_NAME": "sandbox", "DECKHAND_SEED_SCREEN": "webhooks", "DECKHAND_SEED_WEBHOOK": line,
        ]
        app.launch()
        let server = app.staticTexts["sandbox"]
        XCTAssertTrue(server.waitForExistence(timeout: 20))
        server.tap()
        let url = app.staticTexts["webhook.url"]
        if !url.waitForExistence(timeout: 10) { app.buttons["Server"].firstMatch.tap() }
        XCTAssertTrue(url.waitForExistence(timeout: 15))
        XCTAssertEqual(url.label, "http://web-1.example.com:8787/0123456789abcdef01234567/")
        let s1 = XCTAttachment(screenshot: app.screenshot()); s1.name = "list"; s1.lifetime = .keepAlways; add(s1)
        app.buttons["webhook.request.0"].tap()
        XCTAssertTrue(app.staticTexts["X-GitHub-Event"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS '\"ref\" : \"refs/heads/main\"'")).firstMatch.exists, "pretty JSON")
        XCTAssertTrue(app.buttons["Replay"].exists)
        let s2 = XCTAttachment(screenshot: app.screenshot()); s2.name = "detail"; s2.lifetime = .keepAlways; add(s2)
    }
}
