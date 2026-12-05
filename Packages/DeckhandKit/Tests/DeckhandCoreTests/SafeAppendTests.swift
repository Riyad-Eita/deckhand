import Foundation
import Testing
@testable import DeckhandCore

#if os(macOS)
/// Shared log folders: another account can't plant a link to one of our files and have us append to it.
struct SafeAppendTests {
    let shell = LocalShell()
    let fm = FileManager.default

    private func setUp() async throws -> (store: String, me: String, victim: String) {
        let base = NSTemporaryDirectory() + "append-" + UUID().uuidString.prefix(8)
        try fm.createDirectory(atPath: base + "/store", withIntermediateDirectories: true)
        try "secret\n".write(toFile: base + "/bashrc", atomically: true, encoding: .utf8)
        let me = try await shell.run("id -un", timeout: .seconds(5)).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return (base + "/store", me, base + "/bashrc")
    }

    private func sh(_ c: String?) async throws -> String { try await shell.run(c!, timeout: .seconds(10)).stdout }

    private var record: AgentAudit.Record {
        AgentAudit.Record(at: 1, task: "t", engine: "e", kind: "command", detail: "ls", failed: nil, device: "d", server: "s")
    }

    @Test func auditRefusesPlantedLinks() async throws {
        let (store, me, victim) = try await setUp()
        defer { try? fm.removeItem(atPath: (store as NSString).deletingLastPathComponent) }
        let file = "\(store)/\(me).log"

        try fm.createSymbolicLink(atPath: file, withDestinationPath: victim)
        #expect(try await sh(AgentAudit.appendCommand([record], store: store)).contains("@@blocked"))
        #expect(try String(contentsOfFile: victim, encoding: .utf8) == "secret\n")
        #expect(AgentAudit.parse(try await sh(AgentAudit.readCommand(store: store))).entries.isEmpty, "readers skip links")

        try fm.removeItem(atPath: file)
        try fm.linkItem(atPath: victim, toPath: file)
        #expect(try await sh(AgentAudit.appendCommand([record], store: store)).contains("@@blocked"), "hard link")
        #expect(try String(contentsOfFile: victim, encoding: .utf8) == "secret\n")

        try fm.removeItem(atPath: file)
        #expect(try await sh(AgentAudit.appendCommand([record], store: store)).contains("@@ok"))
        #expect(try await sh(AgentAudit.appendCommand([record], store: store)).contains("@@ok"))
        #expect(AgentAudit.parse(try await sh(AgentAudit.readCommand(store: store))).entries.count == 2)
    }

    @Test func fourEyesLogRefusesPlantedLinks() async throws {
        let (store, me, victim) = try await setUp()
        defer { try? fm.removeItem(atPath: (store as NSString).deletingLastPathComponent) }
        let file = "\(store)/log-\(me)"
        let id = FourEyes.makeID()

        try fm.createSymbolicLink(atPath: file, withDestinationPath: victim)
        #expect(try await sh(FourEyes.ranCommand(id: id, ok: true, store: store)).contains("@@ok"))
        #expect(try String(contentsOfFile: victim, encoding: .utf8) == "secret\n")
        #expect(FourEyes.parseLog(try await sh(FourEyes.logCommand(store: store))).isEmpty)

        try fm.removeItem(atPath: file)
        _ = try await sh(FourEyes.ranCommand(id: id, ok: true, store: store))
        #expect(FourEyes.parseLog(try await sh(FourEyes.logCommand(store: store))).map(\.event) == ["ran"])
    }
}
#endif
