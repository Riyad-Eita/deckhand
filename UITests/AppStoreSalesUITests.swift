import XCTest

/// Sales and downloads with a seeded 30-day report (no App Store Connect needed): totals, chart, apps and countries.
final class AppStoreSalesUITests: XCTestCase {
    func testSales() throws {
        let header = "Provider\tProvider Country\tSKU\tDeveloper\tTitle\tVersion\tProduct Type Identifier\tUnits\tDeveloper Proceeds\tBegin Date\tEnd Date\tCustomer Currency\tCountry Code\tCurrency of Proceeds\tApple Identifier\tCustomer Price\tPromo Code\tParent Identifier"
        var lines = [header]
        let f = DateFormatter(); f.dateFormat = "MM/dd/yyyy"; f.locale = Locale(identifier: "en_US_POSIX")
        var total = 0
        for i in 1...30 {
            let d = f.string(from: Calendar.current.date(byAdding: .day, value: -i, to: Date())!)
            let de = 8 + (i * 7) % 13, us = 3 + (i * 5) % 7
            total += de + us
            lines.append("APPLE\tUS\ts\tMe\tWeather Lab\t2.3\t1F\t\(de)\t0\t\(d)\t\(d)\tEUR\tDE\tEUR\t100\t0\t\t")
            lines.append("APPLE\tUS\ts\tMe\tWeather Lab\t2.3\t1F\t\(us)\t0\t\(d)\t\(d)\tUSD\tUS\tUSD\t100\t0\t\t")
            lines.append("APPLE\tUS\ts\tMe\tWeather Pro\t2.3\tIA1\t1\t2.99\t\(d)\t\(d)\tEUR\tDE\tEUR\t101\t0\t\t100")
        }
        let app = XCUIApplication()
        app.launchEnvironment = ["DECKHAND_RESET": "1", "DECKHAND_SEED_EXTRA": "web-1|example.com|me", "DECKHAND_SEED_ASC": "demo",
                                 "DECKHAND_SEED_SALES": lines.joined(separator: "\n")]
        app.launch()
        let row = app.buttons["home.appstore"]
        var t = 0
        while !row.waitForExistence(timeout: t == 0 ? 20 : 2) && t < 5 { app.swipeUp(); t += 1 }
        row.tap()
        let sales = app.buttons["asc.sales"]
        XCTAssertTrue(sales.waitForExistence(timeout: 20))
        sales.tap()
        let downloads = app.staticTexts["sales.downloads"]
        XCTAssertTrue(downloads.waitForExistence(timeout: 15))
        XCTAssertEqual(downloads.label.filter(\.isNumber), String(total))
        XCTAssertTrue(app.staticTexts["Weather Lab"].exists)
        XCTAssertFalse(app.staticTexts["Weather Pro"].exists, "in-app purchases count for their app")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Germany'")).firstMatch.exists)
        let s1 = XCTAttachment(screenshot: app.screenshot()); s1.name = "sales"; s1.lifetime = .keepAlways; add(s1)
        app.buttons["Weekly"].tap()
        let s2 = XCTAttachment(screenshot: app.screenshot()); s2.name = "weekly"; s2.lifetime = .keepAlways; add(s2)
    }
}
