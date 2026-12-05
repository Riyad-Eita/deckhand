import Foundation

/// The team's audit log: every agent action, per person. Each Linux account appends what its agents did (commands,
/// files, tools — with the task, the engine and the device) to its own file in `/var/lib/deckhand/audit`. The folder
/// is `1733`: everyone can add their own file, nobody can list or read the others' — except root, so admins see
/// everyone's log through sudo and each person sees their own. Who did it is the file's owner, not what the file says.
public enum AgentAudit {
    public static let store = "/var/lib/deckhand/audit"

    public struct Record: Codable, Sendable, Hashable {
        public var at: Int
        public var task: String
        public var engine: String
        public var kind: String
        public var detail: String
        public var failed: Bool?
        public var device: String
        public var server: String
    }

    /// Records for the entries not sent yet. Commands and paths are redacted before they leave the device.
    public static func records(_ entries: [ActionLog.Entry], task: String, engine: String, device: String, server: String) -> [Record] {
        entries.map { e in
            Record(at: Int((e.date ?? Date()).timeIntervalSince1970), task: String(task.prefix(120)), engine: engine,
                   kind: e.kind.rawValue, detail: String(Secrets.redact(e.detail).prefix(400)), failed: e.failed,
                   device: String(device.prefix(60)), server: String(server.prefix(80)))
        }
    }

    /// Appends to this account's own file. Prints `@@ok`, `@@off` when the team audit log isn't turned on, or
    /// `@@blocked` when the name is taken by someone else's file, a symlink or a hard link.
    public static func appendCommand(_ records: [Record], store: String = store) -> String? {
        guard !records.isEmpty else { return nil }
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]
        let lines = records.compactMap { try? e.encode($0) }.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n")
        return """
            S=\(store); [ -d $S ] && [ -w $S ] || { echo '@@off'; exit 0; }
            F=$S/$(id -un).log; umask 077
            \(ShellQuote.safeToAppend("\"$F\"")) || { echo '@@blocked'; exit 0; }
            printf '%s\\n' \(ShellQuote.quote(lines)) >> "$F" && echo '@@ok'
            """
    }

    public struct Entry: Sendable, Hashable, Identifiable {
        public var user: String
        public var record: Record
        public var date: Date { Date(timeIntervalSince1970: TimeInterval(record.at)) }
        public var id: String { "\(user)-\(record.at)-\(record.kind)-\(record.detail.hashValue)" }
    }

    /// Everyone's log (run as root) or this account's own (run as the user): `@@a <owner> <json>` lines. A file only
    /// counts for the account that owns it and is named after it.
    public static func readCommand(lines: Int = 400, store: String = store) -> String {
        """
        S=\(store); [ -d $S ] || { echo '@@off'; exit 0; }
        seen=" "
        for f in $S/*.log "$S/$(id -un).log"; do [ -f "$f" ] && [ -r "$f" ] && [ ! -L "$f" ] || continue
          case "$seen" in *" $f "*) continue ;; esac; seen="$seen$f "
          o=$(stat -c %U "$f" 2>/dev/null || stat -f %Su "$f")
          [ "$(basename "$f")" = "$o.log" ] || { echo "@@foreign $o $(basename "$f")"; continue; }
          tail -n \(max(1, min(lines, 5000))) "$f" | sed "s/^/@@a $o /"
        done
        true
        """
    }

    /// `foreign`: files named after one account but owned by another (someone tried to take that name).
    public static func parse(_ out: String) -> (on: Bool, entries: [Entry], foreign: [String]) {
        var entries: [Entry] = []
        var foreign: [String] = []
        let d = JSONDecoder()
        for line in out.split(separator: "\n") {
            if line.hasPrefix("@@foreign ") {
                let p = line.split(separator: " ").map(String.init)
                if p.count == 3 { foreign.append("\(p[2]) (\(p[1]))") }
                continue
            }
            guard line.hasPrefix("@@a ") else { continue }
            let p = line.split(separator: " ", maxSplits: 2).map(String.init)
            guard p.count == 3, let r = try? d.decode(Record.self, from: Data(p[2].utf8)) else { continue }
            entries.append(Entry(user: p[1], record: r))
        }
        return (!out.contains("@@off"), entries.sorted { $0.record.at > $1.record.at }, foreign)
    }

    /// Root: creates the folder. Existing logs stay.
    public static func turnOnChange() -> ConfigChange {
        ConfigChange(title: "Turn on the team audit log", files: [],
                     apply: "mkdir -p \(store) && chown root:root \(store) && chmod 1733 \(store)",
                     validate: "[ -d \(store) ]", reload: "true")
    }

    /// Root: stops new records (the folder becomes read-only); the logs stay for review.
    public static func turnOffChange() -> ConfigChange {
        ConfigChange(title: "Turn off the team audit log", files: [], apply: "[ -d \(store) ] && chmod 0700 \(store) || true",
                     validate: "true", reload: "true")
    }
}
