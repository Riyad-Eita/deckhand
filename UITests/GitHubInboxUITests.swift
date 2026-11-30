import XCTest

/// GitHub inbox with seeded `gh` output (no server or GitHub needed): grouped by repository, swipe to mark done,
/// and an issue handed to an agent.
final class GitHubInboxUITests: XCTestCase {
    func testInbox() throws {
        let seed = #"[{"id":"101","unread":true,"reason":"review_requested","updated_at":"2026-11-29T10:00:00Z","subject":{"title":"Cache the session lookup","url":"https://api.github.com/repos/acme/web/pulls/42","type":"PullRequest"},"repository":{"full_name":"acme/web"}},{"id":"102","unread":false,"reason":"mention","updated_at":"2026-11-29T12:00:00Z","subject":{"title":"Login loops on Safari","url":"https://api.github.com/repos/acme/web/issues/77","type":"Issue"},"repository":{"full_name":"acme/web"}},{"id":"103","unread":true,"reason":"ci_activity","updated_at":"2026-11-28T08:00:00Z","subject":{"title":"CI failed on main","url":null,"type":"CheckSuite"},"repository":{"full_name":"acme/ops"}}]"#
        let app = XCUIApplication()
        app.launchEnvironment = [
            "DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1",
            "DECKHAND_SEED_HOST": "server.invalid", "DECKHAND_SEED_USER": "me", "DECKHAND_SEED_PASSWORD": "stand-in",
            "DECKHAND_SEED_NAME": "sandbox", "DECKHAND_SEED_SCREEN": "githubInbox", "DECKHAND_SEED_GH_INBOX": seed,
        ]
        app.launch()
        let server = app.staticTexts["sandbox"]
        XCTAssertTrue(server.waitForExistence(timeout: 20))
        server.tap()
        let issue = app.buttons["inbox.102"]
        if !issue.waitForExistence(timeout: 10) { app.buttons["Server"].firstMatch.tap() }
        XCTAssertTrue(issue.waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["acme/web"].exists && app.staticTexts["acme/ops"].exists, "grouped by repository")
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "inbox"; shot.lifetime = .keepAlways; add(shot)

        // swipe a CI notification away
        let ci = app.buttons["inbox.103"]
        ci.swipeLeft()
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(ci.waitForNonExistence(timeout: 5))

        // hand the issue to an agent
        issue.press(forDuration: 1.2)
        let hand = app.buttons["Hand to an agent"]
        XCTAssertTrue(hand.waitForExistence(timeout: 5))
        hand.tap()
        XCTAssertTrue(app.staticTexts["Investigate with"].waitForExistence(timeout: 5) || app.buttons["Codex"].waitForExistence(timeout: 5))
    }
}
