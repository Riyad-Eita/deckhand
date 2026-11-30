import Compression
import Foundation

/// Downloads and proceeds from App Store Connect's daily sales reports (Sales and Trends, summary): per day, per app and
/// per country. Needs the account's vendor number and an API key with access to sales reports.
public enum AppStoreSales {
    public struct Row: Sendable, Hashable {
        public var date: Date
        public var appID: String
        public var title: String
        public var country: String
        /// Apple's product type: 1, 1F, 1T, F1 … first downloads; 7, 7F, 7T, F7 … updates; IA*, IAY … in-app purchases.
        public var productType: String
        public var units: Int
        /// Proceeds per unit in `currency`.
        public var proceeds: Double
        public var currency: String
        public var parentID: String
    }

    public static let downloadTypes: Set<String> = ["1", "1F", "1T", "1E", "1EP", "1EU", "F1", "3", "3F", "F3"]
    public static let updateTypes: Set<String> = ["7", "7F", "7T", "F7"]

    /// The request path for one day's summary report.
    public static func path(vendor: String, day: Date) -> String? {
        guard !vendor.isEmpty, vendor.allSatisfy(\.isNumber) else { return nil }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "America/Los_Angeles")
        return "/v1/salesReports?filter[frequency]=DAILY&filter[reportType]=SALES&filter[reportSubType]=SUMMARY&filter[version]=1_1"
            + "&filter[vendorNumber]=\(vendor)&filter[reportDate]=\(f.string(from: day))"
    }

    /// Reports come gzip-compressed.
    public static func gunzip(_ data: Data) -> Data? {
        let b = [UInt8](data)
        guard b.count > 18, b[0] == 0x1f, b[1] == 0x8b, b[2] == 8 else { return data.isEmpty ? nil : data }   // not gzip: as is
        let flags = b[3]
        var i = 10
        if flags & 4 != 0 { guard i + 2 <= b.count else { return nil }; i += 2 + Int(b[i]) | Int(b[i + 1]) << 8 }
        if flags & 8 != 0 { while i < b.count && b[i] != 0 { i += 1 }; i += 1 }
        if flags & 16 != 0 { while i < b.count && b[i] != 0 { i += 1 }; i += 1 }
        if flags & 2 != 0 { i += 2 }
        guard i < b.count - 8 else { return nil }
        let deflated = Array(b[i..<(b.count - 8)])
        let size = Int(b[b.count - 4]) | Int(b[b.count - 3]) << 8 | Int(b[b.count - 2]) << 16 | Int(b[b.count - 1]) << 24
        var out = [UInt8](repeating: 0, count: max(size, 64))
        let n = deflated.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                compression_decode_buffer(dst.baseAddress!, dst.count, src.baseAddress!, src.count, nil, COMPRESSION_ZLIB)
            }
        }
        return n > 0 ? Data(out.prefix(n)) : nil
    }

    public static func parse(_ tsv: String) -> [Row] {
        var lines = tsv.split(whereSeparator: \.isNewline).map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
        guard !lines.isEmpty else { return [] }
        let header = lines.removeFirst()
        func col(_ name: String) -> Int? { header.firstIndex(of: name) }
        guard let units = col("Units"), let type = col("Product Type Identifier"), let begin = col("Begin Date") else { return [] }
        let f = DateFormatter(); f.dateFormat = "MM/dd/yyyy"; f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "America/Los_Angeles")
        let title = col("Title"), app = col("Apple Identifier"), country = col("Country Code"), proceeds = col("Developer Proceeds"),
            currency = col("Currency of Proceeds"), parent = col("Parent Identifier")
        return lines.compactMap { c in
            func v(_ i: Int?) -> String { i.flatMap { $0 < c.count ? c[$0] : nil }?.trimmingCharacters(in: .whitespaces) ?? "" }
            guard c.count > max(units, type, begin), let date = f.date(from: v(begin)) else { return nil }
            return Row(date: date, appID: v(app), title: v(title), country: v(country), productType: v(type), units: Int(Double(v(units)) ?? 0),
                       proceeds: Double(v(proceeds)) ?? 0, currency: v(currency), parentID: v(parent))
        }
    }

    public struct Summary: Sendable, Hashable {
        public struct Day: Sendable, Hashable, Identifiable { public var day: Date; public var downloads: Int; public var proceeds: Double; public var id: Date { day } }
        public struct Item: Sendable, Hashable, Identifiable { public var id: String; public var name: String; public var downloads: Int; public var proceeds: Double }
        public var days: [Day]
        public var apps: [Item]
        public var countries: [Item]
        /// The currency proceeds are shown in (the most common one); others are left out of the totals.
        public var currency: String
        public var downloads: Int { days.reduce(0) { $0 + $1.downloads } }
        public var proceeds: Double { days.reduce(0) { $0 + $1.proceeds } }
    }

    /// Downloads (first-time) and proceeds per day, app (in-app purchases count for their parent app) and country.
    public static func summarize(_ rows: [Row], calendar: Calendar = .current) -> Summary {
        let currency = Dictionary(grouping: rows.filter { $0.proceeds != 0 }, by: \.currency).max { $0.value.count < $1.value.count }?.key ?? "USD"
        var byDay: [Date: (Int, Double)] = [:], byApp: [String: (String, Int, Double)] = [:], byCountry: [String: (Int, Double)] = [:]
        for r in rows {
            let d = calendar.startOfDay(for: r.date)
            let dl = downloadTypes.contains(r.productType) ? r.units : 0
            let money = r.currency == currency ? r.proceeds * Double(r.units) : 0
            byDay[d, default: (0, 0)].0 += dl; byDay[d, default: (0, 0)].1 += money
            let appKey = r.parentID.isEmpty ? r.appID : r.parentID
            let name = r.parentID.isEmpty ? r.title : (byApp[appKey]?.0 ?? r.title)
            byApp[appKey, default: (name, 0, 0)].1 += dl; byApp[appKey, default: (name, 0, 0)].2 += money
            if r.parentID.isEmpty { byApp[appKey]?.0 = r.title }
            byCountry[r.country, default: (0, 0)].0 += dl; byCountry[r.country, default: (0, 0)].1 += money
        }
        return Summary(
            days: byDay.map { Summary.Day(day: $0.key, downloads: $0.value.0, proceeds: $0.value.1) }.sorted { $0.day < $1.day },
            apps: byApp.map { Summary.Item(id: $0.key, name: $0.value.0, downloads: $0.value.1, proceeds: $0.value.2) }.sorted { ($0.downloads, $0.proceeds) > ($1.downloads, $1.proceeds) },
            countries: byCountry.map { Summary.Item(id: $0.key, name: $0.key, downloads: $0.value.0, proceeds: $0.value.1) }.sorted { ($0.downloads, $0.proceeds) > ($1.downloads, $1.proceeds) },
            currency: currency)
    }

    /// Weeks (starting Monday) for the weekly chart.
    public static func weekly(_ days: [Summary.Day], calendar: Calendar = .current) -> [Summary.Day] {
        var cal = calendar; cal.firstWeekday = 2
        let grouped = Dictionary(grouping: days) { cal.dateInterval(of: .weekOfYear, for: $0.day)?.start ?? $0.day }
        return grouped.map { Summary.Day(day: $0.key, downloads: $0.value.reduce(0) { $0 + $1.downloads }, proceeds: $0.value.reduce(0) { $0 + $1.proceeds }) }
            .sorted { $0.day < $1.day }
    }
}

extension AppStoreConnect.Client {
    /// One day's sales report rows; an empty list when Apple has no report for that day (404 "no data").
    public func sales(vendor: String, day: Date) async throws -> [AppStoreSales.Row] {
        guard let path = AppStoreSales.path(vendor: vendor, day: day) else { throw AppStoreConnect.Failure.http(0, "Vendor number: digits only.") }
        do {
            let data = try await send("GET", path)
            guard let raw = AppStoreSales.gunzip(data) else { return [] }
            return AppStoreSales.parse(String(decoding: raw, as: UTF8.self))
        } catch AppStoreConnect.Failure.http(404, _) { return [] }
    }
}
