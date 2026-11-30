import Foundation
import Testing
@testable import DeckhandCore

struct RunbookTests {
    final class Log: @unchecked Sendable {
        private let lock = NSLock(); private var items: [(UUID, Int, RunbookRun.StepState)] = []
        func add(_ s: UUID, _ i: Int, _ st: RunbookRun.StepState) { lock.withLock { items.append((s, i, st)) } }
        func last(_ s: UUID, _ i: Int) -> RunbookRun.StepState? { lock.withLock { items.last { $0.0 == s && $0.1 == i }?.2 } }
        func states(_ s: UUID, _ i: Int) -> [RunbookRun.StepState] { lock.withLock { items.filter { $0.0 == s && $0.1 == i }.map(\.2) } }
    }

    private func dir() -> String {
        let d = FileManager.default.temporaryDirectory.appending(path: "runbook-\(UUID().uuidString.prefix(8))").path
        try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        return d
    }

    @Test func stepsRunInOrderWithChecks() async {
        let d = dir()
        let book = Runbook(title: "Deploy", steps: [
            .init(title: "Fetch", command: "echo v2 > '\(d)/version'"),
            .init(title: "Switch", command: "cp '\(d)/version' '\(d)/current'", check: "grep -q v2 '\(d)/current'"),
            .init(command: "cat '\(d)/current'"),
        ])
        let id = UUID(), log = Log()
        await RunbookRun.run(book, on: [FleetRun.Target(id: id) { LocalShell() }], parallel: false,
                             gate: { _, _ in .run }, update: { log.add($0, $1, $2) })
        #expect(log.states(id, 0).first == .running)
        if case .done(let out, _) = log.last(id, 2) { #expect(out == "v2") } else { Issue.record("last step not done") }
        if case .done(let out, _) = log.last(id, 1) { #expect(!out.contains("@@deckhand")) } else { Issue.record("check step not done") }
    }

    @Test func aFailedCheckStopsTheServerAndTheRest() async {
        let book = Runbook(title: "Restart", steps: [
            .init(command: "true", check: "false"),
            .init(command: "echo never"),
        ])
        let a = UUID(), b = UUID(), log = Log()
        await RunbookRun.run(book, on: [FleetRun.Target(id: a) { LocalShell() }, FleetRun.Target(id: b) { LocalShell() }], parallel: false,
                             gate: { _, _ in .run }, update: { log.add($0, $1, $2) })
        if case .failed(let out) = log.last(a, 0) { #expect(out.contains("check failed")) } else { Issue.record("check did not fail") }
        #expect(log.last(a, 1) == .skipped)
        #expect(log.last(b, 0) == .skipped && log.last(b, 1) == .skipped)
        #expect(!log.states(b, 0).contains(.running))
    }

    @Test func aFailedCommandSkipsItsCheck() async {
        let book = Runbook(title: "x", steps: [.init(command: "echo out; exit 3", check: "echo checked")])
        let id = UUID(), log = Log()
        await RunbookRun.run(book, on: [FleetRun.Target(id: id) { LocalShell() }], parallel: true, gate: { _, _ in .run }, update: { log.add($0, $1, $2) })
        if case .failed(let out) = log.last(id, 0) {
            #expect(out.contains("Exit code 3") && out.contains("out") && !out.contains("checked"))
        } else { Issue.record("not failed") }
    }

    @Test func pausedStepsWaitForTheGate() async {
        let book = Runbook(title: "Rotate", steps: [
            .init(command: "echo one"),
            .init(command: "echo two", pause: true),
            .init(command: "echo three", pause: true),
            .init(command: "echo four"),
        ])
        let id = UUID(), log = Log()
        await RunbookRun.run(book, on: [FleetRun.Target(id: id) { LocalShell() }], parallel: false,
                             gate: { _, i in i == 1 ? .skip : .stop }, update: { log.add($0, $1, $2) })
        #expect(log.states(id, 1) == [.paused, .skipped])
        #expect(log.states(id, 2).first == .paused && log.last(id, 2) == .skipped)
        #expect(log.last(id, 3) == .skipped)
        if case .done = log.last(id, 0) {} else { Issue.record("first step not done") }
    }

    @Test func parallelServersEachRunAll() async {
        let book = Runbook(title: "Check", steps: [.init(command: "echo ok")])
        let ids = [UUID(), UUID(), UUID()], log = Log()
        await RunbookRun.run(book, on: ids.map { id in FleetRun.Target(id: id) { LocalShell() } }, parallel: true,
                             gate: { _, _ in .run }, update: { log.add($0, $1, $2) })
        for id in ids { if case .done(let out, _) = log.last(id, 0) { #expect(out == "ok") } else { Issue.record("not done") } }
    }

    @Test func placeholdersAcrossSteps() {
        let book = Runbook(title: "Restore", steps: [
            .init(command: "pg_restore -d {{db:shop}} {{file}}"),
            .init(command: "echo done", check: "psql -d {{db}} -c 'select 1'"),
        ])
        #expect(book.placeholders.map(\.name) == ["db", "file"])
        #expect(book.placeholders.first?.defaultValue == "shop")
        let filled = book.filled(["file": "/backups/today.dump"])
        #expect(filled.steps[0].command == "pg_restore -d shop /backups/today.dump")
        #expect(filled.steps[1].check == "psql -d shop -c 'select 1'")
        #expect(book.filled(["db": "crm", "file": "f"]).steps[1].check == "psql -d crm -c 'select 1'")
    }

    @Test func stepsFromAConversation() {
        let ok = ToolCall(id: "1", name: "run_command", input: ["command": "systemctl restart nginx"])
        let failed = ToolCall(id: "2", name: "run_command", input: ["command": "nginx -t"])
        let repeated = ToolCall(id: "3", name: "run_command", input: ["command": "systemctl restart nginx"])
        let read = ToolCall(id: "4", name: "read_file", input: ["path": "/etc/nginx/nginx.conf"])
        let check = ToolCall(id: "5", name: "run_command", input: ["command": "curl -fsS localhost", "description": "Site answers"])
        let messages = [
            Message(role: .user, blocks: [.text("fix nginx")]),
            Message(role: .assistant, blocks: [.toolUse(failed)]),
            Message(role: .user, blocks: [.toolResult(ToolResult(toolUseID: "2", content: "exit code: 1\nemerg"))]),
            Message(role: .assistant, blocks: [.toolUse(ok), .toolUse(read)]),
            Message(role: .user, blocks: [.toolResult(ToolResult(toolUseID: "1", content: "exit code: 0\n")), .toolResult(ToolResult(toolUseID: "4", content: "…"))]),
            Message(role: .assistant, blocks: [.toolUse(repeated), .toolUse(check)]),
            Message(role: .user, blocks: [.toolResult(ToolResult(toolUseID: "3", content: "")), .toolResult(ToolResult(toolUseID: "5", content: "<html>"))]),
        ]
        let steps = Runbook.steps(from: messages)
        #expect(steps.map(\.command) == ["systemctl restart nginx", "curl -fsS localhost"])
        #expect(steps.last?.displayTitle == "Site answers")
        #expect(steps.first?.displayTitle == "systemctl restart nginx")
    }

    @Test func dangerousStepsAreFlagged() {
        #expect(Runbook.Step(command: "rm -rf /var/www").danger != nil)
        #expect(Runbook.Step(command: "uptime").danger == nil)
    }

    @Test func codableRoundTrip() throws {
        let book = Runbook(title: "Deploy", notes: "Main site", steps: [.init(title: "Pull", command: "git pull", check: "test -f app", pause: true)])
        #expect(try JSONDecoder().decode(Runbook.self, from: JSONEncoder().encode(book)) == book)
    }
}
