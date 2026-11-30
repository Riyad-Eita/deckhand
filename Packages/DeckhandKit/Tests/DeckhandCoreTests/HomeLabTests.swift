import Foundation
import Testing
@testable import DeckhandCore

struct HomeLabTests {
    @Test func proxmoxGuests() {
        let out = """
        [{"id":"qemu/101","type":"qemu","vmid":101,"name":"web","node":"pve","status":"running","cpu":0.031,"mem":1073741824,"maxmem":4294967296,"uptime":86400,"template":0},
         {"id":"lxc/100","type":"lxc","vmid":100,"name":"pihole","node":"pve","status":"stopped","maxmem":536870912},
         {"id":"qemu/9000","type":"qemu","vmid":9000,"name":"ubuntu-template","node":"pve","status":"stopped","template":1}]
        """
        let g = Proxmox.parse(out)
        #expect(g.map(\.name) == ["pihole", "web"])
        #expect(g[1].running && g[1].kind == .qemu && g[1].memory?.used == 1_073_741_824 && g[1].uptime == 86400)
        #expect(!g[0].running && g[0].memory == nil)
        #expect(Proxmox.actionCommand(.shutdown, guest: g[1])?.contains("create /nodes/pve/qemu/101/status/shutdown") == true)
        var bad = g[1]; bad.node = "pve; rm -rf /"
        #expect(Proxmox.actionCommand(.start, guest: bad) == nil)
    }

    @Test func notProxmoxOrSynologyHere() async throws {
        let shell = LocalShell()
        #expect(!Proxmox.isProxmox(try await shell.run(Proxmox.listCommand, timeout: .seconds(20)).stdout))
        #expect(!Synology.parse(try await shell.run(Synology.statusCommand, timeout: .seconds(20)).stdout).isSynology)
    }

    @Test func homeAssistantStates() {
        let out = """
        [{"entity_id":"light.kitchen","state":"on","attributes":{"friendly_name":"Kitchen"}},
         {"entity_id":"sensor.living_temp","state":"21.5","attributes":{"friendly_name":"Living room","unit_of_measurement":"°C"}},
         {"entity_id":"sun.sun","state":"above_horizon","attributes":{}},
         {"entity_id":"switch.printer","state":"off","attributes":{"friendly_name":"Printer"}}]
        @@status 200
        """
        let e = HomeAssistant.parseStates(out)
        #expect(e.map(\.id) == ["light.kitchen", "sensor.living_temp", "switch.printer"])
        #expect(e[1].state == "21.5 °C" && !e[1].toggles && e[0].toggles && e[0].isOn)
        let t = HomeAssistant.toggle(e[2])
        #expect(t.path == "/api/services/switch/toggle" && t.body.contains("switch.printer"))
        #expect(HomeAssistant.failure("x\n@@status 401") != nil && HomeAssistant.failure(out) == nil)
        #expect(HomeAssistant.requestCommand(base: "http://ha.local:8123", path: "/api/../x;") == nil)
        #expect(HomeAssistant.requestCommand(base: "file:///etc", path: "/api/states") == nil)
    }

    /// The real request against a local stand-in: the token arrives as a header and never on a command line.
    @Test func homeAssistantRequestCarriesTheTokenPrivately() async throws {
        let port = freePort()
        let dir = FileManager.default.temporaryDirectory.appending(path: "ha-\(UUID().uuidString.prefix(6))").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let fake = """
        import http.server, sys, json
        class H(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                ok = self.headers.get('Authorization') == 'Bearer secret-token-123'
                body = json.dumps([{"entity_id":"light.desk","state":"off","attributes":{"friendly_name":"Desk"}}]).encode()
                self.send_response(200 if ok else 401); self.end_headers(); self.wfile.write(body if ok else b'{}')
            def log_message(self, *a): pass
        http.server.HTTPServer(('127.0.0.1', int(sys.argv[1])), H).serve_forever()
        """
        try fake.write(toFile: dir + "/ha.py", atomically: true, encoding: .utf8)
        let shell = LocalShell()
        _ = try await shell.run("(python3 '\(dir)/ha.py' \(port) >/dev/null 2>&1 &); \(waitForPorts(port))", timeout: .seconds(30))
        defer { Task { _ = try? await shell.run("pkill -f 'ha.py \(port)'", timeout: .seconds(5)) } }
        let cmd = HomeAssistant.requestCommand(base: "http://127.0.0.1:\(port)", path: "/api/states")!
        #expect(!cmd.contains("secret-token-123"))
        let out = try await shell.run("printf 'secret-token-123\\n' | sh -c \(ShellQuote.quote(cmd))", timeout: .seconds(30)).stdout
        #expect(HomeAssistant.status(out) == 200)
        #expect(HomeAssistant.parseStates(out).map(\.name) == ["Desk"])
        let denied = try await shell.run("printf 'wrong\\n' | sh -c \(ShellQuote.quote(cmd))", timeout: .seconds(30)).stdout
        #expect(HomeAssistant.failure(denied)?.contains("token") == true)
    }

    @Test func synologyStatus() {
        let out = """
        @@model DS920+
        @@version DSM 7.2.2-72806
        @@vol /volume1 10T 6.1T 61%
        @@md md2 raid5 [UUUU]
        @@md md3 raid1 [U_]
        @@pkg ContainerManager on
        @@pkg HyperBackup off
        """
        let s = Synology.parse(out)
        #expect(s.isSynology && s.model == "DS920+" && s.version == "DSM 7.2.2-72806")
        #expect(s.volumes.first?.percent == 61)
        #expect(s.arrays.map(\.healthy) == [true, false])
        #expect(s.packages.map(\.running) == [true, false])
    }
}
