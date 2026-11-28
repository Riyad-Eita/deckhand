import XCTest

/// Settings → Custom endpoint: models found on the network are offered and picked with one tap (seeded scan).
final class LocalModelsDiscoveryUITests: XCTestCase {
    func testFindAndPick() throws {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "DECKHAND_RESET": "1",
            "DECKHAND_SEED_LOCALMODELS": "ollama,192.168.1.40,llama3.3:70b,qwen3:8b|lmStudio,192.168.1.52,qwen3-8b",
        ]
        app.launch()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 20))
        settings.tap()
        let provider = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Provider'")).firstMatch
        XCTAssertTrue(provider.waitForExistence(timeout: 10))
        provider.tap()
        app.buttons["Custom (OpenAI-compatible)"].firstMatch.tap()
        let find = app.buttons["settings.findLocal"]
        var t = 0
        while !(find.exists && find.isHittable) && t < 8 { app.swipeUp(); t += 1 }
        find.tap()
        let ollama = app.buttons["settings.local.192.168.1.40"]
        XCTAssertTrue(ollama.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["settings.local.192.168.1.52"].exists)
        ollama.tap()
        XCTAssertTrue(app.textFields.containing(NSPredicate(format: "value == 'http://192.168.1.40:11434/v1'")).firstMatch.waitForExistence(timeout: 5))
        let s = XCTAttachment(screenshot: app.screenshot()); s.name = "found"; s.lifetime = .keepAlways; add(s)
    }
}
