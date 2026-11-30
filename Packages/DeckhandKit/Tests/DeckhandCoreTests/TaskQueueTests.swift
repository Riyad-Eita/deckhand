import Foundation
import Testing
@testable import DeckhandCore

struct TaskQueueTests {
    final class Calls: @unchecked Sendable {
        private let lock = NSLock(); private var list: [String] = []
        func add(_ s: String) { lock.withLock { list.append(s) } }
        var all: [String] { lock.withLock { list } }
    }

    let up = UUID(), down = UUID()
    func item(_ server: UUID, _ minutesAgo: Double, app: Bool = false) -> TaskQueue.Item {
        TaskQueue.Item(id: UUID(), server: server, queuedAt: Date(timeIntervalSinceNow: -minutesAgo * 60), needsApp: app)
    }

    @Test func startsReachableOldestFirstAndAsksEachServerOnce() async {
        let a = item(up, 5), b = item(down, 10), c = item(up, 20)
        let calls = Calls()
        let started = await TaskQueue.drain([a, b, c], inBackground: false,
                                            reachable: { calls.add("ping \($0 == up ? "up" : "down")"); return $0 == up },
                                            start: { calls.add("start \($0.id == c.id ? "c" : "a")"); return true })
        #expect(started == [c.id, a.id])
        #expect(calls.all == ["ping up", "start c", "ping down", "start a"])
    }

    @Test func backgroundLeavesAppTasks() async {
        let cli = item(up, 3), own = item(up, 4, app: true)
        let started = await TaskQueue.drain([cli, own], inBackground: true, reachable: { _ in true }, start: { _ in true })
        #expect(started == [cli.id])
        let foreground = await TaskQueue.drain([cli, own], inBackground: false, reachable: { _ in true }, start: { _ in true })
        #expect(Set(foreground) == [cli.id, own.id])
    }

    @Test func aStartThatFailsStaysQueued() async {
        let a = item(up, 1)
        #expect(await TaskQueue.drain([a], inBackground: false, reachable: { _ in true }, start: { _ in false }).isEmpty)
        #expect(await TaskQueue.drain([a], inBackground: false, reachable: { _ in false }, start: { _ in true }).isEmpty)
    }
}
