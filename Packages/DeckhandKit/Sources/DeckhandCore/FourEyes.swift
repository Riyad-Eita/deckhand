import Foundation

/// Four-eyes approvals: on a server where the owner turned them on, a risky action needs a second person — a
/// different Linux account on the approver list — to approve it on their own device before it runs.
///
/// Everything lives on the server, no backend: the policy in `/etc/deckhand/four-eyes.json` (root, readable by all),
/// requests and decisions as files in `/var/lib/deckhand/approvals` (group `deckhand-4eyes`, setgid + sticky). Who
/// approved is the **owner of the decision file**, which nobody but root can fake; the sticky bit stops people from
/// deleting or replacing each other's files. Each person appends to their own log file, so the approvals log shows
/// both sides. A teammate with sudo could bypass this — it guards against single taps and mistakes, not root.
public enum FourEyes {
    public static let policyPath = "/etc/deckhand/four-eyes.json"
    public static let store = "/var/lib/deckhand/approvals"
    public static let group = "deckhand-4eyes"

    public struct Policy: Codable, Sendable, Hashable {
        /// Every command the danger check flags (rm -rf, dropping databases, shutdown …) needs a second approval.
        public var dangerous: Bool
        /// Commands containing one of these (case-insensitive) need one too.
        public var patterns: [String]
        /// Linux users who may give the second approval.
        public var approvers: [String]
        /// A request expires after this many minutes.
        public var minutes: Int

        public init(dangerous: Bool = true, patterns: [String] = [], approvers: [String] = [], minutes: Int = 30) {
            self.dangerous = dangerous; self.patterns = patterns; self.approvers = approvers; self.minutes = minutes
        }

        /// Why `command` needs a second approval, or nil.
        public func reason(command: String, danger: String?) -> String? {
            if dangerous, let danger { return danger }
            let c = command.lowercased()
            if let p = patterns.first(where: { !$0.isEmpty && c.contains($0.lowercased()) }) {
                return String(localized: "Matches “\(p)”")
            }
            return nil
        }

        /// Why this tool call needs a second approval, or nil.
        public func reason(for call: ToolCall) -> String? {
            reason(command: FourEyes.describe(call), danger: DangerCheck.assess(call))
        }

        public var problem: String? {
            if approvers.isEmpty { return String(localized: "Pick at least one person who can approve.") }
            if let bad = approvers.first(where: { !Team.isValidUser($0) }) { return String(localized: "“\(bad)” isn't a valid user name.") }
            if !dangerous && patterns.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                return String(localized: "Choose what needs a second approval.")
            }
            if patterns.contains(where: { $0.contains("\n") || $0.count > 200 }) { return String(localized: "Keep each command pattern to one short line.") }
            if !(5...1440).contains(minutes) { return String(localized: "Requests expire after 5 to 1440 minutes.") }
            return nil
        }

