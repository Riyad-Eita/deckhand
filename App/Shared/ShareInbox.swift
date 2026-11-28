import Foundation

/// What the share extension hands to the app through the app group: the text and pictures someone shared, and which
/// server (and agent) should start a task with them. Also the server list the extension offers (names only).
enum ShareInbox {
    struct Item: Codable, Hashable, Identifiable {
        var id = UUID()
        var server: UUID
        var serverName: String
        /// "ownKey", "claudeCode" or "codex".
        var engine: String
        var text: String
        var images: [String] = []
        var created = Date()
    }

    struct ServerEntry: Codable, Hashable, Identifiable {
        var id: UUID
        var name: String
    }

    static let maxImages = 4

    static var folder: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: ServerSnapshots.appGroup)?.appending(path: "share-inbox")
    }
    static var serversFile: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: ServerSnapshots.appGroup)?.appending(path: "share-servers.json")
    }

    /// The app keeps this list current; the extension shows it (no addresses or logins, just names).
    static func saveServers(_ list: [ServerEntry]) {
        guard let url = serversFile, let data = try? JSONEncoder().encode(list) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func servers() -> [ServerEntry] {
        guard let url = serversFile, let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([ServerEntry].self, from: data)) ?? []
    }

    /// Puts an item (and its pictures, at most four) into the inbox.
    static func put(_ item: Item, images: [Data]) throws {
        guard let dir = folder else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var item = item
        item.images = []
        for (i, data) in images.prefix(maxImages).enumerated() {
            let name = "\(item.id.uuidString)-\(i).jpg"
            try data.write(to: dir.appending(path: name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            item.images.append(name)
        }
        try JSONEncoder().encode(item).write(to: dir.appending(path: "\(item.id.uuidString).json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Takes everything out of the inbox, oldest first (the files are removed).
    static func takeAll() -> [(item: Item, images: [Data])] {
        guard let dir = folder, let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        var out: [(Item, [Data])] = []
        for name in names where name.hasSuffix(".json") {
            let url = dir.appending(path: name)
            defer { try? FileManager.default.removeItem(at: url) }
            guard let data = try? Data(contentsOf: url), let item = try? JSONDecoder().decode(Item.self, from: data) else { continue }
            let images = item.images.compactMap { file -> Data? in
                let u = dir.appending(path: file)
                defer { try? FileManager.default.removeItem(at: u) }
                return try? Data(contentsOf: u)
            }
            out.append((item, images))
        }
        return out.sorted { $0.0.created < $1.0.created }
    }
}
