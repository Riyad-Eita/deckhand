import CryptoKit
import Foundation

/// S3-compatible object storage — Amazon S3, Cloudflare R2, Backblaze B2 or any S3 endpoint (MinIO…): buckets,
/// folders and files, upload, download, delete, and presigned share links. Signed with SigV4.
public enum ObjectStorage {
    public enum Provider: String, Codable, Sendable, CaseIterable, Identifiable {
        case aws, r2, b2, other
        public var id: String { rawValue }
        public var displayName: String {
            switch self {
            case .aws: "Amazon S3"
            case .r2: "Cloudflare R2"
            case .b2: "Backblaze B2"
            case .other: "Other S3 service"
            }
        }
    }

    public struct Account: Codable, Sendable, Hashable, Identifiable {
        public var id = UUID()
        public var name: String
        public var provider: Provider
        /// AWS / B2: the region (`eu-central-1`, `us-west-004`); R2: the account id; other: the endpoint URL.
        public var location: String
        /// Other S3 services: the region they expect (often `us-east-1`).
        public var region: String
        public var keyID: String
        public var secret: String

        public init(name: String, provider: Provider, location: String, region: String = "", keyID: String, secret: String) {
            self.name = name; self.provider = provider; self.location = location; self.region = region
            self.keyID = keyID; self.secret = secret
        }

        public var endpoint: URL? {
            let l = location.trimmingCharacters(in: .whitespaces)
            switch provider {
            case .aws: return URL(string: "https://s3.\(l).amazonaws.com")
            case .r2: return l.range(of: "^[A-Za-z0-9]{8,64}$", options: .regularExpression) == nil ? nil : URL(string: "https://\(l).r2.cloudflarestorage.com")
            case .b2: return URL(string: "https://s3.\(l).backblazeb2.com")
            case .other:
                guard let u = URL(string: l), let s = u.scheme, ["https", "http"].contains(s), u.host != nil else { return nil }
                return u
            }
        }

        public var signingRegion: String {
            switch provider {
            case .aws, .b2: location.trimmingCharacters(in: .whitespaces)
            case .r2: "auto"
            case .other: region.isEmpty ? "us-east-1" : region
            }
        }

        public var isValid: Bool {
            !name.trimmingCharacters(in: .whitespaces).isEmpty && endpoint != nil && keyID.count >= 4 && secret.count >= 8
                && (provider == .other || provider == .r2 || location.range(of: "^[a-z0-9-]{4,30}$", options: .regularExpression) != nil)
        }
    }

    public struct Object: Sendable, Hashable, Identifiable {
        public var key: String
        public var size: Int64
        public var modified: Date?
        public var id: String { key }
        public var name: String { String(key.split(separator: "/").last ?? Substring(key)) }
    }

    public struct Listing: Sendable, Hashable {
        public var folders: [String]
        public var objects: [Object]
        /// More to load (pass to `list` as `after`).
        public var next: String?
    }

    public struct Failure: LocalizedError, Sendable, Equatable {
        public var message: String
        public init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    public struct Client: Sendable {
        public var account: Account
        var send: CloudSend
        /// A bucket's own region, learned from an AWS redirect.
        var regionOverride: String?

        public init(_ account: Account, send: @escaping CloudSend) { self.account = account; self.send = send }

        var credentials: AWSSigV4.Credentials {
            AWSSigV4.Credentials(accessKeyID: account.keyID, secretAccessKey: account.secret, region: regionOverride ?? account.signingRegion)
        }

        /// Path-style URL: endpoint/bucket/key (works with every S3 service; AWS keeps it for buckets without dots too).
        func url(bucket: String?, key: String? = nil, query: [URLQueryItem] = []) -> URL {
            var base = account.endpoint!
            if let r = regionOverride, account.provider == .aws { base = URL(string: "https://s3.\(r).amazonaws.com")! }
            var comps = URLComponents(url: base, resolvingAgainstBaseURL: false)!
            var path = comps.percentEncodedPath.hasSuffix("/") ? String(comps.percentEncodedPath.dropLast()) : comps.percentEncodedPath
            if let bucket { path += "/" + AWSSigV4.encode(bucket) }
            if let key { path += "/" + key.split(separator: "/", omittingEmptySubsequences: false).map { AWSSigV4.encode(String($0)) }.joined(separator: "/") }
            comps.percentEncodedPath = path.isEmpty ? "/" : path
            if !query.isEmpty {
                comps.percentEncodedQuery = query.map { "\(AWSSigV4.encode($0.name))=\(AWSSigV4.encode($0.value ?? ""))" }.joined(separator: "&")
            }
            return comps.url!
        }

        func signed(_ url: URL, method: String = "GET", body: Data? = nil, contentType: String? = nil, date: Date = Date()) -> URLRequest {
            var r = URLRequest(url: url, timeoutInterval: body == nil ? 60 : 600)
            r.httpMethod = method
            r.httpBody = body
            if let contentType { r.setValue(contentType, forHTTPHeaderField: "Content-Type") }
            r.setValue(AWSSigV4.hex(SHA256.hash(data: body ?? Data())), forHTTPHeaderField: "x-amz-content-sha256")
            AWSSigV4.sign(&r, credentials: credentials, service: "s3", date: date)
            return r
        }

        /// Sends; on an AWS "wrong region" answer it retries once in the bucket's region.
        func call(_ make: (Client) -> URLRequest) async throws -> (Data, Client) {
            let (data, status) = try await send(make(self))
            if (200..<300).contains(status) { return (data, self) }
            let e = ObjectStorage.parseError(data)
            if regionOverride == nil, let region = e.region, region != account.signingRegion {
                var c = self; c.regionOverride = region
                let (d2, s2) = try await send(make(c))
                if (200..<300).contains(s2) { return (d2, c) }
                throw ObjectStorage.failure(status: s2, data: d2)
            }
            throw ObjectStorage.failure(status: status, data: data)
        }

        public func buckets() async throws -> [String] {
            let (data, _) = try await call { $0.signed($0.url(bucket: nil)) }
            return ObjectStorage.parseBuckets(data)
        }

        /// One folder level of `bucket` under `prefix` (ending in `/`, or empty for the top).
        public func list(bucket: String, prefix: String, after: String? = nil) async throws -> (Listing, Client) {
            var q = [URLQueryItem(name: "list-type", value: "2"), URLQueryItem(name: "delimiter", value: "/"),
                     URLQueryItem(name: "prefix", value: prefix), URLQueryItem(name: "max-keys", value: "500")]
            if let after { q.append(URLQueryItem(name: "continuation-token", value: after)) }
            let (data, c) = try await call { $0.signed($0.url(bucket: bucket, query: q)) }
            return (ObjectStorage.parseListing(data, prefix: prefix), c)
        }

        public func download(bucket: String, key: String) async throws -> Data {
            try await call { $0.signed($0.url(bucket: bucket, key: key)) }.0
        }

        public func upload(bucket: String, key: String, data: Data, contentType: String) async throws {
            _ = try await call { $0.signed($0.url(bucket: bucket, key: key), method: "PUT", body: data, contentType: contentType) }
        }

        public func delete(bucket: String, key: String) async throws {
            _ = try await call { $0.signed($0.url(bucket: bucket, key: key), method: "DELETE") }
        }

        /// A link anyone can open to download the file until it expires (at most 7 days).
        public func shareLink(bucket: String, key: String, expires: Int, date: Date = Date()) -> URL? {
            AWSSigV4.presign(url(bucket: bucket, key: key), credentials: credentials, service: "s3", expires: expires, date: date)
        }
    }

