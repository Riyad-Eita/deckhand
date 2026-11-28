import Foundation

/// DNS records at Cloudflare with an API token (Zone → DNS → Edit): zones, records, and add / edit / delete with
/// the record's content checked first. Talks to Cloudflare from the phone; the token stays in the Keychain.
public enum CloudflareDNS {
    public static let api = URL(string: "https://api.cloudflare.com/client/v4/")!
    public static let tokenPage = URL(string: "https://dash.cloudflare.com/profile/api-tokens")!

    public struct Zone: Sendable, Hashable, Identifiable {
        public var id: String
        public var name: String
        public var status: String
    }

    public struct Record: Sendable, Hashable, Identifiable {
        public var id: String
        public var type: String
        public var name: String
        public var content: String
        public var ttl: Int
        public var proxied: Bool
        public var priority: Int?
        public init(id: String = "", type: String, name: String, content: String, ttl: Int = 1, proxied: Bool = false, priority: Int? = nil) {
            self.id = id; self.type = type; self.name = name; self.content = content; self.ttl = ttl; self.proxied = proxied; self.priority = priority
        }
    }

    public static let types = ["A", "AAAA", "CNAME", "TXT", "MX", "CAA", "SRV", "NS"]
    /// Types Cloudflare can put behind its proxy.
    static let proxiable: Set<String> = ["A", "AAAA", "CNAME"]

    public struct APIError: LocalizedError, Sendable {
        public var message: String
        public var errorDescription: String? { message }
    }

    // MARK: Requests