        var json: String {
            let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]
            return String(decoding: (try? e.encode(self)) ?? Data(), as: UTF8.self)
        }
    }

    /// The command, or the tool and its path, as the approver sees it.
    public static func describe(_ call: ToolCall) -> String {
        if let c = call.input["command"]?.stringValue { return c }
        let path = call.input["path"]?.stringValue
        return path.map { "\(call.name) \($0)" } ?? call.name.replacingOccurrences(of: "__", with: " · ")
    }

    /// Stored per task: tool call id → who approved it.
    public static func decodeApprovals(_ s: String) -> [String: [String]] {
        (try? JSONDecoder().decode([String: [String]].self, from: Data(s.utf8))) ?? [:]
    }

    public static func encodeApprovals(_ a: [String: [String]]) -> String {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]
        return String(decoding: (try? e.encode(a)) ?? Data(), as: UTF8.self)
    }

    /// What the app knows about the server: the policy (nil: off), whether this account can use the store, who it is.
    public struct Setup: Sendable, Hashable {
        public var policy: Policy?
        public var member = false
        public var me = ""
    }

    public static let readCommand = """
        [ -f \(policyPath) ] && echo "@@policy $(tr -d '\\n' < \(policyPath))"
        [ -d \(store) ] && [ -w \(store) ] && echo '@@member'
        echo "@@me $(id -un)"
        """

    public static func parseSetup(_ out: String) -> Setup {
        var s = Setup()
        for line in out.split(separator: "\n").map(String.init) {
            if line.hasPrefix("@@policy ") { s.policy = try? JSONDecoder().decode(Policy.self, from: Data(line.dropFirst(9).utf8)) }
            else if line == "@@member" { s.member = true }
            else if line.hasPrefix("@@me ") { s.me = String(line.dropFirst(5)) }
        }
        return s
    }

    /// `owner mtime` of a file on GNU and BSD systems.
    static let statFn = #"st() { stat -c '%U %Y' "$1" 2>/dev/null || stat -f '%Su %m' "$1"; }"#

    public static func makeID() -> String { String(UUID().uuidString.lowercased().filter(\.isHexDigit).prefix(12)) }
    static func validID(_ id: String) -> Bool { id.range(of: "^[0-9a-f]{12}$", options: .regularExpression) != nil }

    static func json(_ object: [String: Any]) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data(), as: UTF8.self)
    }

    /// Appends `{"at":<server time>, …}` to this account's own log — never through a link another member planted.
    static func logLine(_ fields: [String: Any], store: String) -> String {
        let rest = json(fields).dropFirst()   // without "{"
        return #"L=\#(store)/log-$(id -un); \#(ShellQuote.safeToAppend("\"$L\"")) && "#
            + #"printf '{"at":%s,%s\n' "$(date +%s)" \#(ShellQuote.quote(String(rest))) >> "$L""#
    }

    /// Asks for a second approval. Prints `@@requested`, `@@nostore` (this account can't ask) or `@@exists`.
    public static func requestCommand(id: String, command: String, reason: String, device: String, where folder: String, store: String = store) -> String? {
        guard validID(id) else { return nil }
        let body = json(["command": String(command.prefix(4000)), "reason": String(reason.prefix(300)), "device": String(device.prefix(60)), "folder": String(folder.prefix(300))])
        return """
            S=\(store); [ -d $S ] && [ -w $S ] || { echo '@@nostore'; exit 0; }
            umask 027
            ( set -C; printf '%s\\n' \(ShellQuote.quote(body)) > $S/r-\(id).json ) 2>/dev/null || { echo '@@exists'; exit 0; }
            \(logLine(["id": id, "event": "requested", "device": String(device.prefix(60)), "command": String(command.prefix(300))], store: store))
            find $S -maxdepth 1 -user "$(id -un)" -name '[ra]-*.json' -mtime +30 -delete 2>/dev/null
            echo '@@requested'
            """
    }

    /// The requester's view of one request: decisions with their files' owners. Lines
    /// `@@decision <owner> <mtime> <file user> <json>`, `@@now <epoch>`, `@@me <user>`, `@@request <owner> <mtime>`.
    public static func checkCommand(id: String, store: String = store) -> String? {
        guard validID(id) else { return nil }
        return """
            S=\(store); \(statFn)
            [ -f $S/r-\(id).json ] && echo "@@request $(st $S/r-\(id).json)"
            for f in $S/a-\(id)-*.json; do [ -f "$f" ] || continue
              u=$(basename "$f" .json); u=${u#a-\(id)-}
              echo "@@decision $(st "$f") $u $(tr -d '\\n' < "$f")"
            done
            echo "@@now $(date +%s)"; echo "@@me $(id -un)"
            """
    }

    public enum Decision: Sendable, Hashable {
        case waiting
        case approved(by: String, device: String)
        case denied(by: String, note: String?)
        case expired
        /// The request file is gone or isn't this account's.
        case invalid
    }

    /// Only a decision file owned by a different account on the approver list, written before the request expired,
    /// counts. One deny is enough to stop the action, whatever the others said.
    public static func decision(_ out: String, policy: Policy) -> Decision {
        var me = "", now = 0, request: (owner: String, at: Int)?
        var decisions: [(owner: String, at: Int, fileUser: String, json: String)] = []
        for line in out.split(separator: "\n").map(String.init) {
            let p = line.split(separator: " ", maxSplits: 4).map(String.init)
            switch p.first {
            case "@@me": me = p.count > 1 ? p[1] : ""
            case "@@now": now = p.count > 1 ? Int(p[1]) ?? 0 : 0
            case "@@request" where p.count > 2: request = (p[1], Int(p[2]) ?? 0)
            case "@@decision" where p.count > 4: if let at = Int(p[2]) { decisions.append((p[1], at, p[3], p[4])) }
            default: break
            }
        }
        guard let request, request.owner == me, !me.isEmpty else { return .invalid }
        let deadline = request.at + policy.minutes * 60
        var approval: Decision?
        for d in decisions where d.owner == d.fileUser && d.owner != me && policy.approvers.contains(d.owner) && d.at <= deadline {
            guard let v = try? JSONDecoder().decode(DecisionFile.self, from: Data(d.json.utf8)) else { continue }
            if !v.ok { return .denied(by: d.owner, note: v.note) }
            approval = approval ?? .approved(by: d.owner, device: v.device ?? "")
        }
        if let approval { return approval }
        if now > deadline { return .expired }
        return .waiting
    }

    struct DecisionFile: Codable { var ok: Bool; var device: String?; var note: String? }

    public struct Request: Sendable, Hashable, Identifiable {
        public var id: String
        public var user: String
        public var command: String
        public var reason: String
        public var device: String
        public var folder: String
        public var created: Date
    }

    /// Open requests of other people (newest first) — for approvers. Lines `@@req <id> <owner> <mtime> <json>` and
    /// `@@answered <id> <file owner> <named user>`.
    public static func pendingCommand(store: String = store) -> String {
        """
        S=\(store); \(statFn)
        for f in $S/r-*.json; do [ -f "$f" ] || continue
          id=$(basename "$f" .json); id=${id#r-}
          echo "@@req $id $(st "$f") $(tr -d '\\n' < "$f")"
        done
        for f in $S/a-*.json; do [ -f "$f" ] || continue
          n=$(basename "$f" .json); n=${n#a-}
          echo "@@answered ${n%%-*} $(st "$f" | cut -d' ' -f1) ${n#*-}"
        done
        echo "@@now $(date +%s)"; echo "@@me $(id -un)"
        """
    }

    public static func parsePending(_ out: String, policy: Policy) -> [Request] {
        var me = "", now = 0
        var list: [Request] = []
        var answered = Set<String>()
        for line in out.split(separator: "\n").map(String.init) {
            let p = line.split(separator: " ", maxSplits: 4).map(String.init)
            switch p.first {
            case "@@answered" where p.count > 3:
                // Only a decision file its named approver really owns closes a request (a forged one doesn't hide it).
                if p[2] == p[3], policy.approvers.contains(p[2]) { answered.insert(p[1]) }
            case "@@me": me = p.count > 1 ? p[1] : ""
            case "@@now": now = p.count > 1 ? Int(p[1]) ?? 0 : 0
            case "@@req" where p.count > 4:
                guard validID(p[1]), let at = Int(p[3]), let v = try? JSONDecoder().decode([String: String].self, from: Data(p[4].utf8)) else { continue }
                list.append(Request(id: p[1], user: p[2], command: v["command"] ?? "", reason: v["reason"] ?? "", device: v["device"] ?? "",
                                    folder: v["folder"] ?? "", created: Date(timeIntervalSince1970: TimeInterval(at))))
            default: break
            }
        }
        let fresh = TimeInterval(now - policy.minutes * 60)
        return list.filter { $0.user != me && !answered.contains($0.id) && $0.created.timeIntervalSince1970 >= fresh }.sorted { $0.created > $1.created }
    }

    /// Approves or denies someone else's request from this account. Prints `@@ok`, `@@own`, `@@gone`, `@@expired` (older
    /// than `minutes`, by the server's clock) or `@@decided`.
    public static func decideCommand(id: String, approve: Bool, device: String, note: String? = nil, minutes: Int,
                                     store: String = store) -> String? {
        guard validID(id) else { return nil }
        var body: [String: Any] = ["ok": approve, "device": String(device.prefix(60))]
        if let note, !note.isEmpty { body["note"] = String(note.prefix(300)) }
        return """
            S=\(store); me=$(id -un); \(statFn)
            [ -f $S/r-\(id).json ] || { echo '@@gone'; exit 0; }
            [ "$(st $S/r-\(id).json | cut -d' ' -f1)" = "$me" ] && { echo '@@own'; exit 0; }
            [ $(( $(date +%s) - $(st $S/r-\(id).json | cut -d' ' -f2) )) -gt \(max(minutes, 1) * 60) ] && { echo '@@expired'; exit 0; }
            umask 027
            ( set -C; printf '%s\\n' \(ShellQuote.quote(json(body))) > $S/a-\(id)-$me.json ) 2>/dev/null || { echo '@@decided'; exit 0; }
            \(logLine(["id": id, "event": approve ? "approved" : "denied", "device": String(device.prefix(60))], store: store))
            echo '@@ok'
            """
    }

    /// The requester notes that the approved action ran (or failed).
    public static func ranCommand(id: String, ok: Bool, store: String = store) -> String? {
        guard validID(id) else { return nil }
        return logLine(["id": id, "event": ok ? "ran" : "failed"], store: store) + "; echo '@@ok'"
    }

    public struct LogEntry: Sendable, Hashable, Identifiable {
        public var at: Date
        public var user: String
        public var request: String
        public var event: String
        public var device: String
        public var command: String
        public var id: String { "\(request)-\(user)-\(event)-\(Int(at.timeIntervalSince1970))" }
    }

    /// Everyone's log lines, each attributed to its file's owner.
    public static func logCommand(store: String = store) -> String {
        """
        \(statFn)
        for f in \(store)/log-*; do [ -f "$f" ] && [ ! -L "$f" ] || continue
          o=$(st "$f" | cut -d' ' -f1); n=$(basename "$f"); [ "log-$o" = "$n" ] || continue
          tail -n 300 "$f" | sed "s/^/@@log $o /"
        done
        true
        """
    }

    public static func parseLog(_ out: String) -> [LogEntry] {
        out.split(separator: "\n").compactMap { line -> LogEntry? in
            let p = line.split(separator: " ", maxSplits: 2).map(String.init)
            guard p.count == 3, p[0] == "@@log", let v = try? JSONValue.parse(Data(p[2].utf8)),
                  let at = v["at"]?.intValue, let id = v["id"]?.stringValue, let event = v["event"]?.stringValue else { return nil }
            return LogEntry(at: Date(timeIntervalSince1970: TimeInterval(at)), user: p[1], request: id, event: event,
                            device: v["device"]?.stringValue ?? "", command: v["command"]?.stringValue ?? "")
        }
        .sorted { $0.at > $1.at }
    }

    /// Root: the group with everyone who may ask or approve, the shared folder, and the policy.
    public static func setupChange(_ policy: Policy, members: [String]) -> ConfigChange? {
        guard policy.problem == nil else { return nil }
        let users = Array(Set(members + policy.approvers)).filter(Team.isValidUser).sorted()
        return ConfigChange(
            title: "Turn on four-eyes approvals", files: [policyPath],
            apply: """
                getent group \(group) >/dev/null || groupadd \(group)
                for u in \(users.joined(separator: " ")); do id "$u" >/dev/null 2>&1 && usermod -aG \(group) "$u"; done
                mkdir -p \(store) && chown root:\(group) \(store) && chmod 3770 \(store)
                mkdir -p /etc/deckhand && printf '%s\\n' \(ShellQuote.quote(policy.json)) > \(policyPath) && chmod 644 \(policyPath)
                """,
            validate: "python3 -c 'import json,sys; json.load(open(sys.argv[1]))' \(policyPath) 2>/dev/null || grep -q approvers \(policyPath)",
            reload: "true")
    }

    public static func turnOffChange() -> ConfigChange {
        ConfigChange(title: "Turn off four-eyes approvals", files: [policyPath], apply: "rm -f \(policyPath)", validate: "true", reload: "true")
    }
}
