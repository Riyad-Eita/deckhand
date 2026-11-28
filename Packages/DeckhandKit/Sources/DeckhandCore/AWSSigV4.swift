import CryptoKit
import Foundation

/// AWS Signature Version 4 for the few AWS calls Deckhand makes (Lightsail). Signs a request in place.
public enum AWSSigV4 {
    public struct Credentials: Sendable, Hashable, Codable {
        public var accessKeyID: String
        public var secretAccessKey: String
        public var region: String
        public init(accessKeyID: String, secretAccessKey: String, region: String) {
            self.accessKeyID = accessKeyID; self.secretAccessKey = secretAccessKey; self.region = region
        }
    }

    static func amzDate(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return f.string(from: date)
    }

    static func hex(_ bytes: some Sequence<UInt8>) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

    static func hmac(_ key: Data, _ text: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: SymmetricKey(data: key)))
    }

    /// RFC 3986 encoding the way SigV4 wants it (everything but unreserved characters).
    static func encode(_ s: String) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")
        return s.addingPercentEncoding(withAllowedCharacters: unreserved) ?? s
    }

    /// Adds `X-Amz-Date` and `Authorization` to `request`. All headers already on the request are signed, plus `host`.
    public static func sign(_ request: inout URLRequest, credentials: Credentials, service: String, date: Date = Date()) {
        guard let url = request.url, let host = url.host else { return }
        let stamp = amzDate(date)
        let day = String(stamp.prefix(8))
        request.setValue(stamp, forHTTPHeaderField: "X-Amz-Date")

        var headers: [String: String] = ["host": url.port.map { "\(host):\($0)" } ?? host]
        for (k, v) in request.allHTTPHeaderFields ?? [:] {
            headers[k.lowercased()] = v.trimmingCharacters(in: .whitespaces)
                .split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        }
        let names = headers.keys.sorted()
        let signedHeaders = names.joined(separator: ";")
        let canonicalHeaders = names.map { "\($0):\(headers[$0]!)\n" }.joined()

        let path = url.path.isEmpty ? "/" : url.path.split(separator: "/", omittingEmptySubsequences: false).map { encode(String($0)) }.joined(separator: "/")
        let items: [URLQueryItem] = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let pairs: [(String, String)] = items.map { (encode($0.name), encode($0.value ?? "")) }
        let sorted = pairs.sorted { (a: (String, String), b: (String, String)) -> Bool in a.0 == b.0 ? a.1 < b.1 : a.0 < b.0 }
        let query = sorted.map { "\($0.0)=\($0.1)" }.joined(separator: "&")
        let payloadHash = hex(SHA256.hash(data: request.httpBody ?? Data()))
        let canonical = [request.httpMethod ?? "GET", path, query, canonicalHeaders, signedHeaders, payloadHash].joined(separator: "\n")

        let scope = "\(day)/\(credentials.region)/\(service)/aws4_request"
        let toSign = ["AWS4-HMAC-SHA256", stamp, scope, hex(SHA256.hash(data: Data(canonical.utf8)))].joined(separator: "\n")
        var key = hmac(Data("AWS4\(credentials.secretAccessKey)".utf8), day)
        for part in [credentials.region, service, "aws4_request"] { key = hmac(key, part) }
        let signature = hex(hmac(key, toSign))
        request.setValue("AWS4-HMAC-SHA256 Credential=\(credentials.accessKeyID)/\(scope), SignedHeaders=\(signedHeaders), Signature=\(signature)",
                         forHTTPHeaderField: "Authorization")
    }
}
