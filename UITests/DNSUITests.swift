import XCTest

/// DNS at Cloudflare (seeded answers, no token needed): zones, records by type, and a new record checked before saving.
final class DNSUITests: XCTestCase {
    func testZonesRecordsAndValidation() throws {
        let zones = #"{"success":true,"result":[{"id":"z1","name":"acme.example","status":"active"}]}"#
        let records = #"{"success":true,"result":[{"id":"a","type":"A","name":"acme.example","content":"203.0.113.10","ttl":1,"proxied":true},{"id":"b","type":"CNAME","name":"www.acme.example","content":"acme.example","ttl":1,"proxied":true},{"id":"c","type":"MX","name":"acme.example","content":"mail.acme.example","ttl":3600,"proxied":false,"priority":10},{"id":"d","type":"TXT","name":"acme.example","content":"v=spf1 mx -all","ttl":1,"proxied":false}]}"#
        let app = XCUIApplication()
        app.launchEnvironment = [
            "DECKHAND_RESET": "1", "DECKHAND_SEED_SKIPAUTH": "1", "DECKHAND_SEED_TRUST": "1",
            "DECKHAND_SEED_HOST": "server.invalid", "DECKHAND_SEED_USER": "me", "DECKHAND_SEED_PASSWORD": "stand-in",
            "DECKHAND_SEED_NAME": "sandbox", "DECKHAND_SEED_SCREEN": "dns",
            "DECKHAND_SEED_DNS_ZONES": zones, "DECKHAND_SEED_DNS_RECORDS": records,
        ]
        app.launch()
        let server = app.staticTexts["sandbox"]
        XCTAssertTrue(server.waitForExistence(timeout: 20))
        server.tap()
        let zone = app.buttons["dns.zone.acme.example"]
        if !zone.waitForExistence(timeout: 10) { app.buttons["Server"].firstMatch.tap() }
        XCTAssertTrue(zone.waitForExistence(timeout: 15))
        zone.tap()
        XCTAssertTrue(app.buttons["dns.record.CNAME.www.acme.example"].waitForExistence(timeout: 10))
        let list = XCTAttachment(screenshot: app.screenshot()); list.name = "records"; list.lifetime = .keepAlways; add(list)
        app.buttons["dns.add"].tap()
        let name = app.textFields["dns.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap(); name.typeText("app")
        let content = app.textViews["dns.content"].exists ? app.textViews["dns.content"] : app.textFields["dns.content"]
        content.tap(); content.typeText("203.0.113.300")
        XCTAssertFalse(app.buttons["dns.save"].isEnabled)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'An A record points to an IPv4 address'")).firstMatch.exists)
        let form = XCTAttachment(screenshot: app.screenshot()); form.name = "invalid"; form.lifetime = .keepAlways; add(form)
    }
}
