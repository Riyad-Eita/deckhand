import Foundation

/// Tasks written while offline: kept until their server answers, then started oldest first.
public enum TaskQueue {
    public struct Item: Sendable, Hashable, Identifiable {
        public var id: UUID
        public var server: UUID
        public var queuedAt: Date
        /// Own-key tasks run their agent loop in the app, so they only start while the app is open.
        public var needsApp: Bool
        public init(id: UUID, server: UUID, queuedAt: Date, needsApp: Bool) {
            self.id = id; self.server = server; self.queuedAt = queuedAt; self.needsApp = needsApp
        }
    }

    /// Starts every item whose server is reachable: each server is tried once (its items share the answer), oldest
    /// first. `inBackground`: items that need the app stay queued. Returns the ids that were started.
    public static func drain(
        _ items: [Item], inBackground: Bool,
        isolation: isolated (any Actor)? = #isolation,
        reachable: (UUID) async -> Bool,
        start: (Item) async -> Bool
    ) async -> [UUID] {
        var answers: [UUID: Bool] = [:]
        var started: [UUID] = []
        for item in items.sorted(by: { $0.queuedAt < $1.queuedAt }) {
            if inBackground && item.needsApp { continue }
            let ok: Bool
            if let known = answers[item.server] { ok = known } else {
                ok = await reachable(item.server)
                answers[item.server] = ok
            }
            guard ok else { continue }
            if await start(item) { started.append(item.id) }
        }
        return started
    }
}
