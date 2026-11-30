#if os(iOS) && !targetEnvironment(macCatalyst)
import DeckhandCore
import Foundation
import WatchConnectivity

/// Running tasks and approvals on the Apple Watch. The iPhone keeps the SSH connections: it sends the task list as
/// the session's application context (the watch keeps the latest), and the watch sends Allow / Deny back.
@MainActor
final class WatchBridge: NSObject {
    static let shared = WatchBridge()
    private var tasks: [UUID: WatchTask] = [:]
    /// The answer for a task that waits for an approval (set by the chat while it waits).
    private var approvals: [UUID: (Bool) -> Void] = [:]
    private var pushTask: Task<Void, Never>?

    func start() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
        #if DEBUG
        // DECKHAND_SEED_WATCHBRIDGE=1: one task waiting for approval; the answer lands in tmp/watch-answer.txt.
        if ProcessInfo.processInfo.environment["DECKHAND_SEED_WATCHBRIDGE"] == "1" {
            let id = UUID()
            set(id, title: "Fix the 502 on the shop", server: "web-1", phase: .approval, step: "$ sudo systemctl restart nginx")
            waitForApproval(id, risky: false) { allow in
                try? (allow ? "allow" : "deny").write(to: FileManager.default.temporaryDirectory.appending(path: "watch-answer.txt"), atomically: true, encoding: .utf8)
                WatchBridge.shared.approvalDone(id)
            }
        }
        #endif
    }

    func set(_ id: UUID, title: String, server: String, phase: WatchTask.Phase, step: String) {
        let old = tasks[id]
        tasks[id] = WatchTask(id: id, title: title, server: server, phase: phase, step: step,
                              started: old?.started ?? Date(), risky: phase == .approval ? old?.risky ?? false : false)
        // A new phase goes out right away; step changes within a phase at most every few seconds.
        schedulePush(now: old?.phase != phase)
    }

    func remove(_ id: UUID) {
        tasks[id] = nil; approvals[id] = nil
        schedulePush(now: true)
    }

    /// The chat waits for an approval of task `id`. A risky call (destructive, or against a house rule) can only be
    /// denied from the watch.
    func waitForApproval(_ id: UUID, risky: Bool, answer: @escaping (Bool) -> Void) {
        approvals[id] = { allow in if !(allow && risky) { answer(allow) } }
        tasks[id]?.risky = risky
        schedulePush(now: true)
    }

    func approvalDone(_ id: UUID) {
        approvals[id] = nil
        // Answered (here, on the iPhone or by voice): the watch stops offering the buttons.
        if tasks[id]?.phase == .approval {
            tasks[id]?.phase = .running
            tasks[id]?.step = String(localized: "Working…")
            tasks[id]?.risky = false
            schedulePush(now: true)
        }
    }

    /// Pushes now, or within a few seconds (a push already waiting is kept, so steady updates can't hold it off).
    private func schedulePush(now: Bool) {
        if !now, pushTask != nil { return }
        pushTask?.cancel()
        pushTask = Task {
            if !now { try? await Task.sleep(for: .seconds(3)) }
            guard !Task.isCancelled else { return }
            pushTask = nil
            push()
        }
    }

    private func push() {
        let session = WCSession.default
        guard WCSession.isSupported(), session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        try? session.updateApplicationContext(WatchTasks.context(WatchTasks.ordered(Array(tasks.values))))
    }

    @discardableResult
    fileprivate func handle(_ action: WatchTasks.Action, _ id: UUID) -> Bool {
        guard let answer = approvals.removeValue(forKey: id) else { return false }
        answer(action == .allow)
        return true
    }
}

extension WatchBridge: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        Task { @MainActor in WatchBridge.shared.push() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    /// Switching to another watch: activate again for the new one.
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in WatchBridge.shared.push() }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        nonisolated(unsafe) let reply = replyHandler
        guard let (action, id) = WatchTasks.parse(message) else { reply(["ok": false]); return }
        Task { @MainActor in
            let ok = WatchBridge.shared.handle(action, id)
            reply(["ok": ok])
            WatchBridge.shared.push()
        }
    }
}
#endif
