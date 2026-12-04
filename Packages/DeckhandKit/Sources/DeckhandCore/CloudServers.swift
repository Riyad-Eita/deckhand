import CryptoKit
import Foundation

/// Cloud servers at Hetzner, DigitalOcean and Amazon Lightsail: list, create, resize, snapshot and delete with the
/// user's own API token. Talks to the provider from the device; the token stays in the Keychain.
public enum CloudProvider: String, CaseIterable, Sendable, Codable, Identifiable {
    case hetzner, digitalOcean, lightsail
    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .hetzner: "Hetzner Cloud"
        case .digitalOcean: "DigitalOcean"
        case .lightsail: "Amazon Lightsail"
        }
    }

    /// Where the user makes a token.
    public var tokenPage: URL {
        switch self {
        case .hetzner: URL(string: "https://console.hetzner.cloud/projects")!
        case .digitalOcean: URL(string: "https://cloud.digitalocean.com/account/api/tokens")!
        case .lightsail: URL(string: "https://console.aws.amazon.com/iam/home#/security_credentials")!
        }
    }

    /// The user that logs in with the key on a fresh server.
    public var loginUser: String { self == .lightsail ? "ubuntu" : "root" }

    /// Lightsail can't change a running instance's plan (only through a snapshot and a new instance).
    public var canResize: Bool { self != .lightsail }

    public var keychainAccount: String { "cloud.\(rawValue)" }
}

public struct CloudServer: Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    /// Provider words, lowercased: running, off, starting, new, pending, stopped …
    public var status: String
    public var ipv4: String?
    public var ipv6: String?
    public var plan: String
    public var region: String
    public var summary: String

    public var isRunning: Bool { ["running", "active"].contains(status) }
    public var isBusy: Bool { ["initializing", "starting", "new", "pending", "migrating", "rebuilding", "stopping"].contains(status) }
}

public struct CloudPlan: Sendable, Hashable, Identifiable {
    public var id: String
    public var cpus: Int
    public var memoryGB: Double
    public var diskGB: Int
    public var monthly: Double?
    public var currency: String
    /// Regions it can be created in (empty = all).
    public var regions: [String]

    public var summary: String {
        let mem = memoryGB < 1 ? "\(Int(memoryGB * 1024)) MB" : memoryGB.formatted(.number.precision(.fractionLength(0...1))) + " GB"
        return "\(cpus) vCPU · \(mem) · \(diskGB) GB"
    }

    public var price: String? {
        monthly.map { $0.formatted(.currency(code: currency).precision(.fractionLength(2))) }
    }
}

public struct CloudRegion: Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
}

public struct CloudOptions: Sendable, Hashable {
    public var regions: [CloudRegion]
    public var plans: [CloudPlan]
    public func plans(in region: String) -> [CloudPlan] {
        plans.filter { $0.regions.isEmpty || $0.regions.contains(region) }.sorted { ($0.monthly ?? 0, $0.memoryGB) < ($1.monthly ?? 0, $1.memoryGB) }
    }
}

/// What a new server gets: the device's login key and a host key made on the device, so the very first connection
/// is already pinned (no "trust this server?" step).
public struct CloudNewServer: Sendable, Hashable {
    public var name: String
    public var region: String
    public var plan: String
    public var loginPublicKey: String
    public var hostPrivateKey: String
    public var hostPublicKey: String
    public init(name: String, region: String, plan: String, loginPublicKey: String, hostPrivateKey: String, hostPublicKey: String) {
        self.name = name; self.region = region; self.plan = plan
        self.loginPublicKey = loginPublicKey; self.hostPrivateKey = hostPrivateKey; self.hostPublicKey = hostPublicKey
    }

    /// cloud-init: install the host key made on the device and generate no other host keys.
    public var userData: String {
        let indented = hostPrivateKey.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "\n").map { "    " + $0 }.joined(separator: "\n")
        return """
        #cloud-config
        ssh_deletekeys: true
        ssh_genkeytypes: []
        ssh_keys:
          ed25519_private: |
        \(indented)
          ed25519_public: \(CloudNewServer.keyOnly(hostPublicKey))

        """
    }

    /// `type base64` without the comment — the form `pinnedHostKey` stores.
    public static func keyOnly(_ line: String) -> String {
        line.split(separator: " ").prefix(2).joined(separator: " ")
    }

    /// Hostnames the providers accept: letters, digits and dashes, starting with a letter or digit.
    public static func isValidName(_ name: String) -> Bool {
        let ok = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-")
        return !name.isEmpty && name.count <= 63 && name.unicodeScalars.allSatisfy(ok.contains) && !name.hasPrefix("-") && !name.hasSuffix("-")
    }
}

