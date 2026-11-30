import Foundation

/// Wake-on-LAN through a server on the same network (an iPhone app may not send broadcasts without a special Apple
/// entitlement): the server sends the magic packet, then Deckhand watches until the machine answers.
public enum WakeOnLAN {
    public struct Device: Codable, Sendable, Hashable, Identifiable {
        public var id = UUID()
        public var name: String
        /// `aa:bb:cc:dd:ee:ff`
        public var mac: String
        /// The server that sends the packet (same LAN as the device).
        public var via: UUID
        /// Where the packet goes; the LAN's broadcast address, or 255.255.255.255.
        public var broadcast = "255.255.255.255"
        /// Host or IP to check whether it is awake, and a port that answers when it is (22 for SSH, 3389, 445 …; 0 = ping).
        public var checkHost: String
        public var checkPort = 22
        public init(name: String, mac: String, via: UUID, broadcast: String = "255.255.255.255", checkHost: String, checkPort: Int = 22) {
            self.name = name; self.mac = mac; self.via = via; self.broadcast = broadcast; self.checkHost = checkHost; self.checkPort = checkPort
        }
    }

    /// `AA-BB-CC-DD-EE-FF`, `aabb.ccdd.eeff` or `aabbccddeeff` → `aa:bb:cc:dd:ee:ff`; nil if it isn't a MAC address.
    public static func normalize(_ mac: String) -> String? {
        let hex = mac.lowercased().filter { $0.isHexDigit }
        guard hex.count == 12, mac.allSatisfy({ $0.isHexDigit || ":-. ".contains($0) }) else { return nil }
        return stride(from: 0, to: 12, by: 2).map { i in String(hex.dropFirst(i).prefix(2)) }.joined(separator: ":")
    }

    /// 6 × 0xFF, then the MAC 16 times (102 bytes).
    public static func packet(_ mac: String) -> [UInt8]? {
        guard let m = normalize(mac) else { return nil }
        let bytes = m.split(separator: ":").compactMap { UInt8($0, radix: 16) }
        return [UInt8](repeating: 0xFF, count: 6) + Array([[UInt8]](repeating: bytes, count: 16).joined())
    }

    static func validHost(_ h: String) -> Bool {
        !h.isEmpty && h.count <= 253 && h.allSatisfy { $0.isLetter || $0.isNumber || ".-:_".contains($0) }
    }

    /// Run on the server (no root): sends the packet to port 9 and 7 of the broadcast address. Prints `@@sent`.
    public static func sendCommand(_ d: Device) -> String? {
        guard let p = packet(d.mac), validHost(d.broadcast) else { return nil }
        let hex = p.map { String(format: "%02x", $0) }.joined()
        return """
        python3 -c 'import socket,sys
        s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM); s.setsockopt(socket.SOL_SOCKET,socket.SO_BROADCAST,1)
        p=bytes.fromhex(sys.argv[1])
        for port in (9,7): s.sendto(p,(sys.argv[2],port))
        print("@@sent")' \(hex) \(ShellQuote.quote(d.broadcast))
        """
    }

    /// Run on the server: prints `@@up` when the machine answers, `@@down` otherwise.
    public static func checkCommand(_ d: Device) -> String? {
        guard validHost(d.checkHost), (0...65535).contains(d.checkPort) else { return nil }
        let h = ShellQuote.quote(d.checkHost)
        if d.checkPort == 0 {
            return "if ping -c 1 -W 2 \(h) >/dev/null 2>&1; then echo @@up; else echo @@down; fi"
        }
        return "if timeout 3 bash -c \"</dev/tcp/\"\(h)\"/\(d.checkPort)\" 2>/dev/null; then echo @@up; else echo @@down; fi"
    }

    public static func isUp(_ output: String) -> Bool { output.contains("@@up") }
}
