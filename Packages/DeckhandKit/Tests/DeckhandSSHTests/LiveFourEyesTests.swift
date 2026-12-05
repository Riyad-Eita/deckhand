import Foundation
import Testing
@testable import DeckhandCore
@testable import DeckhandSSH

/// Four-eyes with real Linux accounts (DECKHAND_FOUREYES_HOST/PORT/USER/KEY, a Docker host; skipped without): a
/// throwaway Ubuntu container gets the root setup, then three accounts act in it — the requester, an approver and
/// someone outside the group. Checks that only the approver's own file approves, that nobody can approve their own
/// request, that outsiders can't ask, and that people can't delete each other's files.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["DECKHAND_FOUREYES_HOST"] != nil), .serialized)
struct LiveFourEyesTests {
    func connection() async throws -> SSHConnection {
        let env = ProcessInfo.processInfo.environment
        let key = try String(contentsOfFile: (env["DECKHAND_FOUREYES_KEY"]! as NSString).expandingTildeInPath, encoding: .utf8)
        let c = SSHConnection(endpoint: SSHEndpoint(host: env["DECKHAND_FOUREYES_HOST"]!, port: Int(env["DECKHAND_FOUREYES_PORT"] ?? "22")!, username: env["DECKHAND_FOUREYES_USER"]!),
                              credential: .privateKey(key, passphrase: nil))
        try await c.connect(pinnedHostKey: nil, trustNewHostKey: { _, _ in true })
        return c
    }

    @Test func twoPeopleOnARealServer() async throws {
        let c = try await connection()
        let image = ProcessInfo.processInfo.environment["DECKHAND_FOUREYES_IMAGE"] ?? "ubuntu:24.04"
        let box = "dh4e-\(FourEyes.makeID())"
        func host(_ cmd: String) async throws -> String { try await c.run(cmd, timeout: .seconds(180)).stdout }
        func as_(_ user: String, _ cmd: String?) async throws -> String {
            try await host("docker exec -u \(user) -w /tmp \(box) bash -c \(ShellQuote.quote(cmd!))")
        }
        _ = try await host("docker run -d --name \(box) \(image) sleep 600 >/dev/null && docker exec \(box) bash -c 'useradd -m alice; useradd -m bob; useradd -m carl'")

        let policy = FourEyes.Policy(dangerous: true, patterns: ["compose down"], approvers: ["alice", "bob"], minutes: 30)
        let change = try #require(FourEyes.setupChange(policy, members: ["alice", "bob", "ghost"]))
        let setupOut = try await as_("root", change.script(id: ConfigChange.makeID(title: change.title)))
        #expect(setupOut.contains("@@done"), "\(setupOut)")
        #expect(try await host("docker exec \(box) stat -c '%a %U %G' \(FourEyes.store)") == "3770 root \(FourEyes.group)\n")

        let alice = FourEyes.parseSetup(try await as_("alice", FourEyes.readCommand))
        #expect(alice.policy == policy && alice.member && alice.me == "alice")
        let carl = FourEyes.parseSetup(try await as_("carl", FourEyes.readCommand))
        #expect(carl.policy == policy && !carl.member, "everyone sees the rules; outsiders can't use the folder")

        let id = FourEyes.makeID()
        #expect(try await as_("alice", FourEyes.requestCommand(id: id, command: "docker compose down", reason: "Matches", device: "iPhone", where: "/srv")).contains("@@requested"))
        #expect(try await as_("carl", FourEyes.requestCommand(id: FourEyes.makeID(), command: "x", reason: "", device: "", where: "~")).contains("@@nostore"))
        #expect(try await as_("alice", FourEyes.decideCommand(id: id, approve: true, device: "iPhone", minutes: 30)).contains("@@own"))
        // Alice forges a decision in someone else's name: it's still her file.
        _ = try await as_("alice", "echo '{\"ok\":true}' > \(FourEyes.store)/a-\(id)-carl.json")
        #expect(FourEyes.decision(try await as_("alice", FourEyes.checkCommand(id: id)), policy: policy) == .waiting)
        // Bob can't remove Alice's request (sticky folder).
        #expect(try await as_("bob", "rm -f \(FourEyes.store)/r-\(id).json 2>/dev/null; [ -f \(FourEyes.store)/r-\(id).json ] && echo kept") == "kept\n")

        let pending = FourEyes.parsePending(try await as_("bob", FourEyes.pendingCommand()), policy: policy)
        #expect(pending.map(\.id) == [id] && pending.first?.user == "alice" && pending.first?.command == "docker compose down")
        #expect(FourEyes.parsePending(try await as_("alice", FourEyes.pendingCommand()), policy: policy).isEmpty, "not your own")
        #expect(try await as_("bob", FourEyes.decideCommand(id: id, approve: true, device: "Pixel 9", minutes: 30)).contains("@@ok"))
        #expect(FourEyes.decision(try await as_("alice", FourEyes.checkCommand(id: id)), policy: policy) == .approved(by: "bob", device: "Pixel 9"))
        _ = try await as_("alice", FourEyes.ranCommand(id: id, ok: true))

        let log = FourEyes.parseLog(try await as_("carl", FourEyes.logCommand()) + (try await as_("alice", FourEyes.logCommand())))
        #expect(Set(log.map { "\($0.user):\($0.event)" }).isSuperset(of: ["alice:requested", "bob:approved", "alice:ran"]), "\(log)")

        // A denial from the other approver on a second request.
        let id2 = FourEyes.makeID()
        _ = try await as_("bob", FourEyes.requestCommand(id: id2, command: "rm -rf /srv/x", reason: "Deletes", device: "Pixel 9", where: "/srv"))
        _ = try await as_("alice", FourEyes.decideCommand(id: id2, approve: false, device: "iPhone", note: "not today", minutes: 30))
        #expect(FourEyes.decision(try await as_("bob", FourEyes.checkCommand(id: id2)), policy: policy) == .denied(by: "alice", note: "not today"))

        // An old request can't be approved any more (the server's clock decides).
        let id3 = FourEyes.makeID()
        _ = try await as_("alice", FourEyes.requestCommand(id: id3, command: "docker compose down", reason: "Matches", device: "iPhone", where: "/srv"))
        _ = try await as_("alice", "touch -d '2 hours ago' \(FourEyes.store)/r-\(id3).json")
        #expect(try await as_("bob", FourEyes.decideCommand(id: id3, approve: true, device: "Pixel 9", minutes: 30)).contains("@@expired"))
        #expect(FourEyes.decision(try await as_("alice", FourEyes.checkCommand(id: id3)), policy: policy) == .expired)
        let off = FourEyes.turnOffChange()
        _ = try await as_("root", off.script(id: ConfigChange.makeID(title: off.title)))
        #expect(FourEyes.parseSetup(try await as_("alice", FourEyes.readCommand)).policy == nil)

        _ = try await host("docker rm -f \(box) >/dev/null")
        await c.disconnect()
    }
}
