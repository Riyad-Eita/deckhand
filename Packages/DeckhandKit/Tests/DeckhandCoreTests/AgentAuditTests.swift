import Foundation
import Testing
@testable import DeckhandCore

struct AgentAuditTests {
    @Test func recordsAreRedacted() {
        let token = "ghp_" + String(repeating: "Ab3d", count: 9)
        let entries = [ActionLog.Entry(id: "t1", date: Date(timeIntervalSince1970: 1000), kind: .command, detail: "GITHUB_TOKEN=\(token) gh pr list", failed: false, output: "")]
        let r = AgentAudit.records(entries, task: "Check PRs", engine: "Claude Code", device: "iPhone", server: "shop")
        #expect(r.count == 1 && r[0].at == 1000 && r[0].kind == "command" && r[0].engine == "Claude Code")
        #expect(!r[0].detail.contains(token))
        #expect(AgentAudit.appendCommand([]) == nil)
    }

    @Test func parse() {
        let out = """
        @@a alice {"at":2000,"detail":"systemctl restart nginx","device":"iPhone","engine":"Your key","failed":false,"kind":"command","server":"shop","task":"Fix 502"}
        @@a bob {"at":3000,"detail":"/etc/nginx/nginx.conf","device":"Pixel 9","engine":"Codex","kind":"edit","server":"shop","task":"Tune"}
        @@foreign bob carl.log
        @@a bob not json
        """
        let p = AgentAudit.parse(out)
        #expect(p.on && p.entries.map(\.user) == ["bob", "alice"] && p.entries[1].record.task == "Fix 502")
        #expect(p.foreign == ["carl.log (bob)"])
        #expect(!AgentAudit.parse("@@off").on)
    }

    @Test func roundTripOnThisMachine() async throws {
        let store = NSTemporaryDirectory() + "audit-" + UUID().uuidString.prefix(8)
        let shell = LocalShell()
        func sh(_ c: String?) async throws -> String { try await shell.run(c!, timeout: .seconds(20)).stdout }
        let r = AgentAudit.Record(at: 5, task: "t", engine: "e", kind: "read", detail: "/etc/hosts", failed: nil, device: "d", server: "s")
        #expect(try await sh(AgentAudit.appendCommand([r], store: store)).contains("@@off"))
        try FileManager.default.createDirectory(atPath: store, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: store) }
        #expect(try await sh(AgentAudit.appendCommand([r, r], store: store)).contains("@@ok"))
        let p = AgentAudit.parse(try await sh(AgentAudit.readCommand(store: store)))
        let me = try await sh("id -un").trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(p.entries.count == 2 && p.entries.allSatisfy { $0.user == me && $0.record == r })
        let mode = try FileManager.default.attributesOfItem(atPath: "\(store)/\(me).log")[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }
}
