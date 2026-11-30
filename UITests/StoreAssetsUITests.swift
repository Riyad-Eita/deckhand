import XCTest

/// Store images from seeded simulator screenshots: a caption, the preview, and saving the images.
final class StoreAssetsUITests: XCTestCase {
    func testStoreImages() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1", "DECKHAND_SEED_NOCARD": "1",
            "DECKHAND_SEED_HOST": "server.invalid", "DECKHAND_SEED_USER": "me", "DECKHAND_SEED_PASSWORD": "stand-in",
            "DECKHAND_SEED_NAME": "build-mac", "DECKHAND_SEED_RUN": "server|", "DECKHAND_SEED_SCREEN": "simulators",
            "DECKHAND_SEED_SIMULATORS": "1",
        ]
        app.launch()
        let all = app.buttons["Screenshot all running"]
        XCTAssertTrue(all.waitForExistence(timeout: 30))
        all.tap()
        if app.buttons["Done"].waitForExistence(timeout: 3) { app.buttons["Done"].tap() }
        let store = app.buttons["sim.store"]
        XCTAssertTrue(store.waitForExistence(timeout: 10))
        store.tap()
        let caption = app.textFields["store.caption.iPhone 18 Pro"]
        XCTAssertTrue(caption.waitForExistence(timeout: 10))
        caption.tap(); caption.typeText("Your forecast at a glance")
        app.buttons["Ink"].tap()
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = "store-images"; a.lifetime = .keepAlways; add(a)
        let export = app.buttons["store.export"]
        var t = 0
        while !export.isHittable && t < 6 { app.swipeUp(); t += 1 }
        export.tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 15) || app.buttons["Save to Files"].waitForExistence(timeout: 2)
                      || app.cells["Save to Files"].waitForExistence(timeout: 2))
    }
}
