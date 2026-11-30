import Foundation

/// A security report to hand to a client: the score, every check with what was found, and the measures taken
/// (from the change history) with their dates. Markdown; the app also renders it as a PDF.
/// It never contains secrets: checks only describe settings, and changes only carry a title, a date and file paths.
public enum SecurityReport {
    public struct Input: Sendable {
        public var serverName: String
        public var date: Date
        public var checks: [SecurityAudit.Check]
        public var changes: [ConfigChange.Record]
        public init(serverName: String, date: Date, checks: [SecurityAudit.Check], changes: [ConfigChange.Record]) {
            self.serverName = serverName; self.date = date; self.checks = checks; self.changes = changes
        }
    }

    static func day(_ d: Date, _ locale: Locale) -> String {
        d.formatted(Date.FormatStyle(date: .long, time: .omitted).locale(locale))
    }

    static func level(_ l: SecurityAudit.Level) -> String {
        switch l {
        case .good: String(localized: "OK")
        case .warn: String(localized: "Attention")
        case .bad: String(localized: "Fix needed")
        }
    }

    static func status(_ s: ConfigChange.Status) -> String? {
        switch s {
        case .applied: String(localized: "applied")
        case .rolledback: String(localized: "rolled back")
        case .failed: String(localized: "failed, undone")
        case .pending, .unknown: nil
        }
    }

    /// Table cells can't hold line breaks or pipes.
    static func cell(_ s: String) -> String {
        s.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
    }

    public static func markdown(_ input: Input, locale: Locale = .current) -> String {
        let score = SecurityAudit.score(input.checks)
        let open = input.checks.filter { $0.level != .good }.sorted { $0.level < $1.level }
        let good = input.checks.filter { $0.level == .good }
        var md = "# " + String(localized: "Security report: \(input.serverName)") + "\n\n"
        md += String(localized: "Checked on \(day(input.date, locale)) with Deckhand.") + "\n\n"
        md += "**" + String(localized: "Score: \(score) of 100") + "** · "
        md += String(localized: "\(good.count) of \(input.checks.count) checks passed") + "\n\n"

        if !open.isEmpty {
            md += "## " + String(localized: "Open points") + "\n\n"
            for c in open {
                md += "- **\(c.title)** (\(level(c.level))): \(c.detail)  \n  \(c.explanation)\n"
            }
            md += "\n"
        }
        md += "## " + String(localized: "All checks") + "\n\n"
        md += "| " + String(localized: "Check") + " | " + String(localized: "Result") + " | " + String(localized: "Found") + " |\n|---|---|---|\n"
        for c in input.checks.sorted(by: { ($0.level, $0.title) < ($1.level, $1.title) }) {
            md += "| \(cell(c.title)) | \(level(c.level)) | \(cell(c.detail)) |\n"
        }
        let measures = input.changes.compactMap { r in status(r.status).map { (r, $0) } }
        if !measures.isEmpty {
            md += "\n## " + String(localized: "Measures taken") + "\n\n"
            md += "| " + String(localized: "Date") + " | " + String(localized: "Measure") + " | " + String(localized: "Status") + " |\n|---|---|---|\n"
            for (r, s) in measures {
                md += "| \(day(r.created, locale)) | \(cell(r.title)) | \(s) |\n"
            }
            md += "\n" + String(localized: "Every measure was made with a backup of the changed files and can be rolled back.") + "\n"
        }
        md += "\n---\n" + String(localized: "This report lists settings only; it contains no passwords, keys or tokens.") + "\n"
        return md
    }

    /// File name like `security-report-web-1-2026-11-30`.
    public static func fileName(_ input: Input) -> String {
        let slug = input.serverName.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
            .reduce(into: "") { s, ch in if !(ch == "-" && s.hasSuffix("-")) { s.append(ch) } }
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        return "security-report-\(slug.isEmpty ? "server" : slug)-\(f.string(from: input.date))"
    }
}
