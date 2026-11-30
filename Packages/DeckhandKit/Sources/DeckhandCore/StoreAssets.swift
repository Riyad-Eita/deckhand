import Foundation

/// App Store material made from a running app: screenshots framed with a caption at the sizes App Store Connect
/// takes, and the listing texts in several languages, written by the user's model within Apple's limits.
public enum StoreAssets {
    /// Screenshot sizes App Store Connect accepts for the largest devices (it scales them down for the rest).
    public enum Canvas: String, CaseIterable, Sendable, Identifiable {
        case iPhone, iPad
        public var id: String { rawValue }
        public var size: (width: Int, height: Int) {
            switch self {
            case .iPhone: (1320, 2868)   // 6.9-inch display
            case .iPad: (2064, 2752)     // 13-inch display
            }
        }
        public var title: String {
            switch self {
            case .iPhone: "iPhone 6.9\""
            case .iPad: "iPad 13\""
            }
        }
        public static func forDevice(named name: String) -> Canvas { name.hasPrefix("iPad") ? .iPad : .iPhone }
    }

    /// Character limits of an App Store listing.
    public enum Limit {
        public static let name = 30, subtitle = 30, promotional = 170, keywords = 100, description = 4000, caption = 40
    }

    public struct Listing: Sendable, Hashable, Codable, Identifiable {
        public var language: String
        public var name: String
        public var subtitle: String
        public var promotional: String
        public var description: String
        public var keywords: String
        public var id: String { language }

        public init(language: String, name: String, subtitle: String, promotional: String, description: String, keywords: String) {
            self.language = language; self.name = name; self.subtitle = subtitle
            self.promotional = promotional; self.description = description; self.keywords = keywords
        }

        /// Fields over Apple's limits, by name.
        public var tooLong: [String] {
            var out: [String] = []
            if name.count > Limit.name { out.append("name") }
            if subtitle.count > Limit.subtitle { out.append("subtitle") }
            if promotional.count > Limit.promotional { out.append("promotional") }
            if description.count > Limit.description { out.append("description") }
            if keywords.count > Limit.keywords { out.append("keywords") }
            return out
        }
    }

    /// Languages offered for the listing (App Store locale codes) with their English names.
    public static let languages: [(code: String, name: String)] = [
        ("en-US", "English (U.S.)"), ("de-DE", "German"), ("fr-FR", "French"), ("es-ES", "Spanish (Spain)"),
        ("it", "Italian"), ("pt-BR", "Portuguese (Brazil)"), ("nl-NL", "Dutch"), ("ja", "Japanese"),
        ("ko", "Korean"), ("zh-Hans", "Chinese (Simplified)"),
    ]

    public static let system = """
        You write App Store listings. Answer with JSON only: an object whose keys are the requested locale codes, each \
        holding "name", "subtitle", "promotional", "description" and "keywords". Write each language natively, not as a \
        word-for-word translation. Limits in characters: name 30, subtitle 30, promotional 170, keywords 100 \
        (comma-separated, no spaces after commas, no words already in the name), description up to 4000 (short \
        paragraphs, no markdown). Don't mention prices, other platforms, "best" or "#1", or anything the app doesn't do.
        """

    public static func prompt(app: String, about: String, languages: [String]) -> String {
        "App: \(app)\nWhat it does: \(about)\nLocales: \(languages.joined(separator: ", "))"
    }

    /// The model's JSON → listings in the order asked for. Text around the JSON (or a ```json fence) is ignored.
    public static func parse(_ reply: String, languages: [String]) -> [Listing] {
        guard let start = reply.firstIndex(of: "{"), let end = reply.lastIndex(of: "}"), start < end,
              let json = try? JSONValue.parse(Data(reply[start...end].utf8)) else { return [] }
        return languages.compactMap { code in
            guard let l = json[code] else { return nil }
            func s(_ k: String) -> String { (l[k]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
            let keywords = s("keywords").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ",")
            return Listing(language: code, name: s("name"), subtitle: s("subtitle"), promotional: s("promotional"),
                           description: s("description"), keywords: keywords)
        }
    }

    /// File name for an exported screenshot: `01-iphone-en-US.png`.
    public static func fileName(index: Int, canvas: Canvas, language: String) -> String {
        String(format: "%02d", index + 1) + "-\(canvas.rawValue.lowercased())-\(language).png"
    }
}
