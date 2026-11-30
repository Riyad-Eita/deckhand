import Foundation

// Foundation only: this file is also compiled straight into the Watch app and its complication.

/// A running task as the Apple Watch shows it: no server address, no output, only what fits on the wrist.
public struct WatchTask: Codable, Hashable, Sendable, Identifiable {
    public enum Phase: String, Codable, Hashable, Sendable {
        case running, approval, waiting, done, failed
    }

    public var id: UUID
    public var title: String
    /// The server's display name.
    public var server: String
    public var phase: Phase
    /// What happens right now, or the command waiting for approval.
    public var step: String
    public var started: Date
    /// The waiting call looks destructive or breaks a house rule: the watch can only deny it.
    public var risky: Bool

    public init(id: UUID, title: String, server: String, phase: Phase, step: String, started: Date, risky: Bool = false) {
        self.id = id; self.title = title; self.server = server; self.phase = phase
        self.step = step; self.started = started; self.risky = risky
    }

    /// Allow can be tapped on the watch (deny always can, while the task waits).
    public var canAllowOnWatch: Bool { phase == .approval && !risky }
}

/// The messages between the iPhone and the Watch (WatchConnectivity dictionaries).
public enum WatchTasks {
    public enum Action: String, Sendable {
        case allow, deny
    }

    static let tasksKey = "tasks"
    static let sentKey = "sent"
    static let actionKey = "action"
    static let idKey = "id"

    /// The iPhone's whole list as an application context (the watch keeps the latest one).
    public static func context(_ tasks: [WatchTask], sent: Date = Date()) -> [String: Any] {
        let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970
        return [tasksKey: (try? e.encode(tasks)) ?? Data(), sentKey: sent.timeIntervalSince1970]
    }

    public static func tasks(from context: [String: Any]) -> [WatchTask] {
        guard let data = context[tasksKey] as? Data else { return [] }
        let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970
        return (try? d.decode([WatchTask].self, from: data)) ?? []
    }

    public static func sent(from context: [String: Any]) -> Date? {
        (context[sentKey] as? Double).map { Date(timeIntervalSince1970: $0) }
    }

    public static func message(_ action: Action, for id: UUID) -> [String: Any] {
        [actionKey: action.rawValue, idKey: id.uuidString]
    }

    public static func parse(_ message: [String: Any]) -> (action: Action, id: UUID)? {
        guard let a = (message[actionKey] as? String).flatMap(Action.init(rawValue:)),
              let id = (message[idKey] as? String).flatMap(UUID.init(uuidString:)) else { return nil }
        return (a, id)
    }

    /// Waiting for you first, then the longest-running.
    public static func ordered(_ tasks: [WatchTask]) -> [WatchTask] {
        tasks.sorted {
            let a = $0.phase == .approval, b = $1.phase == .approval
            if a != b { return a }
            return $0.started < $1.started
        }
    }

    /// What the complication shows.
    public struct Summary: Hashable, Sendable {
        public var running: Int
        public var waiting: Int
        public var isEmpty: Bool { running == 0 && waiting == 0 }
    }

    public static func summary(_ tasks: [WatchTask]) -> Summary {
        Summary(running: tasks.filter { $0.phase == .running || $0.phase == .waiting }.count,
                waiting: tasks.filter { $0.phase == .approval }.count)
    }
}
