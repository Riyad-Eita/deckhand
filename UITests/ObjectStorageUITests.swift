import XCTest

/// Object storage with a seeded R2 account (no network): buckets, folders and files, and a share link.
final class ObjectStorageUITests: XCTestCase {
    func testBrowseAndShare() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1", "DECKHAND_SEED_NOCARD": "1",
            "DECKHAND_SEED_HOST": "server.invalid", "DECKHAND_SEED_USER": "deploy", "DECKHAND_SEED_PASSWORD": "stand-in",
            "DECKHAND_SEED_NAME": "web-1", "DECKHAND_SEED_STORAGE": "1",
        ]
        app.launch()
        let row = app.buttons["home.storage"]
        var t = 0
        while !row.waitForExistence(timeout: t == 0 ? 20 : 2) && t < 6 { app.swipeUp(); t += 1 }
        row.tap()
        app.buttons["storage.account.Assets"].tap()
        let bucket = app.buttons["storage.bucket.shop-assets"]
        XCTAssertTrue(bucket.waitForExistence(timeout: 10))
        bucket.tap()
        XCTAssertTrue(app.staticTexts["price-list.pdf"].waitForExistence(timeout: 10))
        attach(app, "storage-bucket")
        app.buttons["img"].tap()
        let hero = app.buttons["storage.object.hero.jpg"]
        XCTAssertTrue(hero.waitForExistence(timeout: 10))
        hero.tap()
        app.buttons["storage.share"].tap()
        let day = app.buttons["Valid for 1 day"]
        XCTAssertTrue(day.waitForExistence(timeout: 5))
        attach(app, "storage-share")
        day.tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 10) || app.navigationBars["UIActivityContentView"].waitForExistence(timeout: 2)
                      || app.buttons["Copy"].waitForExistence(timeout: 2))
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
}
