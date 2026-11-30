import Foundation
import Testing
@testable import DeckhandCore

struct StoreAssetsTests {
    @Test func parsesListingsAndChecksLimits() {
        let reply = """
        Here you go:
        ```json
        {"en-US":{"name":"Weather Lab","subtitle":"Forecasts for makers","promotional":"Hourly forecasts.","description":"Plan your day.\\n\\nSee rain coming.","keywords":"forecast, rain ,radar,,wind"},
         "de-DE":{"name":"Weather Lab – das Wetter für Leute, die es genau wissen","subtitle":"Vorhersagen","promotional":"","description":"Plane deinen Tag.","keywords":"wetter"}}
        ```
        """
        let l = StoreAssets.parse(reply, languages: ["en-US", "de-DE", "fr-FR"])
        #expect(l.map(\.language) == ["en-US", "de-DE"])
        #expect(l[0].keywords == "forecast,rain,radar,wind")
        #expect(l[0].description.contains("\n\nSee rain coming."))
        #expect(l[0].tooLong.isEmpty)
        #expect(l[1].tooLong == ["name"])
        #expect(StoreAssets.parse("no json here", languages: ["en-US"]).isEmpty)
    }

    @Test func canvasesAndNames() {
        #expect(StoreAssets.Canvas.forDevice(named: "iPad Pro 13-inch (M5)") == .iPad)
        #expect(StoreAssets.Canvas.iPhone.size == (1320, 2868))
        #expect(StoreAssets.fileName(index: 0, canvas: .iPhone, language: "de-DE") == "01-iphone-de-DE.png")
        #expect(StoreAssets.prompt(app: "Weather Lab", about: "Forecasts", languages: ["en-US", "ja"]).contains("Locales: en-US, ja"))
    }
}
