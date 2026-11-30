import Foundation
import Testing
@testable import DeckhandCore

@Suite struct AppStoreSalesTests {
    static let header = "Provider\tProvider Country\tSKU\tDeveloper\tTitle\tVersion\tProduct Type Identifier\tUnits\tDeveloper Proceeds\tBegin Date\tEnd Date\tCustomer Currency\tCountry Code\tCurrency of Proceeds\tApple Identifier\tCustomer Price\tPromo Code\tParent Identifier\tSubscription\tPeriod\tCategory\tCMB\tDevice\tSupported Platforms\tProceeds Reason\tPreserved Pricing\tClient\tOrder Type"
    static func row(_ title: String, _ type: String, _ units: Int, _ proceeds: String, _ date: String, _ country: String, _ cur: String, _ id: String, parent: String = "") -> String {
        "APPLE\tUS\tsku\tMe\t\(title)\t1.6\t\(type)\t\(units)\t\(proceeds)\t\(date)\t\(date)\t\(cur)\t\(country)\t\(cur)\t\(id)\t0\t\t\(parent)\t\t\tUtilities\t\tiPhone\tiOS\t\t\t\t"
    }
    static let tsv = [header,
        row("Deckhand", "1F", 12, "0", "11/28/2026", "DE", "EUR", "6832730518"),
        row("Deckhand", "1F", 5, "0", "11/28/2026", "US", "USD", "6832730518"),
        row("Deckhand", "7F", 30, "0", "11/28/2026", "DE", "EUR", "6832730518"),     // updates aren't downloads
        row("Deckhand Pro", "IA1", 2, "3.50", "11/28/2026", "DE", "EUR", "6900000001", parent: "6832730518"),
        row("Deckhand", "1F", 7, "0", "11/29/2026", "DE", "EUR", "6832730518"),
        row("Other app", "1", 3, "0.70", "11/29/2026", "FR", "EUR", "6111111111"),
    ].joined(separator: "\n") + "\n"

    @Test func pathNeedsADigitVendor() {
        let d = ISO8601DateFormatter().date(from: "2026-11-28T20:00:00Z")!
        #expect(AppStoreSales.path(vendor: "85012345", day: d)!.contains("filter[vendorNumber]=85012345&filter[reportDate]=2026-11-28"))
        #expect(AppStoreSales.path(vendor: "85012345&x=1", day: d) == nil)
    }

    @Test func gunzipsRealGzip() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "sales-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Self.tsv.write(to: dir.appending(path: "r.txt"), atomically: true, encoding: .utf8)
        _ = try await LocalShell().run("gzip -n '\(dir.appending(path: "r.txt").path)'", timeout: .seconds(10))
        let gz = try Data(contentsOf: dir.appending(path: "r.txt.gz"))
        #expect(gz.prefix(2) == Data([0x1f, 0x8b]))
        #expect(String(decoding: try #require(AppStoreSales.gunzip(gz)), as: UTF8.self) == Self.tsv)
    }

    @Test func summarizes() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let rows = AppStoreSales.parse(Self.tsv)
        #expect(rows.count == 6)
        let s = AppStoreSales.summarize(rows, calendar: cal)
        #expect(s.currency == "EUR")
        #expect(s.days.map(\.downloads) == [17, 10])          // 12 + 5 (updates left out), then 7 + 3
        #expect(s.downloads == 27)
        #expect(abs(s.proceeds - (2 * 3.50 + 3 * 0.70)) < 0.001)   // EUR only
        let deckhand = s.apps.first { $0.id == "6832730518" }!
        #expect(deckhand.name == "Deckhand" && deckhand.downloads == 24 && abs(deckhand.proceeds - 7.0) < 0.001)   // in-app purchase counts for its app
        #expect(s.countries.first?.id == "DE" && s.countries.first?.downloads == 19)
        #expect(AppStoreSales.weekly(s.days, calendar: cal).map(\.downloads).reduce(0, +) == 27)
    }

    @Test func emptyOrBroken() {
        #expect(AppStoreSales.parse("").isEmpty)
        #expect(AppStoreSales.parse("not\ta\treport").isEmpty)
        #expect(AppStoreSales.summarize([]).downloads == 0)
    }
}
