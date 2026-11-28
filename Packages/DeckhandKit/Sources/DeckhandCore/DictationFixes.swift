import Foundation

/// Speech recognition doesn't know server words: fixes the usual mishearings in dictated text ("ginks" → nginx).
/// Whole words only, case-insensitive; the rest of the sentence is left alone.
public enum DictationFixes {
    static let table: [(pattern: String, replacement: String)] = [
        (#"\b(?:engine ?x|engine-x|ginks|jinx|n jinx|en jinx|nginex|ngins)\b"#, "nginx"),
        (#"\bsystem ?(?:ctl|control|cuddle)\b"#, "systemctl"),
        (#"\bjournal ?(?:ctl|control)\b"#, "journalctl"),
        (#"\bdocker compose\b"#, "docker compose"),
        (#"\bt ?mux\b"#, "tmux"),
        (#"\bpost ?gres(?:s|ql)?\b"#, "Postgres"),
        (#"\bpseudo\b(?= (?:apt|systemctl|nginx|docker|reboot|restart|su\b))"#, "sudo"),
        (#"\bcron ?tab\b"#, "crontab"),
        (#"\bnode ?j ?s\b"#, "Node.js"),
        (#"\bget hub\b"#, "GitHub"),
        (#"\bcode ?x\b"#, "Codex"),
        (#"\bclod code\b|\bcloud code\b"#, "Claude Code"),
        (#"\bkubernetes|cooper netties|kuber nettis\b"#, "Kubernetes"),
        (#"\bcaddy file\b"#, "Caddyfile"),
    ]

    public static func apply(_ text: String) -> String {
        var out = text
        for (p, r) in table {
            out = out.replacingOccurrences(of: p, with: r, options: [.regularExpression, .caseInsensitive])
        }
        return out
    }
}
