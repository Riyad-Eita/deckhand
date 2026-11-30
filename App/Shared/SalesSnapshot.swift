import Foundation

/// The last sales numbers, shared with the home-screen widget through the app group. Numbers only, no keys.
struct SalesSnapshot: Codable, Hashable, Sendable {
    struct Day: Codable, Hashable, Sendable { var day: Date; var downloads: Int }
    var updated: Date
    var currency: String
    var downloads7: Int
    var proceeds7: Double
    /// Up to 14 days, oldest first.
    var days: [Day]

    static let widgetKind = "Sales"
    static var fileURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: ServerSnapshots.appGroup)?.appending(path: "sales.json")
    }
    static func load() -> SalesSnapshot? {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SalesSnapshot.self, from: data)
    }
    func save() {
        guard let url = Self.fileURL, let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
