import Foundation
import Testing
@testable import DeckhandCore

@Suite struct SecurityReportTests {
    static let checks = [
        SecurityAudit.Check(id: "ssh.password", title: "Password logins", level: .bad, detail: "PasswordAuthentication yes",
                            explanation: "Bots guess passwords all day.", weight: 3, fix: nil, fixBlocked: nil),
        SecurityAudit.Check(id: "fw", title: "Firewall", level: .good, detail: "ufw active | 3 rules", explanation: "", weight: 2, fix: nil, fixBlocked: nil),
        SecurityAudit.Check(id: "updates", title: "Updates", level: .warn, detail: "4 waiting", explanation: "Security fixes wait.", weight: 1, fix: nil, fixBlocked: nil),
    ]
    static let changes = [
        ConfigChange.Record(id: "a", title: "Turn on the firewall", created: Date(timeIntervalSince1970: 1_795_000_000), files: ["/etc/ufw/user.rules"], status: .applied),
        ConfigChange.Record(id: "b", title: "Close SSH port 22", created: Date(timeIntervalSince1970: 1_795_100_000), files: [], status: .rolledback),
        ConfigChange.Record(id: "c", title: "Half done", created: Date(timeIntervalSince1970: 1_795_200_000), files: [], status: .pending),
    ]
    static let input = SecurityReport.Input(serverName: "Web 1 (Shop)", date: Date(timeIntervalSince1970: 1_795_300_000), checks: checks, changes: changes)

    @Test func scoreOpenPointsAndTable() {
        let md = SecurityReport.markdown(Self.input, locale: Locale(identifier: "en_US"))
        #expect(md.hasPrefix("# Security report: Web 1 (Shop)\n"))
        #expect(md.contains("**Score: \(SecurityAudit.score(Self.checks)) of 100** · 1 of 3 checks passed"))
        // open points: the bad one before the warning
        let bad = md.range(of: "- **Password logins** (Fix needed)")!, warn = md.range(of: "- **Updates** (Attention)")!
        #expect(bad.lowerBound < warn.lowerBound)
        #expect(md.contains("| Firewall | OK | ufw active \\| 3 rules |"))   // a pipe in a cell doesn't break the table
    }

    @Test func onlyFinishedMeasuresWithDates() {
        let md = SecurityReport.markdown(Self.input, locale: Locale(identifier: "en_US"))
        #expect(md.contains("| Turn on the firewall | applied |"))
        #expect(md.contains("| Close SSH port 22 | rolled back |"))
        #expect(!md.contains("Half done"))
        #expect(md.contains("November"))   // dates are written out
        #expect(md.contains("contains no passwords, keys or tokens"))
    }

    @Test func noMeasuresSectionWithoutChanges() {
        var i = Self.input; i.changes = []
        #expect(!SecurityReport.markdown(i).contains("## Measures taken"))
    }

    @Test func fileName() {
        #expect(SecurityReport.fileName(Self.input).hasPrefix("security-report-web-1-shop-20"))
    }
}
