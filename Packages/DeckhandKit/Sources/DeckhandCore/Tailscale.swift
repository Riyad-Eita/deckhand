import Foundation

/// The machines in the user's tailnet, from the Tailscale API, as suggestions for new servers.
public enum Tailscale {
    /// An API access token (`tskey-api-…`) or an OAuth client (`devices:core:read` is enough).
    public enum Credential: Codable, Sendable, Equatable {
        case token(String)
        case oauth(clientID: String, secret: String)

        /// Rough shape check before anything goes over the network.
        public var looksValid: Bool {
            switch self {
            case .token(let t): t.count >= 20 && !t.contains(where: \.isWhitespace)
            case .oauth(let id, let secret): id.count >= 6 && secret.count >= 20 && !(id + secret).contains(where: \.isWhitespace)
            }
        }
    }

    public struct Device: Sendable, Hashable, Identifiable {
        public var id: String
        /// The MagicDNS name, e.g. `web-1.tail1234.ts.net` (no trailing dot).
        public var dnsName: String
        public var hostname: String
        public var os: String
        public var addresses: [String]
        public var lastSeen: Date?
        /// nil when the API didn't say (older keys, `fields=default`).
        public var online: Bool?
        public var tags: [String]

        public init(id: String, dnsName: String, hostname: String, os: String, addresses: [String],
                    lastSeen: Date? = nil, online: Bool? = nil, tags: [String] = []) {
            self.id = id; self.dnsName = dnsName; self.hostname = hostname; self.os = os
            self.addresses = addresses; self.lastSeen = lastSeen; self.online = online; self.tags = tags
        }

        /// The address a new server gets: the MagicDNS name, or the Tailscale IPv4 when MagicDNS is off.
        public var host: String {
            if !dnsName.isEmpty { return dnsName }
            return addresses.first { !$0.contains(":") } ?? addresses.first ?? hostname
        }

        /// A short server name: the machine name as the tailnet shows it.
        public var suggestedName: String {
            let first = dnsName.split(separator: ".").first.map(String.init) ?? ""
            return first.isEmpty ? hostname : first
        }

        /// Phones and tablets don't run an SSH server; they're listed apart.
        public var isServerLike: Bool { !["ios", "android", "tvos"].contains(os.lowercased()) }

        /// The SF Symbol for the operating system.
        public var symbol: String {
            switch os.lowercased() {
            case "linux": "server.rack"
            case "macos": "desktopcomputer"
            case "windows": "pc"
            case "ios", "android": "iphone"
            case "tvos": "appletv"
            default: "network"
            }
        }

        /// True when this device is already one of the user's servers (by MagicDNS name, short name or Tailscale IP).
        public func matches(host other: String) -> Bool {
            let h = other.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            guard !h.isEmpty else { return false }
            return h == dnsName.lowercased() || h == suggestedName.lowercased() || addresses.contains(h)
        }
    }

    public struct Failure: LocalizedError, Sendable, Equatable {
        public var message: String
        public init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    public static let api = URL(string: "https://api.tailscale.com/api/v2/")!
    public static let keysPage = URL(string: "https://login.tailscale.com/admin/settings/keys")!
    public static let oauthPage = URL(string: "https://login.tailscale.com/admin/settings/trust-credentials")!

    public struct Client: Sendable {
        var credential: Credential
        var send: CloudSend

        public init(_ credential: Credential, send: @escaping CloudSend) {
            self.credential = credential; self.send = send
        }

        /// All devices of the tailnet the key belongs to: servers first, online first, then by name.
        public func devices() async throws -> [Device] {
            let token = try await accessToken()
            var r = URLRequest(url: URL(string: "tailnet/-/devices?fields=all", relativeTo: Tailscale.api)!.absoluteURL, timeoutInterval: 30)
            r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            r.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, status) = try await send(r)
            guard (200..<300).contains(status) else { throw Tailscale.error(status: status, data: data) }
            guard let json = try? JSONValue.parse(data) else { throw Failure(String(localized: "Tailscale sent an answer Deckhand can't read.")) }
            return Tailscale.sorted(Tailscale.parseDevices(json))
        }

        /// An API token is used as is; an OAuth client trades its secret for a short-lived token first.
        func accessToken() async throws -> String {
            switch credential {
            case .token(let t): return t
            case .oauth(let id, let secret):
                var r = URLRequest(url: URL(string: "oauth/token", relativeTo: Tailscale.api)!.absoluteURL, timeoutInterval: 30)
                r.httpMethod = "POST"
                r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                r.httpBody = Data(Tailscale.form(["client_id": id, "client_secret": secret, "grant_type": "client_credentials"]).utf8)
                let (data, status) = try await send(r)
                guard (200..<300).contains(status) else { throw Tailscale.error(status: status, data: data) }
                guard let token = (try? JSONValue.parse(data))?["access_token"]?.stringValue, !token.isEmpty else {
                    throw Failure(String(localized: "Tailscale didn't hand out a token for this OAuth client."))
                }
                return token
            }
        }
    }

    static func form(_ fields: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return fields.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&")
    }

    static func error(status: Int, data: Data) -> Failure {
        let detail = (try? JSONValue.parse(data))?["message"]?.stringValue ?? ""
        switch status {
        case 401: return Failure(String(localized: "Tailscale didn't accept the key. It may have expired.").appendingDetail(detail))
        case 403: return Failure(String(localized: "The key can't read devices. Give it the devices:core:read scope.").appendingDetail(detail))
        case 429: return Failure(String(localized: "Tailscale is rate limiting. Try again in a minute."))
        default: return Failure(detail.isEmpty ? String(localized: "Tailscale answered with status \(status).") : detail)
        }
    }

    public static func parseDevices(_ json: JSONValue) -> [Device] {
        let iso = ISO8601DateFormatter()
        return (json["devices"]?.arrayValue ?? []).compactMap { d in
            guard let id = d["nodeId"]?.stringValue ?? d["id"]?.stringValue else { return nil }
            let name = (d["name"]?.stringValue ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "."))
            let hostname = d["hostname"]?.stringValue ?? ""
            guard !name.isEmpty || !hostname.isEmpty else { return nil }
            if d["authorized"]?.boolValue == false { return nil }   // not admitted to the tailnet: can't be reached
            return Device(id: id, dnsName: name, hostname: hostname, os: d["os"]?.stringValue ?? "",
                          addresses: (d["addresses"]?.arrayValue ?? []).compactMap(\.stringValue),
                          lastSeen: d["lastSeen"]?.stringValue.flatMap { iso.date(from: $0) },
                          online: d["connectedToControl"]?.boolValue,
                          tags: (d["tags"]?.arrayValue ?? []).compactMap(\.stringValue))
        }
    }

    public static func sorted(_ devices: [Device]) -> [Device] {
        devices.sorted {
            if $0.isServerLike != $1.isServerLike { return $0.isServerLike }
            if ($0.online ?? false) != ($1.online ?? false) { return $0.online ?? false }
            return $0.suggestedName.localizedStandardCompare($1.suggestedName) == .orderedAscending
        }
    }
}

private extension String {
    func appendingDetail(_ detail: String) -> String { detail.isEmpty ? self : self + " (" + detail + ")" }
}