public struct CloudError: LocalizedError, Sendable, Equatable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Sends a request and returns body and status. The app passes URLSession; tests pass a fake.
public typealias CloudSend = @Sendable (URLRequest) async throws -> (Data, Int)

public struct CloudClient: Sendable {
    public enum Credential: Sendable {
        case token(String)
        case aws(AWSSigV4.Credentials)
    }

    public var provider: CloudProvider
    var credential: Credential
    var send: CloudSend
    /// How long to wait between polls of a running action.
    var pollInterval: Duration = .seconds(3)

    public init(provider: CloudProvider, credential: Credential, send: @escaping CloudSend) {
        self.provider = provider; self.credential = credential; self.send = send
    }

    public static func urlSession(_ request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    // MARK: Requests

    static let hetznerAPI = URL(string: "https://api.hetzner.cloud/v1/")!
    static let digitalOceanAPI = URL(string: "https://api.digitalocean.com/v2/")!
    static let ubuntu = (hetzner: "ubuntu-24.04", digitalOcean: "ubuntu-24-04-x64", lightsail: "ubuntu_24_04")

    func rest(_ path: String, method: String = "GET", body: JSONValue? = nil) -> URLRequest {
        let base = provider == .hetzner ? Self.hetznerAPI : Self.digitalOceanAPI
        var r = URLRequest(url: URL(string: path, relativeTo: base)!.absoluteURL, timeoutInterval: 30)
        r.httpMethod = method
        if case .token(let t) = credential { r.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        if let body { r.setValue("application/json", forHTTPHeaderField: "Content-Type"); r.httpBody = Data(body.jsonString().utf8) }
        return r
    }

    /// An AWS region name like `eu-central-1` (typed by hand, so it's checked before it goes into a host name).
    public static func isValidAWSRegion(_ region: String) -> Bool {
        region.wholeMatch(of: /[a-z]{2}(-[a-z]+)+-[0-9]{1,2}/) != nil
    }

    func lightsailRequest(_ action: String, _ body: [String: JSONValue] = [:], date: Date = Date()) -> URLRequest {
        guard case .aws(let creds) = credential, Self.isValidAWSRegion(creds.region),
              let url = URL(string: "https://lightsail.\(creds.region).amazonaws.com/") else {
            return URLRequest(url: URL(string: "https://invalid")!)
        }
        var r = URLRequest(url: url, timeoutInterval: 30)
        r.httpMethod = "POST"
        r.setValue("application/x-amz-json-1.1", forHTTPHeaderField: "Content-Type")
        r.setValue("Lightsail_20161128.\(action)", forHTTPHeaderField: "X-Amz-Target")
        r.httpBody = Data(JSONValue.object(body).jsonString().utf8)
        AWSSigV4.sign(&r, credentials: creds, service: "lightsail", date: date)
        return r
    }

    func call(_ request: URLRequest) async throws -> JSONValue {
        let (data, status) = try await send(request)
        if (200..<300).contains(status) { return data.isEmpty ? .null : (try? JSONValue.parse(data)) ?? .null }
        throw Self.error(provider, status: status, data: data)
    }

    static func error(_ provider: CloudProvider, status: Int, data: Data) -> CloudError {
        let json = try? JSONValue.parse(data)
        let detail = json?["error"]?["message"]?.stringValue ?? json?["message"]?.stringValue ?? json?["Message"]?.stringValue
        let type = json?["__type"]?.stringValue ?? ""
        if status == 401 || status == 403 || type.contains("UnrecognizedClient") || type.contains("InvalidSignature") || type.contains("AccessDenied") {
            return CloudError(String(localized: "\(provider.displayName) didn't accept the token. \(detail ?? "")").trimmingCharacters(in: .whitespaces))
        }
        if status == 429 { return CloudError(String(localized: "\(provider.displayName) is rate limiting. Try again in a minute.")) }
        return CloudError(detail ?? String(localized: "\(provider.displayName) answered with status \(status)."))
    }

    // MARK: Servers

    public func servers() async throws -> [CloudServer] {
        switch provider {
        case .hetzner: Self.parseHetznerServers(try await call(rest("servers?per_page=50")))
        case .digitalOcean: Self.parseDigitalOceanDroplets(try await call(rest("droplets?per_page=100")))
        case .lightsail: Self.parseLightsailInstances(try await call(lightsailRequest("GetInstances")))
        }
    }

    static func parseHetznerServers(_ j: JSONValue) -> [CloudServer] {
        (j["servers"]?.arrayValue ?? []).compactMap { s in
            guard let id = s["id"]?.intValue, let name = s["name"]?.stringValue else { return nil }
            let type = s["server_type"]
            let v6 = s["public_net"]?["ipv6"]?["ip"]?.stringValue.map { $0.replacingOccurrences(of: "::/64", with: "::1") }
            return CloudServer(id: String(id), name: name, status: s["status"]?.stringValue ?? "",
                               ipv4: s["public_net"]?["ipv4"]?["ip"]?.stringValue, ipv6: v6,
                               plan: type?["name"]?.stringValue ?? "",
                               region: s["datacenter"]?["location"]?["name"]?.stringValue ?? "",
                               summary: planSummary(cpus: type?["cores"]?.intValue, memoryGB: type?["memory"]?.doubleValue, diskGB: type?["disk"]?.intValue))
        }
    }

    static func parseDigitalOceanDroplets(_ j: JSONValue) -> [CloudServer] {
        (j["droplets"]?.arrayValue ?? []).compactMap { d in
            guard let id = d["id"]?.intValue, let name = d["name"]?.stringValue else { return nil }
            func ip(_ v: String) -> String? {
                d["networks"]?[v]?.arrayValue?.first { $0["type"]?.stringValue == "public" }?["ip_address"]?.stringValue
            }
            return CloudServer(id: String(id), name: name, status: d["status"]?.stringValue ?? "", ipv4: ip("v4"), ipv6: ip("v6"),
                               plan: d["size_slug"]?.stringValue ?? "", region: d["region"]?["slug"]?.stringValue ?? "",
                               summary: planSummary(cpus: d["vcpus"]?.intValue, memoryGB: d["memory"]?.doubleValue.map { $0 / 1024 }, diskGB: d["disk"]?.intValue))
        }
    }

    static func parseLightsailInstances(_ j: JSONValue) -> [CloudServer] {
        (j["instances"]?.arrayValue ?? []).compactMap { i in
            guard let name = i["name"]?.stringValue else { return nil }
            let hw = i["hardware"]
            return CloudServer(id: name, name: name, status: i["state"]?["name"]?.stringValue ?? "",
                               ipv4: i["publicIpAddress"]?.stringValue, ipv6: i["ipv6Addresses"]?.arrayValue?.first?.stringValue,
                               plan: i["bundleId"]?.stringValue ?? "", region: i["location"]?["availabilityZone"]?.stringValue ?? "",
                               summary: planSummary(cpus: hw?["cpuCount"]?.intValue, memoryGB: hw?["ramSizeInGb"]?.doubleValue,
                                                    diskGB: hw?["disks"]?.arrayValue?.first?["sizeInGb"]?.intValue))
        }
    }

    static func planSummary(cpus: Int?, memoryGB: Double?, diskGB: Int?) -> String {
        CloudPlan(id: "", cpus: cpus ?? 0, memoryGB: memoryGB ?? 0, diskGB: diskGB ?? 0, monthly: nil, currency: "USD", regions: []).summary
    }

    // MARK: Options

    public func options() async throws -> CloudOptions {
        switch provider {
        case .hetzner:
            async let locations = call(rest("locations"))
            async let types = call(rest("server_types?per_page=50"))
            return Self.parseHetznerOptions(locations: try await locations, types: try await types)
        case .digitalOcean:
            async let regions = call(rest("regions?per_page=200"))
            async let sizes = call(rest("sizes?per_page=200"))
            return Self.parseDigitalOceanOptions(regions: try await regions, sizes: try await sizes)
        case .lightsail:
            async let regions = call(lightsailRequest("GetRegions", ["includeAvailabilityZones": .bool(true)]))
            async let bundles = call(lightsailRequest("GetBundles"))
            guard case .aws(let creds) = credential else { throw CloudError("Missing AWS credentials.") }
            return Self.parseLightsailOptions(regions: try await regions, bundles: try await bundles, region: creds.region)
        }
    }

    static func parseHetznerOptions(locations: JSONValue, types: JSONValue) -> CloudOptions {
        let regions = (locations["locations"]?.arrayValue ?? []).compactMap { l -> CloudRegion? in
            guard let id = l["name"]?.stringValue else { return nil }
            return CloudRegion(id: id, name: [l["city"]?.stringValue, l["country"]?.stringValue].compactMap { $0 }.joined(separator: ", "))
        }
        let plans = (types["server_types"]?.arrayValue ?? []).compactMap { t -> CloudPlan? in
            guard let id = t["name"]?.stringValue, t["deprecation"].map({ $0 == .null }) ?? true,
                  t["deprecated"]?.boolValue != true else { return nil }
            let prices = t["prices"]?.arrayValue ?? []
            let monthly = prices.compactMap { $0["price_monthly"]?["gross"]?.stringValue.flatMap(Double.init) }.min()
            return CloudPlan(id: id, cpus: t["cores"]?.intValue ?? 0, memoryGB: t["memory"]?.doubleValue ?? 0, diskGB: t["disk"]?.intValue ?? 0,
                             monthly: monthly, currency: "EUR", regions: prices.compactMap { $0["location"]?.stringValue })
        }
        return CloudOptions(regions: regions, plans: plans)
    }

    static func parseDigitalOceanOptions(regions: JSONValue, sizes: JSONValue) -> CloudOptions {
        let r = (regions["regions"]?.arrayValue ?? []).compactMap { x -> CloudRegion? in
            guard x["available"]?.boolValue == true, let id = x["slug"]?.stringValue else { return nil }
            return CloudRegion(id: id, name: x["name"]?.stringValue ?? id)
        }
        let p = (sizes["sizes"]?.arrayValue ?? []).compactMap { s -> CloudPlan? in
            guard s["available"]?.boolValue == true, let id = s["slug"]?.stringValue else { return nil }
            return CloudPlan(id: id, cpus: s["vcpus"]?.intValue ?? 0, memoryGB: (s["memory"]?.doubleValue ?? 0) / 1024, diskGB: s["disk"]?.intValue ?? 0,
                             monthly: s["price_monthly"]?.doubleValue, currency: "USD",
                             regions: (s["regions"]?.arrayValue ?? []).compactMap(\.stringValue))
        }
        return CloudOptions(regions: r, plans: p)
    }

    static func parseLightsailOptions(regions: JSONValue, bundles: JSONValue, region: String) -> CloudOptions {
        let zones = (regions["regions"]?.arrayValue ?? []).first { $0["name"]?.stringValue == region }?["availabilityZones"]?.arrayValue ?? []
        let r = zones.compactMap { z -> CloudRegion? in
            guard let id = z["zoneName"]?.stringValue, (z["state"]?.stringValue ?? "available") == "available" else { return nil }
            return CloudRegion(id: id, name: id)
        }
        let p = (bundles["bundles"]?.arrayValue ?? []).compactMap { b -> CloudPlan? in
            guard let id = b["bundleId"]?.stringValue, b["isActive"]?.boolValue != false,
                  (b["supportedPlatforms"]?.arrayValue ?? []).contains(.string("LINUX_UNIX")) else { return nil }
            return CloudPlan(id: id, cpus: b["cpuCount"]?.intValue ?? 0, memoryGB: b["ramSizeInGb"]?.doubleValue ?? 0, diskGB: b["diskSizeInGb"]?.intValue ?? 0,
                             monthly: b["price"]?.doubleValue, currency: "USD", regions: [])
        }
        return CloudOptions(regions: r, plans: p)
    }

    // MARK: Create

    /// Creates the server and returns it (still starting). The login key is registered with the provider by name.
    public func create(_ new: CloudNewServer) async throws -> CloudServer {
        guard CloudNewServer.isValidName(new.name) else { throw CloudError(String(localized: "Use letters, digits and dashes for the name.")) }
        let keyName = "deckhand-" + String(SSHFingerprint.md5(new.loginPublicKey).replacingOccurrences(of: ":", with: "").prefix(12))
        switch provider {
        case .hetzner:
            let key = try await hetznerKey(name: keyName, publicKey: new.loginPublicKey)
            let j = try await call(rest("servers", method: "POST", body: .object([
                "name": .string(new.name), "server_type": .string(new.plan), "location": .string(new.region),
                "image": .string(Self.ubuntu.hetzner), "ssh_keys": .array([.number(Double(key))]),
                "user_data": .string(new.userData), "start_after_create": .bool(true),
            ])))
            guard let s = Self.parseHetznerServers(.object(["servers": .array([j["server"] ?? .null])])).first else {
                throw CloudError(String(localized: "Hetzner didn't return the new server."))
            }
            return s
        case .digitalOcean:
            let key = try await digitalOceanKey(name: keyName, publicKey: new.loginPublicKey)
            let j = try await call(rest("droplets", method: "POST", body: .object([
                "name": .string(new.name), "size": .string(new.plan), "region": .string(new.region),
                "image": .string(Self.ubuntu.digitalOcean), "ssh_keys": .array([.number(Double(key))]),
                "user_data": .string(new.userData), "ipv6": .bool(true), "monitoring": .bool(true),
            ])))
            guard let d = Self.parseDigitalOceanDroplets(.object(["droplets": .array([j["droplet"] ?? .null])])).first else {
                throw CloudError(String(localized: "DigitalOcean didn't return the new droplet."))
            }
            return d
        case .lightsail:
            do {
                _ = try await call(lightsailRequest("ImportKeyPair", ["keyPairName": .string(keyName), "publicKeyBase64": .string(new.loginPublicKey)]))
            } catch let e as CloudError where e.message.localizedCaseInsensitiveContains("already") || e.message.localizedCaseInsensitiveContains("exist") {}
            _ = try await call(lightsailRequest("CreateInstances", [
                "instanceNames": .array([.string(new.name)]), "availabilityZone": .string(new.region),
                "blueprintId": .string(Self.ubuntu.lightsail), "bundleId": .string(new.plan),
                "keyPairName": .string(keyName), "userData": .string(new.userData),
            ]))
            return CloudServer(id: new.name, name: new.name, status: "pending", ipv4: nil, ipv6: nil, plan: new.plan, region: new.region, summary: "")
        }
    }

    /// The id of the provider's SSH key with this public key, uploading it if needed.
    func hetznerKey(name: String, publicKey: String) async throws -> Int {
        let fp = SSHFingerprint.md5(publicKey)
        let found = try await call(rest("ssh_keys?fingerprint=\(fp)"))
        if let id = found["ssh_keys"]?.arrayValue?.first?["id"]?.intValue { return id }
        let j = try await call(rest("ssh_keys", method: "POST", body: .object(["name": .string(name), "public_key": .string(publicKey)])))
        guard let id = j["ssh_key"]?["id"]?.intValue else { throw CloudError(String(localized: "Hetzner didn't store the key.")) }
        return id
    }

    func digitalOceanKey(name: String, publicKey: String) async throws -> Int {
        let fp = SSHFingerprint.md5(publicKey)
        if let j = try? await call(rest("account/keys/\(fp)")), let id = j["ssh_key"]?["id"]?.intValue { return id }
        let j = try await call(rest("account/keys", method: "POST", body: .object(["name": .string(name), "public_key": .string(publicKey)])))
        guard let id = j["ssh_key"]?["id"]?.intValue else { throw CloudError(String(localized: "DigitalOcean didn't store the key.")) }
        return id
    }

    /// Polls until the server runs and has an address, up to `limit`.
    public func waitUntilRunning(_ server: CloudServer, limit: Duration = .seconds(300)) async throws -> CloudServer {
        let clock = ContinuousClock()
        let end = clock.now + limit
        while clock.now < end {
            if let s = try await servers().first(where: { $0.id == server.id }), s.isRunning, s.ipv4 != nil { return s }
            try await Task.sleep(for: pollInterval)
        }
        throw CloudError(String(localized: "The server didn't start within five minutes. Check it at \(provider.displayName)."))
    }

    // MARK: Actions

    /// Changes the plan. The server is powered off for it and started again; the disk isn't grown, so the plan can be
    /// made smaller again later.
    public func resize(_ server: CloudServer, to plan: String) async throws {
        switch provider {
        case .hetzner:
            if server.status != "off" { try await hetznerAction(server.id, "poweroff") }
            try await hetznerAction(server.id, "change_type", ["server_type": .string(plan), "upgrade_disk": .bool(false)])
            try await hetznerAction(server.id, "poweron")
        case .digitalOcean:
            if server.status != "off" { try await digitalOceanAction(server.id, ["type": .string("power_off")]) }
            try await digitalOceanAction(server.id, ["type": .string("resize"), "size": .string(plan), "disk": .bool(false)])
            try await digitalOceanAction(server.id, ["type": .string("power_on")])
        case .lightsail:
            throw CloudError(String(localized: "Lightsail can't resize an instance. Take a snapshot and create a bigger instance from it in the Lightsail console."))
        }
    }

    public func snapshot(_ server: CloudServer, name: String) async throws {
        switch provider {
        case .hetzner:
            try await hetznerAction(server.id, "create_image", ["type": .string("snapshot"), "description": .string(name)])
        case .digitalOcean:
            try await digitalOceanAction(server.id, ["type": .string("snapshot"), "name": .string(name)])
        case .lightsail:
            _ = try await call(lightsailRequest("CreateInstanceSnapshot", ["instanceName": .string(server.id), "instanceSnapshotName": .string(name)]))
        }
    }

    public func delete(_ server: CloudServer) async throws {
        switch provider {
        case .hetzner: _ = try await call(rest("servers/\(server.id)", method: "DELETE"))
        case .digitalOcean: _ = try await call(rest("droplets/\(server.id)", method: "DELETE"))
        case .lightsail: _ = try await call(lightsailRequest("DeleteInstance", ["instanceName": .string(server.id)]))
        }
    }

    /// Starts a server action and waits until it finished.
    func hetznerAction(_ id: String, _ action: String, _ body: [String: JSONValue] = [:]) async throws {
        let j = try await call(rest("servers/\(id)/actions/\(action)", method: "POST", body: .object(body)))
        guard let actionID = j["action"]?["id"]?.intValue else { return }
        try await waitFor { try await call(rest("actions/\(actionID)"))["action"] } done: { a in
            switch a?["status"]?.stringValue {
            case "success": return true
            case "error": throw CloudError(a?["error"]?["message"]?.stringValue ?? String(localized: "Hetzner reported an error."))
            default: return false
            }
        }
    }

    func digitalOceanAction(_ id: String, _ body: [String: JSONValue]) async throws {
        let j = try await call(rest("droplets/\(id)/actions", method: "POST", body: .object(body)))
        guard let actionID = j["action"]?["id"]?.intValue else { return }
        try await waitFor { try await call(rest("actions/\(actionID)"))["action"] } done: { a in
            switch a?["status"]?.stringValue {
            case "completed": return true
            case "errored": throw CloudError(String(localized: "DigitalOcean couldn't finish the action."))
            default: return false
            }
        }
    }

    func waitFor(_ fetch: () async throws -> JSONValue?, done: (JSONValue?) throws -> Bool, limit: Duration = .seconds(900)) async throws {
        let clock = ContinuousClock()
        let end = clock.now + limit
        while clock.now < end {
            if try done(try await fetch()) { return }
            try await Task.sleep(for: pollInterval)
        }
        throw CloudError(String(localized: "\(provider.displayName) is still working on it. Check back in a while."))
    }
}

/// The MD5 fingerprint some providers use to name a public key (`aa:bb:…`).
public enum SSHFingerprint {
    public static func md5(_ publicKeyLine: String) -> String {
        let parts = publicKeyLine.split(separator: " ")
        guard parts.count >= 2, let blob = Data(base64Encoded: String(parts[1])) else { return "" }
        return Insecure.MD5.hash(data: blob).map { String(format: "%02x", $0) }.joined(separator: ":")
    }
}
