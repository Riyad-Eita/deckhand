import Foundation

/// Finds model servers on the local network: Ollama (port 11434) and LM Studio (port 1234), both OpenAI-compatible.
public enum LocalModelDiscovery {
    public enum Kind: String, Sendable, Hashable { case ollama, lmStudio
        public var port: Int { self == .ollama ? 11434 : 1234 }
        public var displayName: String { self == .ollama ? "Ollama" : "LM Studio" }
        /// Where it lists its models.
        public var probePath: String { self == .ollama ? "/api/tags" : "/v1/models" }
    }

    public struct Found: Sendable, Hashable, Identifiable {
        public var kind: Kind
        public var host: String
        public var models: [String]
        public var id: String { "\(kind.rawValue)@\(host)" }
        public init(kind: Kind, host: String, models: [String]) { self.kind = kind; self.host = host; self.models = models }
        /// The OpenAI-compatible base URL for Settings → Custom.
        public var baseURL: String { "http://\(host):\(kind.port)/v1" }
    }

    /// Every other address in the device's /24 network (e.g. 192.168.1.1 … .254), private ranges only.
    public static func subnetHosts(around ip: String) -> [String] {
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, isPrivate(parts) else { return [] }
        let prefix = "\(parts[0]).\(parts[1]).\(parts[2])."
        return (1...254).filter { $0 != parts[3] }.map { prefix + String($0) }
    }

    static func isPrivate(_ p: [Int]) -> Bool {
        p[0] == 10 || (p[0] == 172 && (16...31).contains(p[1])) || (p[0] == 192 && p[1] == 168)
    }

    public static func probeURL(host: String, kind: Kind) -> URL? {
        URL(string: "http://\(host):\(kind.port)\(kind.probePath)")
    }

    /// Model names from a probe answer; nil when it isn't that kind of server.
    public static func parse(_ data: Data, kind: Kind) -> [String]? {
        guard let json = try? JSONValue.parse(data) else { return nil }
        switch kind {
        case .ollama: return json["models"]?.arrayValue?.compactMap { $0["name"]?.stringValue ?? $0["model"]?.stringValue }
        case .lmStudio: return json["data"]?.arrayValue?.compactMap { $0["id"]?.stringValue }
        }
    }

    /// The device's IPv4 address on Wi-Fi (or Ethernet), if any.
    public static func localIPv4() -> String? {
        var addrs: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addrs) == 0, let first = addrs else { return nil }
        defer { freeifaddrs(addrs) }
        var result: String?
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let sa = ifa.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: ifa.ifa_name)
            guard name.hasPrefix("en") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(cString: host)
                if name == "en0" { return ip }
                result = result ?? ip
            }
        }
        return result
    }

    /// Probes hosts for both servers, a few dozen at a time, each with a short timeout.
    public static func scan(hosts: [String], timeout: TimeInterval = 0.8, session: URLSession = .shared) async -> [Found] {
        var found: [Found] = []
        let targets = hosts.flatMap { h in [Kind.ollama, .lmStudio].map { (h, $0) } }
        var index = 0
        while index < targets.count {
            let batch = targets[index..<min(index + 64, targets.count)]
            index += 64
            await withTaskGroup(of: Found?.self) { group in
                for (host, kind) in batch {
                    group.addTask {
                        guard let url = probeURL(host: host, kind: kind) else { return nil }
                        var r = URLRequest(url: url, timeoutInterval: timeout)
                        r.httpMethod = "GET"
                        guard let (data, resp) = try? await session.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200,
                              let models = parse(data, kind: kind) else { return nil }
                        return Found(kind: kind, host: host, models: models)
                    }
                }
                for await f in group { if let f { found.append(f) } }
            }
        }
        return found.sorted { $0.host < $1.host }
    }
}