    // MARK: XML

    struct XMLError { var code: String?; var message: String?; var region: String? }

    static func parseError(_ data: Data) -> XMLError {
        let t = XMLTree.parse(data)
        // AWS names the bucket's region directly, or only in the endpoint to use (`bucket.s3.eu-west-1.amazonaws.com`).
        let fromEndpoint = t.first("Endpoint").flatMap { e in
            e.firstMatch(of: /s3[.-]([a-z0-9-]+)\.amazonaws\.com/).map { String($0.output.1) }
        }
        return XMLError(code: t.first("Code"), message: t.first("Message"), region: t.first("Region") ?? fromEndpoint)
    }

    static func failure(status: Int, data: Data) -> Failure {
        let e = parseError(data)
        switch e.code {
        case "InvalidAccessKeyId", "SignatureDoesNotMatch", "AccessDenied", "Unauthorized":
            return Failure(String(localized: "The storage didn't accept the key.") + (e.message.map { " (\($0))" } ?? ""))
        case "NoSuchBucket": return Failure(String(localized: "There's no bucket with this name."))
        case "NoSuchKey": return Failure(String(localized: "The file isn't there any more."))
        default:
            if status == 403 { return Failure(String(localized: "The key isn't allowed to do this.") + (e.message.map { " (\($0))" } ?? "")) }
            return Failure(e.message ?? String(localized: "The storage answered with status \(status)."))
        }
    }

    static func parseBuckets(_ data: Data) -> [String] {
        XMLTree.parse(data).all("Name")
    }

    static func parseListing(_ data: Data, prefix: String) -> Listing {
        let t = XMLTree.parse(data)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let objects = t.groups("Contents").compactMap { g -> Object? in
            guard let key = g["Key"], key != prefix else { return nil }   // the folder's own marker object
            let date = g["LastModified"].flatMap { iso.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) }
            return Object(key: key, size: Int64(g["Size"] ?? "") ?? 0, modified: date)
        }
        let folders = t.groups("CommonPrefixes").compactMap { $0["Prefix"] }
        let truncated = t.first("IsTruncated") == "true"
        return Listing(folders: folders, objects: objects, next: truncated ? t.first("NextContinuationToken") : nil)
    }
}

/// A flat view of a small XML document: every element's text, and the children of repeated groups.
struct XMLTree {
    var values: [(String, String)] = []
    var groupsByName: [String: [[String: String]]] = [:]

    func first(_ name: String) -> String? { values.first { $0.0 == name }?.1 }
    func all(_ name: String) -> [String] { values.filter { $0.0 == name }.map(\.1) }
    func groups(_ name: String) -> [[String: String]] { groupsByName[name] ?? [] }

    static func parse(_ data: Data) -> XMLTree {
        let d = Delegate()
        let p = XMLParser(data: data)
        p.delegate = d
        p.parse()
        return d.tree
    }

    final class Delegate: NSObject, XMLParserDelegate {
        var tree = XMLTree()
        var stack: [String] = []
        var text = ""
        var group: (name: String, depth: Int, fields: [String: String])?
        static let groupNames: Set<String> = ["Contents", "CommonPrefixes", "Bucket"]

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            stack.append(name)
            text = ""
            if Self.groupNames.contains(name), group == nil { group = (name, stack.count, [:]) }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let g = group, g.depth == stack.count, g.name == name {
                tree.groupsByName[name, default: []].append(g.fields)
                group = nil
            } else {
                if group != nil { group!.fields[name] = value }
                tree.values.append((name, value))
            }
            stack.removeLast()
            text = ""
        }
    }
}
