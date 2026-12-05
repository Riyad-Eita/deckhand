import Foundation
import Observation
import WatchConnectivity
import WidgetKit

/// The watch's copy of the iPhone's running tasks, and the way back for Allow / Deny.
@MainActor
@Observable
final class WatchStore: NSObject {
    static let shared = WatchStore()
    static let appGroup = "group.de.fs223.deckhand"
    static let contextKey = "watch.context"

    private(set) var tasks: [WatchTask] = []
    private(set) var updated: Date?
    /// Tasks whose answer is on its way to the iPhone.
    private(set) var sending: Set<UUID> = []
    var problem: String?

    private var seeded = false

    override init() {
        super.init()
        #if DEBUG
        if ProcessInfo.processInfo.environment["DECKHAND_SEED_WATCH"] == "1" { seed(); return }
        #endif
        if let saved = UserDefaults(suiteName: Self.appGroup)?.dictionary(forKey: Self.contextKey) { apply(saved, save: false) }
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    fileprivate func apply(_ context: [String: Any], save: Bool = true) {
        tasks = WatchTasks.ordered(WatchTasks.tasks(from: context))
        updated = WatchTasks.sent(from: context)
        sending.formIntersection(Set(tasks.filter { $0.phase == .approval }.map(\.id)))
        if save {
            UserDefaults(suiteName: Self.appGroup)?.set(context, forKey: Self.contextKey)
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    func answer(_ action: WatchTasks.Action, _ task: WatchTask) {
        guard task.phase == .approval, action == .deny || task.canAllowOnWatch else { return }
        problem = nil
        sending.insert(task.id)
        if seeded { finishSeeded(action, task.id); return }
        Self.send(action, task)
    }

    /// WatchConnectivity calls back on its own queue: the closures must not belong to the main actor.
    private nonisolated static func send(_ action: WatchTasks.Action, _ task: WatchTask) {
        let id = task.id
        WCSession.default.sendMessage(WatchTasks.message(action, for: task), replyHandler: { reply in
            let ok = reply["ok"] as? Bool ?? false
            Task { @MainActor in WatchStore.shared.answered(id, ok: ok) }
        }, errorHandler: { _ in
            Task { @MainActor in WatchStore.shared.unreachable(id) }
        })
    }

    private func answered(_ id: UUID, ok: Bool) {
        sending.remove(id)
        if ok, let i = tasks.firstIndex(where: { $0.id == id }) {
            tasks[i].phase = .running
            tasks[i].step = String(localized: "Working…")
        } else if !ok {
            problem = String(localized: "This was already answered on your iPhone.")
        }
    }

    private func unreachable(_ id: UUID) {
        sending.remove(id)
        problem = String(localized: "Your iPhone can't be reached. Answer in Deckhand on your iPhone.")
    }

    #if DEBUG
    /// DECKHAND_SEED_WATCH=1: two tasks waiting (one risky), one running — no iPhone needed.
    private func seed() {
        seeded = true
        let now = Date()
        tasks = WatchTasks.ordered([
            WatchTask(id: UUID(), title: "Fix the 502 on the shop", server: "web-1", phase: .approval,
                      step: "$ sudo systemctl restart nginx", started: now.addingTimeInterval(-240), approval: "a1"),
            WatchTask(id: UUID(), title: "Clean up old releases", server: "web-2", phase: .approval,
                      step: "$ rm -rf /var/www/releases/2026-0*", started: now.addingTimeInterval(-120), risky: true, approval: "a2"),
            WatchTask(id: UUID(), title: "Free up disk space", server: "db-1", phase: .running,
                      step: "$ docker image prune -af", started: now.addingTimeInterval(-600)),
        ])
        updated = now
    }
    #endif

    private func finishSeeded(_ action: WatchTasks.Action, _ id: UUID) {
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            answered(id, ok: true)   // denied or allowed, the agent goes on
        }
    }
}

extension WatchStore: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        nonisolated(unsafe) let context = session.receivedApplicationContext
        guard !context.isEmpty else { return }
        Task { @MainActor in WatchStore.shared.apply(context) }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        nonisolated(unsafe) let context = applicationContext
        Task { @MainActor in WatchStore.shared.apply(context) }
    }
}
