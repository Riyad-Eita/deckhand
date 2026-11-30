import Foundation
import Testing
@testable import DeckhandCore
@testable import DeckhandSSH

/// The team audit log with real accounts (DECKHAND_FOUREYES_HOST/PORT/USER/KEY, a Docker host; skipped without): in
/// a throwaway Ubuntu container, two people write their agents' actions; each reads only their own, root reads
/// both, and a file squatting someone else's name is reported instead of counted.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["DECKHAND_FOUREYES_HOST"] != nil), .serialized)
struct LiveAgentAuditTests {
    @Test func perPersonLog() async throws {
        let env = ProcessInfo.processInfo.environment
        let key = try String(contentsOfFile: (env["DECKHAND_FOUREYES_KEY"]! as NSString).expandingTildeInPath, encoding: .utf8)
        let c = SSHConnection(endpoint: SSHEndpoint(host: env["DECKHAND_FOUREYES_HOST"]!, port: Int(env["DECKHAND_FOUREYES_PORT"] ?? "22")!, username: env["DECKHAND_FOUREYES_USER"]!),
                              credential: .privateKey(key, passphrase: nil))
        try await c.connect(pinnedHostKey: nil, trustNewHostKey: { _, _ in true })
        let box = "dhaudit-\(FourEyes.makeID())"
        func host(_ cmd: String) async throws -> String { try await c.run(cmd, timeout: .seconds(180)).stdout }
        func as_(_ user: String, _ cmd: String?) async throws -> String {
            try await host("docker exec -u \(user) -w /tmp \(box) bash -c \(ShellQuote.quote(cmd!))")
        }
        _ = try await host("docker run -d --name \(box) \(env["DECKHAND_FOUREYES_IMAGE"] ?? "ubuntu:24.04") sleep 600 >/dev/null && docker exec \(box) bash -c 'useradd -m alice; useradd -m bob; useradd -m carl'")
        func rec(_ d: String) -> AgentAudit.Record { .init(at: 100, task: "t", engine: "Your key", kind: "command", detail: d, failed: false, device: "iPhone", server: "s") }

        #expect(try await as_("alice", AgentAudit.appendCommand([rec("x")])).contains("@@off"), "off until turned on")
        let on = AgentAudit.turnOnChange()
        #expect(try await as_("root", on.script(id: ConfigChange.makeID(title: on.title))).contains("@@done"))
        #expect(try await as_("alice", AgentAudit.appendCommand([rec("ls /srv")])).contains("@@ok"))
        #expect(try await as_("bob", AgentAudit.appendCommand([rec("cat /etc/hosts")])).contains("@@ok"))
        // Bob takes carl's name before carl ever writes.
        _ = try await as_("bob", "echo '{}' > \(AgentAudit.store)/carl.log")
        #expect(try await as_("carl", AgentAudit.appendCommand([rec("whoami")])).contains("@@blocked"))

        let alice = AgentAudit.parse(try await as_("alice", AgentAudit.readCommand()))
        #expect(alice.entries.map(\.user) == ["alice"] && alice.entries.first?.record.detail == "ls /srv", "only your own")
        #expect(try await as_("bob", "cat \(AgentAudit.store)/alice.log 2>/dev/null || echo denied") == "denied\n")
        let all = AgentAudit.parse(try await as_("root", AgentAudit.readCommand()))
        #expect(Set(all.entries.map(\.user)) == ["alice", "bob"])
        #expect(all.foreign == ["carl.log (bob)"])

        let off = AgentAudit.turnOffChange()
        _ = try await as_("root", off.script(id: ConfigChange.makeID(title: off.title)))
        #expect(try await as_("alice", AgentAudit.appendCommand([rec("y")])).contains("@@off"))
        #expect(AgentAudit.parse(try await as_("root", AgentAudit.readCommand())).entries.count == 2, "logs stay")
        _ = try await host("docker rm -f \(box) >/dev/null")
        await c.disconnect()
    }
}
