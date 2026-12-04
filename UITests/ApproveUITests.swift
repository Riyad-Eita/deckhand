import XCTest

/// A risky command waits on a server for a lock-screen answer; the app opens from the push link and allows it.
/// The server side (hook waiting on ntfy) is started by the test script before this runs.
final class ApproveUITests: XCTestCase {
    func testAllowFromLink() throws {
        let env = ProcessInfo.processInfo.environment
        guard let topic = env["DECKHAND_APPROVE_TOPIC"], let link = env["DECKHAND_APPROVE_LINK"] else { throw XCTSkip("No approval waiting") }
        let app = XCUIApplication()
        app.launchEnvironment["DECKHAND_RESET"] = "1"
        app.launchEnvironment["DECKHAND_SEED_NTFY"] = topic
        app.launchEnvironment["DECKHAND_SEED_OPEN_URL"] = link
        app.launchEnvironment["DECKHAND_SEED_SKIPAUTH"] = "1"
        app.launch()
        let allow = app.buttons["approve.allow"]
        XCTAssertTrue(allow.waitForExistence(timeout: 30))
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = "ask"; a.lifetime = .keepAlways; add(a)
        allow.tap()
        XCTAssertTrue(app.staticTexts["Allowed. The agent continues."].waitForExistence(timeout: 30))
    }

    private func open(_ link: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_NTFY": "https://ntfy.invalid/test-topic",
                                 "DECKHAND_SEED_OPEN_URL": link]
        app.launchArguments = ["-onboarding.done", "YES"]
        app.launch()
        return app
    }

    /// A link that pairs a harmless text with the fingerprint of another command can only be denied.
    func testForgedLinkCanOnlyBeDenied() {
        let app = open("deckhand://approve/00000000-0000-0000-0000-0000000000aa/e3e7c6ccddae?who=Codex&cmd=ls%20%2Fsrv%2Fshop")
        XCTAssertTrue(app.descendants(matching: .any)["approve.unverified"].firstMatch.waitForExistence(timeout: 30))
        XCTAssertFalse(app.buttons["approve.allow"].isEnabled)
        XCTAssertTrue(app.buttons["approve.deny"].isEnabled)
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = "forged"; a.lifetime = .keepAlways; add(a)
    }

    /// The real link (fingerprint = the hook's hash of the command) can be allowed.
    func testMatchingLinkCanBeAllowed() {
        let app = open("deckhand://approve/00000000-0000-0000-0000-0000000000aa/e3e7c6ccddae?who=Codex&cmd=rm%20-rf%20%2Fsrv%2Fshop")
        XCTAssertTrue(app.buttons["approve.allow"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["approve.allow"].isEnabled)
        XCTAssertFalse(app.descendants(matching: .any)["approve.unverified"].firstMatch.exists)
    }
}
