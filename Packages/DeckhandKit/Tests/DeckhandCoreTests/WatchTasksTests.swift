import Foundation
import Testing
@testable import DeckhandCore

struct WatchTasksTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func contextRoundTrip() {
        let tasks = [
            WatchTask(id: UUID(), title: "Fix the 502", server: "web-1", phase: .approval, step: "sudo systemctl restart nginx", started: t0, risky: false),
            WatchTask(id: UUID(), title: "Free disk", server: "db-1", phase: .running, step: "docker image prune", started: t0.addingTimeInterval(60)),
        ]
        let ctx = WatchTasks.context(tasks, sent: t0)
        #expect(WatchTasks.tasks(from: ctx) == tasks)
        #expect(WatchTasks.sent(from: ctx) == t0)
        #expect(WatchTasks.tasks(from: [:]).isEmpty)
        #expect(WatchTasks.tasks(from: ["tasks": Data("junk".utf8)]).isEmpty)
    }

    @Test func messages() throws {
        let task = WatchTask(id: UUID(), title: "x", server: "s", phase: .approval, step: "ls", started: t0, approval: "a1")
        let id = task.id
        let parsed = try #require(WatchTasks.parse(WatchTasks.message(.allow, for: task)))
        #expect(parsed.action == .allow && parsed.id == id && parsed.approval == "a1")
        #expect(try #require(WatchTasks.parse(["action": "deny", "id": id.uuidString])).approval == nil)
        #expect(WatchTasks.parse(["action": "sudo", "id": id.uuidString]) == nil)
        #expect(WatchTasks.parse(["action": "deny", "id": "nope"]) == nil)
    }

    @Test func orderAndSummary() {
        let run = WatchTask(id: UUID(), title: "a", server: "s", phase: .running, step: "", started: t0)
        let wait = WatchTask(id: UUID(), title: "b", server: "s", phase: .approval, step: "rm -rf build", started: t0.addingTimeInterval(9))
        let limit = WatchTask(id: UUID(), title: "c", server: "s", phase: .waiting, step: "", started: t0.addingTimeInterval(-5))
        #expect(WatchTasks.ordered([run, wait, limit]).map(\.title) == ["b", "c", "a"])
        #expect(WatchTasks.summary([run, wait, limit]) == .init(running: 2, waiting: 1))
        #expect(WatchTasks.summary([]).isEmpty)
    }

    @Test func riskyCallsCanOnlyBeDenied() {
        var t = WatchTask(id: UUID(), title: "x", server: "s", phase: .approval, step: "rm -rf /var/www", started: t0, risky: true, approval: "a1")
        #expect(!t.canAllowOnWatch)
        t.risky = false
        #expect(t.canAllowOnWatch)
        t.approval = nil
        #expect(!t.canAllowOnWatch, "no Allow while the watch doesn't know which approval it shows")
        t.approval = "a1"
        t.phase = .running
        #expect(!t.canAllowOnWatch)
    }

    /// An answer counts only for the approval the watch showed, never for a newer one; Allow never for a risky call.
    @Test func answersNameTheirApproval() {
        #expect(WatchTasks.accepts(.allow, approval: "a2", waitingFor: "a2", risky: false))
        #expect(WatchTasks.accepts(.deny, approval: "a2", waitingFor: "a2", risky: true))
        #expect(!WatchTasks.accepts(.allow, approval: "a2", waitingFor: "a2", risky: true))
        #expect(!WatchTasks.accepts(.allow, approval: "a1", waitingFor: "a2", risky: false), "a late tap for an older request")
        #expect(!WatchTasks.accepts(.deny, approval: "a1", waitingFor: "a2", risky: false))
        #expect(!WatchTasks.accepts(.allow, approval: nil, waitingFor: "a2", risky: false))
    }
}
