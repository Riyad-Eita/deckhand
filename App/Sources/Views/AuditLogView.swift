import DeckhandCore
import SwiftUI

/// People → Audit log: what every person's agents did on this server, newest first. Admins see everyone (read with
/// sudo); others see their own.
struct AuditLogView: View {
    let server: Server
    private var connections: Connections { .shared }
    @State private var root = RootRunner()
    @State private var on: Bool?
    @State private var entries: [AgentAudit.Entry] = []
    @State private var foreign: [String] = []
    @State private var everyone = true
    @State private var person: String?
    @State private var task: DomainsView.Task?
    @State private var error: String?

    private var people: [String] { Array(Set(entries.map(\.user))).sorted() }
    private var shown: [AgentAudit.Entry] { person.map { p in entries.filter { $0.user == p } } ?? entries }

    var body: some View {
        List {
            if let error { ProblemView(message: error, compact: true) }
            if on == false && entries.isEmpty {
                Section {
                    Text("Keep a log of what each person's agents do on this server: every command, file change and tool, with the task, the engine and the device. Each person writes their own log; only admins read everyone's.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Button { turn(on: true) } label: { Label("Turn on the audit log", systemImage: "list.bullet.clipboard") }
                        .accessibilityIdentifier("audit.turnOn")
                }
            }
            if !foreign.isEmpty {
                Label("Files named after someone else but owned by another account: \(foreign.joined(separator: ", ")). They aren't counted.", systemImage: "exclamationmark.shield")
                    .font(.footnote).foregroundStyle(.orange)
            }
            if !entries.isEmpty {
                if !everyone {
                    Text("You see your own actions. Admins with sudo see everyone's.").font(.footnote).foregroundStyle(.secondary)
                }
                let days = Dictionary(grouping: shown) { Calendar.current.startOfDay(for: $0.date) }
                ForEach(days.keys.sorted(by: >), id: \.self) { day in
                    Section(day.formatted(date: .complete, time: .omitted)) {
                        ForEach(days[day] ?? []) { AuditRow(entry: $0) }
                    }
                }
            } else if on == true {
                Text("No actions yet. They appear here when an agent task on this server ends.").foregroundStyle(.secondary)
            } else if on == nil && error == nil {
                HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
            }
        }
        .navigationTitle("Audit log")
        .toolbar {
            if people.count > 1 {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Picker("Person", selection: $person) {
                            Text("Everyone").tag(String?.none)
                            ForEach(people, id: \.self) { Text($0).tag(Optional($0)) }
                        }
                    } label: { Label("Person", systemImage: "line.3.horizontal.decrease.circle") }
                        .accessibilityIdentifier("audit.person")
                }
            }
            if on == true {
                ToolbarItem(placement: .secondaryAction) {
                    Button("Turn off the audit log", role: .destructive) { turn(on: false) }
                }
            }
        }
        .task { await load() }
        .refreshable { await load() }
        .sudoPassword(root, server: server)
        .appSheet(item: $task) { t in
            RootTaskSheet(server: server, title: LocalizedStringKey(t.change.title), summary: LocalizedStringKey(t.summary),
                          files: t.change.files, script: t.change.script(id: t.id), steps: RootTaskSheet.changeSteps) { _ in
                Task { await load() }
            }
        }
    }

    private func turn(on: Bool) {
        let c = on ? AgentAudit.turnOnChange() : AgentAudit.turnOffChange()
        task = .init(id: ConfigChange.makeID(title: c.title), change: c,
                     summary: on ? String(localized: "Creates \(AgentAudit.store), where each account can add its own log but not read anyone else's.")
                                 : String(localized: "Stops new entries. The logs stay for review."))
    }

    private func load() async {
        #if DEBUG
        if let demo = AuditDemo.output { apply(AgentAudit.parse(demo)); everyone = true; return }
        #endif
        // Everyone's log needs root; without sudo, this account's own.
        if await root.run(AgentAudit.readCommand(), on: server) {
            apply(AgentAudit.parse(root.lines.joined(separator: "\n"))); everyone = true; error = nil
            return
        }
        do {
            let out = try await connections.connection(for: server).run(AgentAudit.readCommand(), timeout: .seconds(30)).stdout
            apply(AgentAudit.parse(out)); everyone = false; error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func apply(_ p: (on: Bool, entries: [AgentAudit.Entry], foreign: [String])) {
        on = p.on; entries = p.entries; foreign = p.foreign
    }
}

private struct AuditRow: View {
    let entry: AgentAudit.Entry
    var body: some View {
        let r = entry.record
        VStack(alignment: .leading, spacing: 4) {
            AdaptiveStack(spacing: 6) {
                HStack(spacing: 6) {
                    Text(entry.user).font(.subheadline.weight(.semibold))
                    Text("·").foregroundStyle(.secondary)
                    Text(r.engine).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text(entry.date.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(.secondary).fixedSize()
            }
            Label {
                Text(r.detail.isEmpty ? r.kind : r.detail).font(Theme.monoSmall).lineLimit(3)
            } icon: {
                Image(systemName: ActionLog.Kind(rawValue: r.kind)?.symbol ?? "puzzlepiece.extension")
                    .foregroundStyle(r.failed == true ? .red : .secondary)
            }
            Text([r.task, r.device].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .accessibilityIdentifier("audit.entry")
    }
}

#if DEBUG
/// DECKHAND_SEED_AUDIT=1: three people's actions over two days (no server).
enum AuditDemo {
    static var output: String? {
        guard ProcessInfo.processInfo.environment["DECKHAND_SEED_AUDIT"] == "1" else { return nil }
        let now = Int(Date().timeIntervalSince1970)
        func line(_ u: String, _ ago: Int, _ engine: String, _ kind: String, _ detail: String, _ task: String, _ device: String, failed: Bool = false) -> String {
            #"@@a \#(u) {"at":\#(now - ago),"detail":"\#(detail)","device":"\#(device)","engine":"\#(engine)","failed":\#(failed),"kind":"\#(kind)","server":"shop","task":"\#(task)"}"#
        }
        return [
            line("anna", 300, "Claude Code", "command", "systemctl reload nginx", "Raise the upload limit", "Pixel 9"),
            line("anna", 360, "Claude Code", "edit", "/etc/nginx/conf.d/shop.conf", "Raise the upload limit", "Pixel 9"),
            line("me", 1800, "Your key", "command", "docker compose -f /srv/shop/compose.yaml logs --tail 200 web", "Why is checkout slow?", "iPhone"),
            line("ben", 2400, "Codex", "command", "npm run migrate", "Add the coupons table", "MacBook Pro", failed: true),
            line("ben", 2460, "Codex", "write", "/srv/shop/migrations/0042_coupons.sql", "Add the coupons table", "MacBook Pro"),
            line("me", 90_000, "Your key", "read", "/var/log/nginx/error.log", "Morning check", "iPhone"),
        ].joined(separator: "\n")
    }
}
#endif