    static func request(_ path: String, token: String, method: String = "GET", body: JSONValue? = nil, query: [URLQueryItem] = []) -> URLRequest {
        var c = URLComponents(url: api.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { c.queryItems = query }
        var r = URLRequest(url: c.url!, timeoutInterval: 20)
        r.httpMethod = method
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body { r.setValue("application/json", forHTTPHeaderField: "Content-Type"); r.httpBody = Data(body.jsonString().utf8) }
        return r
    }

    public static func zonesRequest(token: String) -> URLRequest {
        request("zones", token: token, query: [URLQueryItem(name: "per_page", value: "50")])
    }

    public static func recordsRequest(zone: String, token: String) -> URLRequest {
        request("zones/\(zone)/dns_records", token: token, query: [URLQueryItem(name: "per_page", value: "500")])
    }

    static func body(_ r: Record) -> JSONValue {
        var o: [String: JSONValue] = ["type": .string(r.type), "name": .string(r.name), "content": .string(r.content), "ttl": .number(Double(r.ttl))]
        if proxiable.contains(r.type) { o["proxied"] = .bool(r.proxied) }
        if r.type == "MX" { o["priority"] = .number(Double(r.priority ?? 10)) }
        return .object(o)
    }

    public static func createRequest(zone: String, record: Record, token: String) -> URLRequest {
        request("zones/\(zone)/dns_records", token: token, method: "POST", body: body(record))
    }

    public static func updateRequest(zone: String, record: Record, token: String) -> URLRequest {
        request("zones/\(zone)/dns_records/\(record.id)", token: token, method: "PUT", body: body(record))
    }

    public static func deleteRequest(zone: String, record: String, token: String) -> URLRequest {
        request("zones/\(zone)/dns_records/\(record)", token: token, method: "DELETE")
    }

    // MARK: Answers

    /// The `result` of a Cloudflare answer, or its first error message.
    public static func result(_ data: Data) throws -> JSONValue {
        guard let json = try? JSONValue.parse(data) else { throw APIError(message: String(localized: "Cloudflare sent an answer Deckhand can't read.")) }
        guard json["success"]?.boolValue == true else {
            let e = json["errors"]?.arrayValue?.first
            let code = e?["code"]?.intValue
            if code == 10000 || code == 9109 { throw APIError(message: String(localized: "Cloudflare refused the token. It needs Zone → DNS → Edit for this zone.")) }
            throw APIError(message: e?["message"]?.stringValue ?? String(localized: "Cloudflare refused the request."))
        }
        return json["result"] ?? .null
    }

    public static func parseZones(_ data: Data) throws -> [Zone] {
        (try result(data).arrayValue ?? []).compactMap { z in
            guard let id = z["id"]?.stringValue, let name = z["name"]?.stringValue else { return nil }
            return Zone(id: id, name: name, status: z["status"]?.stringValue ?? "")
        }
    }

    public static func parseRecords(_ data: Data) throws -> [Record] {
        (try result(data).arrayValue ?? []).compactMap { r in
            guard let id = r["id"]?.stringValue, let type = r["type"]?.stringValue, let name = r["name"]?.stringValue else { return nil }
            return Record(id: id, type: type, name: name, content: r["content"]?.stringValue ?? "", ttl: r["ttl"]?.intValue ?? 1,
                          proxied: r["proxied"]?.boolValue ?? false, priority: r["priority"]?.intValue)
        }
        .sorted { ($0.name, $0.type) < ($1.name, $1.type) }
    }

    // MARK: Checks

    /// What is wrong with a record before it is sent, or nil.
    public static func validate(_ r: Record, zone: String) -> String? {
        let name = r.name.trimmingCharacters(in: .whitespaces).lowercased()
        if name.isEmpty { return String(localized: "Give the record a name (@ for the zone itself).") }
        if name != "@" && name != zone && !name.hasSuffix("." + zone) && name.contains(".") && !isHostname(name + "." + zone) {
            return String(localized: "That name isn't a valid host name.")
        }
        let c = r.content.trimmingCharacters(in: .whitespaces)
        if c.isEmpty { return String(localized: "The record needs content.") }
        switch r.type {
        case "A": if !isIPv4(c) { return String(localized: "An A record points to an IPv4 address, like 203.0.113.10.") }
        case "AAAA": if !isIPv6(c) { return String(localized: "An AAAA record points to an IPv6 address, like 2001:db8::1.") }
        case "CNAME", "NS": if !isHostname(c) { return String(localized: "This record points to a host name, like app.example.net.") }
            if r.type == "CNAME", name == "@" || name == zone, !r.proxied { return String(localized: "A CNAME at the zone itself only works behind Cloudflare's proxy.") }
        case "MX": if !isHostname(c) { return String(localized: "An MX record points to a mail server's host name.") }
            if let p = r.priority, !(0...65535).contains(p) { return String(localized: "The priority goes from 0 to 65535.") }
        case "TXT": if c.utf8.count > 2048 { return String(localized: "TXT content is limited to 2048 characters.") }
        default: break
        }
        if r.proxied && !proxiable.contains(r.type) { return String(localized: "Only A, AAAA and CNAME records can go through Cloudflare's proxy.") }
        if r.ttl != 1 && !(60...86400).contains(r.ttl) { return String(localized: "The TTL is Auto or between 60 and 86400 seconds.") }
        return nil
    }

    static func isIPv4(_ s: String) -> Bool {
        let p = s.split(separator: ".", omittingEmptySubsequences: false)
        return p.count == 4 && p.allSatisfy { $0.count <= 3 && !$0.isEmpty && $0.allSatisfy(\.isNumber) && Int($0)! <= 255 }
    }

    static func isIPv6(_ s: String) -> Bool {
        var a = in6_addr()
        return s.contains(":") && inet_pton(AF_INET6, s, &a) == 1
    }

    static func isHostname(_ s: String) -> Bool {
        let h = s.hasSuffix(".") ? String(s.dropLast()) : s
        let labels = h.split(separator: ".", omittingEmptySubsequences: false)
        return labels.count >= 2 && h.count <= 253 && labels.allSatisfy { l in
            !l.isEmpty && l.count <= 63 && !l.hasPrefix("-") && !l.hasSuffix("-")
                && l.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "*") }
        }
    }

    /// The full name Cloudflare expects ("www" in example.com → "www.example.com", "@" → the zone).
    public static func fullName(_ name: String, zone: String) -> String {
        let n = name.trimmingCharacters(in: .whitespaces).lowercased()
        if n == "@" || n.isEmpty || n == zone { return zone }
        return n.hasSuffix("." + zone) ? n : n + "." + zone
    }
}
