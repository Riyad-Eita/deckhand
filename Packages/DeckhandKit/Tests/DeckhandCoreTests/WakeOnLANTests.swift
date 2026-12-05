import Foundation
import Testing
@testable import DeckhandCore

@Suite struct WakeOnLANTests {
    @Test func normalizesMACs() {
        #expect(WakeOnLAN.normalize("AA-BB-CC-DD-EE-FF") == "aa:bb:cc:dd:ee:ff")
        #expect(WakeOnLAN.normalize("aabb.ccdd.eeff") == "aa:bb:cc:dd:ee:ff")
        #expect(WakeOnLAN.normalize("aabbccddeeff") == "aa:bb:cc:dd:ee:ff")
        #expect(WakeOnLAN.normalize("aa:bb:cc:dd:ee") == nil)
        #expect(WakeOnLAN.normalize("zz:bb:cc:dd:ee:ff") == nil)
        #expect(WakeOnLAN.normalize("aa:bb:cc:dd:ee:ff; rm -rf ~") == nil)
    }

    @Test func magicPacket() throws {
        let p = try #require(WakeOnLAN.packet("01:23:45:67:89:ab"))
        #expect(p.count == 102)
        #expect(p.prefix(6).allSatisfy { $0 == 0xFF })
        #expect(Array(p[6..<12]) == [0x01, 0x23, 0x45, 0x67, 0x89, 0xab])
        #expect(Array(p[96..<102]) == [0x01, 0x23, 0x45, 0x67, 0x89, 0xab])
    }

    /// The server-side sender really emits the packet: a local UDP listener catches it.
    @Test func sendCommandSendsThePacket() async throws {
        let d = WakeOnLAN.Device(name: "nas", mac: "01:23:45:67:89:ab", via: UUID(), broadcast: "127.0.0.1", checkHost: "127.0.0.1")
        let cmd = try #require(WakeOnLAN.sendCommand(d))
        let dir = FileManager.default.temporaryDirectory.appending(path: "wol-\(UUID().uuidString.prefix(6))").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        // Listen on 9 isn't allowed without root, so rewrite the ports to a free one for the test.
        let port = freePort()
        let test = cmd.replacingOccurrences(of: "for port in (9,7)", with: "for port in (\(port),)")
        let listen = "python3 -c 'import socket; s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM); s.bind((\"127.0.0.1\",\(port))); open(\"\(dir)/ready\",\"w\").close(); s.settimeout(10); open(\"\(dir)/got\",\"w\").write(s.recv(200).hex())' &"
        // Send only once the listener is bound: Python can take a while to start on a busy machine.
        let ready = "i=0; while [ ! -e \(dir)/ready ] && [ $i -lt 150 ]; do sleep 0.1; i=$((i+1)); done"
        let r = try await LocalShell().run("\(listen) \(ready); \(test); wait", timeout: .seconds(30))
        #expect(r.stdout.contains("@@sent"))
        let got = try String(contentsOfFile: dir + "/got", encoding: .utf8)
        #expect(got == WakeOnLAN.packet(d.mac)!.map { String(format: "%02x", $0) }.joined())
    }

    @Test func checkCommands() async throws {
        let up = freePort()
        let d = WakeOnLAN.Device(name: "pc", mac: "aa:bb:cc:dd:ee:ff", via: UUID(), checkHost: "127.0.0.1", checkPort: up)
        let check = try #require(WakeOnLAN.checkCommand(d))
        #expect(check.contains("/dev/tcp/"))
        var ping = d; ping.checkPort = 0
        #expect(WakeOnLAN.checkCommand(ping)!.hasPrefix("if ping"))
        var evil = d; evil.checkHost = "x; reboot"
        #expect(WakeOnLAN.checkCommand(evil) == nil)
        #expect(WakeOnLAN.isUp("@@up\n") && !WakeOnLAN.isUp("@@down"))
    }
}
