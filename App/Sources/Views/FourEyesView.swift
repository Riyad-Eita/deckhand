import DeckhandCore
import LocalAuthentication
import SwiftData
import SwiftUI
import UserNotifications

/// Server → Four-eyes approvals: which steps need a second person, who can approve, requests waiting for this
/// account, and the log of both sides' approvals.
struct FourEyesView: View {
    let server: Server
    private var connections: Connections { .shared }
    @State private var root = RootRunner()
    @State private var setup: FourEyes.Setup?
    @State private var pending: [FourEyes.Request] = []
    @State private var log: [FourEyes.LogEntry] = []
    @State private var error: String?
    @State private var editing = false
    @State private var task: DomainsView.Task?
    @State private var busy: String?
    @State private var denying: FourEyes.Request?

    private var isApprover: Bool {
        guard let setup, let p = setup.policy else { return false }
        return setup.member && p.approvers.contains(setup.me)
    }

    var body: some View {
        List {
            if let error { ProblemView(message: error, compact: true) }
            if let setup {
                if let policy = setup.policy {
                    if isApprover { waitingSection }
                    rulesSection(policy, setup: setup)
                    logSection
                } else {
                    Section {
                        Text("Let risky steps wait for a second person. When the agent wants to run one and you allow it, someone else on the approver list must approve it on their own device before it runs.")
                            .font(.subheadline).foregroundStyle(.secondary)
                        Button { editing = true } label: { Label("Turn on four-eyes approvals", systemImage: "person.2.badge.key") }
                            .accessibilityIdentifier("fourEyes.turnOn")
                    } footer: {
                        Text("Approvers sign in with their own account on this server (People → Invite someone).")
                    }
                }
            } else if error == nil {
                HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
            }
        }
        .navigationTitle("Four-eyes approvals")
        .refreshable { await load() }
        .task {
            await load()
            while !Task.isCancelled && isApprover {
                try? await Task.sleep(for: .seconds(5))
                await loadPending()
            }
        }
        .sudoPassword(root, server: server)
        .appSheet(isPresented: $editing) {
            FourEyesEditor(server: server, policy: setup?.policy, me: setup?.me ?? server.username) { policy, members in
                editing = false
                guard let c = FourEyes.setupChange(policy, members: members) else { return }
                task = .init(id: ConfigChange.makeID(title: c.title), change: c,
                             summary: String(localized: "Creates the group \(FourEyes.group) with everyone who may ask or approve, a shared folder for requests, and the rules. People added to the group sign in again to use it."))
            }
        }
        .appSheet(item: $task) { t in
            RootTaskSheet(server: server, title: LocalizedStringKey(t.change.title), summary: LocalizedStringKey(t.summary),
                          files: t.change.files, script: t.change.script(id: t.id), steps: RootTaskSheet.changeSteps) { _ in
                Task { try? await Task.sleep(for: .seconds(1)); await load() }
            }
        }
        .confirmationDialog("Deny this step?", isPresented: .init(get: { denying != nil }, set: { if !$0 { denying = nil } }), titleVisibility: .visible) {
            Button("Deny", role: .destructive) { if let r = denying { Task { await decide(r, approve: false) } } }
        } message: { Text("\(denying?.user ?? "") is told you didn't approve it. The step doesn't run.") }
    }

    private var waitingSection: some View {
        Section {
            if pending.isEmpty {
                Text("Nothing is waiting for you.").foregroundStyle(.secondary)
            }
            ForEach(pending) { r in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label(r.user, systemImage: "person.crop.circle").font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(r.created.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(r.command).font(Theme.mono).textSelection(.enabled)
                    Text([r.reason, r.device, r.folder].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(Theme.warn)
                    HStack {
                        Button { Task { await decide(r, approve: true) } } label: {
                            HStack { if busy == r.id { ProgressView() }; Text("Approve") }.frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("fourEyes.approve")
                        Button("Deny", role: .destructive) { denying = r }
                            .buttonStyle(.bordered).tint(Theme.bad)
                            .accessibilityIdentifier("fourEyes.deny")
                    }
                    .disabled(busy != nil)
                }
                .padding(.vertical, 4)
            }
        } header: { Text("Waiting for your approval") }
    }

    private func rulesSection(_ p: FourEyes.Policy, setup: FourEyes.Setup) -> some View {
        Section {
            if p.dangerous { Label("Dangerous commands (deleting files, stopping the server, dropping data …)", systemImage: "exclamationmark.triangle") }
            ForEach(p.patterns.filter { !$0.isEmpty }, id: \.self) { Label($0, systemImage: "text.magnifyingglass").font(Theme.mono) }
            LabeledContent("Can approve", value: p.approvers.joined(separator: ", "))
            LabeledContent("Requests expire after", value: Duration.seconds(p.minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)))
            if !setup.member {
                Label("This account (\(setup.me)) isn't part of four-eyes yet, so its risky steps are refused. Change the rules to add it, then sign in again.", systemImage: "person.fill.questionmark")
                    .font(.footnote).foregroundStyle(Theme.warn)
            }
            Button("Change the rules") { editing = true }.accessibilityIdentifier("fourEyes.edit")
            Button("Turn off", role: .destructive) {
                let c = FourEyes.turnOffChange()
                task = .init(id: ConfigChange.makeID(title: c.title), change: c, summary: String(localized: "Steps no longer wait for a second person. The log stays on the server."))
            }
        } header: { Text("Needs two people") } footer: {
            Text("Applies to steps Deckhand asks you about: the agent with your own key and Claude Code's permission prompts. Someone with sudo on the server could get around it — it guards against single taps and mistakes.")
        }
    }

    private var logSection: some View {
        Section("Log") {
            if log.isEmpty { Text("No approvals yet.").foregroundStyle(.secondary) }
            ForEach(log.prefix(60)) { e in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: Self.symbol(e.event)).foregroundStyle(Self.color(e.event)).frame(width: 18)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Self.sentence(e)).font(.subheadline)
                        if !e.command.isEmpty { Text(e.command).font(Theme.monoSmall).foregroundStyle(.secondary).lineLimit(2) }
                        Text([e.at.formatted(date: .abbreviated, time: .shortened), e.device].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    static func symbol(_ event: String) -> String {
        switch event { case "requested": "hand.raised"; case "approved": "checkmark.seal"; case "denied": "xmark.seal"; case "ran": "play.circle"; default: "exclamationmark.circle" }
    }
    static func color(_ event: String) -> Color {
        switch event { case "approved", "ran": Theme.ok; case "denied", "failed": Theme.bad; default: .secondary }
    }
    static func sentence(_ e: FourEyes.LogEntry) -> String {
        switch e.event {
        case "requested": String(localized: "\(e.user) asked for a second approval")
        case "approved": String(localized: "\(e.user) approved")
        case "denied": String(localized: "\(e.user) denied")
        case "ran": String(localized: "\(e.user) ran the approved step")
        default: String(localized: "The approved step failed for \(e.user)")
        }
    }

    private func sh(_ cmd: String?) async throws -> String {
        guard let cmd else { return "" }
        #if DEBUG
        if FourEyesDemo.enabled { return FourEyesDemo.answer(cmd) }
        #endif
        return try await connections.connection(for: server).run(cmd, timeout: .seconds(20)).stdout
    }

    private func load() async {
        do {
            let s = FourEyes.parseSetup(try await sh(FourEyes.readCommand))
            setup = s
            error = nil
            FourEyesWatch.set(server, approver: isApprover)
            if s.policy != nil {
                log = FourEyes.parseLog(try await sh(FourEyes.logCommand()))
                await loadPending()
            }
        } catch { self.error = error.localizedDescription }
    }

    private func loadPending() async {
        guard let p = setup?.policy, isApprover, let out = try? await sh(FourEyes.pendingCommand()) else { return }
        pending = FourEyes.parsePending(out, policy: p)
    }

    private func decide(_ r: FourEyes.Request, approve: Bool) async {
        if approve {
            var skip = false
            #if DEBUG
            skip = ProcessInfo.processInfo.environment["DECKHAND_SEED_SKIPAUTH"] == "1"
            #endif
            if !skip {
                let ctx = LAContext()
                guard (try? await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: String(localized: "Approve a step on \(server.displayName)"))) == true else { return }
            }
        }
        busy = r.id
        defer { busy = nil }
        do {
            let minutes = setup?.policy?.minutes ?? FourEyes.Policy().minutes
            let out = try await sh(FourEyes.decideCommand(id: r.id, approve: approve, device: UIDevice.current.name, minutes: minutes))
            if out.contains("@@gone") { error = String(localized: "That request is gone.") }
            else if out.contains("@@expired") { error = String(localized: "That request has expired.") }
            else if out.contains("@@decided") { error = String(localized: "You already answered that request.") }
            #if DEBUG
            if FourEyesDemo.enabled { FourEyesDemo.decided(r.id, approve: approve) }
            #endif
            await load()
        } catch { self.error = error.localizedDescription }
    }
}

/// Turn on or change the rules: what needs two people, who approves, how long a request waits.
private struct FourEyesEditor: View {
    let server: Server
    let policy: FourEyes.Policy?
    let me: String
    let save: (FourEyes.Policy, [String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var dangerous = true
    @State private var patterns = ""
    @State private var approvers: Set<String> = []
    @State private var known: [String] = []
    @State private var newUser = ""
    @State private var minutes = 30
    @State private var error: String?

    private var built: FourEyes.Policy {
        FourEyes.Policy(dangerous: dangerous,
                        patterns: patterns.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty },
                        approvers: approvers.sorted(), minutes: minutes)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let error { ProblemView(message: error, compact: true) }
                Section {
                    Toggle("Dangerous commands", isOn: $dangerous)
                    TextField("Also commands containing… (one per line)", text: $patterns, axis: .vertical)
                        .font(Theme.mono).lineLimit(2...6).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("fourEyes.patterns")
                } header: { Text("Needs two people") } footer: {
                    Text("Dangerous means what Deckhand already warns about: deleting files, wiping disks, dropping databases, shutting down. Add your own, e.g. docker compose down or a deploy script.")
                }
                Section {
                    ForEach(known, id: \.self) { u in
                        Toggle(u == me ? String(localized: "\(u) (you)") : u, isOn: Binding(get: { approvers.contains(u) }, set: { if $0 { approvers.insert(u) } else { approvers.remove(u) } }))
                            .accessibilityIdentifier("fourEyes.approver.\(u)")
                    }
                    HStack {
                        TextField("Another user name", text: $newUser).textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button("Add") {
                            let u = newUser.trimmingCharacters(in: .whitespaces)
                            guard Team.isValidUser(u) else { error = String(localized: "“\(u)” isn't a valid user name."); return }
                            if !known.contains(u) { known.append(u) }
                            approvers.insert(u); newUser = ""
                        }
                        .disabled(newUser.isEmpty)
                    }
                } header: { Text("Who can approve") } footer: {
                    Text("Linux accounts on this server. A request is never approved by the person who made it.")
                }
                Section {
                    Stepper(value: $minutes, in: 5...1440, step: 5) {
                        LabeledContent("Requests expire after", value: Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)))
                    }
                }
            }
            .navigationTitle(policy == nil ? "Turn on four-eyes" : "Change the rules")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Continue") {
                        if let p = built.problem { error = p; return }
                        save(built, known + [me])
                    }
                    .accessibilityIdentifier("fourEyes.save")
                }
            }
            .task {
                if let policy {
                    dangerous = policy.dangerous; patterns = policy.patterns.joined(separator: "\n")
                    approvers = Set(policy.approvers); minutes = policy.minutes
                }
                known = Array(Set([me] + (policy?.approvers ?? []) + (await teamUsers()))).sorted()
            }
        }
    }

    /// People invited from this account (People), as suggestions.
    private func teamUsers() async -> [String] {
        #if DEBUG
        if FourEyesDemo.enabled { return ["anna", "ben"] }
        #endif
        guard let out = try? await Connections.shared.connection(for: server).run(Team.recordsCommand, timeout: .seconds(15)).stdout else { return [] }
        return Team.parseRecords(out).map(\.user)
    }
}

/// Background check: approvers hear about new requests on servers where they approve.
enum FourEyesWatch {
    private static let key = "fourEyes.approverServers"
    static var servers: Set<String> { Set(UserDefaults.standard.stringArray(forKey: key) ?? []) }
    static var any: Bool { !servers.isEmpty }

    static func set(_ server: Server, approver: Bool) {
        var s = servers
        if approver { s.insert(server.id.uuidString) } else { s.remove(server.id.uuidString) }
        UserDefaults.standard.set(Array(s), forKey: key)
    }

    /// Notifies once per new request.
    @MainActor static func checkAll() async {
        let ids = servers
        guard !ids.isEmpty else { return }
        let all = (try? DeckhandApp.container.mainContext.fetch(FetchDescriptor<Server>())) ?? []
        var notified = Set(UserDefaults.standard.stringArray(forKey: "fourEyes.notified") ?? [])
        for server in all where ids.contains(server.id.uuidString) {
            guard let conn = try? await Connections.shared.connection(for: server),
                  let setup = Optional(FourEyes.parseSetup((try? await conn.run(FourEyes.readCommand, timeout: .seconds(15)).stdout) ?? "")),
                  let policy = setup.policy,
                  let out = try? await conn.run(FourEyes.pendingCommand(), timeout: .seconds(15)).stdout else { continue }
            for r in FourEyes.parsePending(out, policy: policy) where !notified.contains(r.id) {
                notified.insert(r.id)
                let content = UNMutableNotificationContent()
                content.title = String(localized: "\(r.user) needs your approval on \(server.displayName)")
                content.body = r.command
                content.sound = Quiet.notificationSound
                content.threadIdentifier = "four-eyes"
                try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "four-eyes-\(r.id)", content: content, trigger: nil))
            }
        }
        UserDefaults.standard.set(Array(notified.suffix(200)), forKey: "fourEyes.notified")
    }
}

#if DEBUG
/// DECKHAND_SEED_FOUREYES=1: four-eyes on with one request from anna waiting for this account (no server).
enum FourEyesDemo {
    static var enabled: Bool { ProcessInfo.processInfo.environment["DECKHAND_SEED_FOUREYES"] == "1" }
    nonisolated(unsafe) private static var answered: (id: String, ok: Bool)?

    static func decided(_ id: String, approve: Bool) { answered = (id, approve) }

    static func answer(_ cmd: String) -> String {
        let now = Int(Date().timeIntervalSince1970)
        if cmd.contains("@@policy") {
            return """
            @@policy {"approvers":["anna","me"],"dangerous":true,"minutes":30,"patterns":["docker compose down"]}
            @@member
            @@me me
            """
        }
        if cmd.contains("@@req ") {
            if answered != nil { return "@@now \(now)\n@@me me" }
            return #"@@req 0a1b2c3d4e5f anna \#(now - 70) {"command":"docker compose -f /srv/shop/compose.yaml down","device":"Pixel 9","folder":"/srv/shop","reason":"Matches “docker compose down”"}"# + "\n@@now \(now)\n@@me me"
        }
        if cmd.contains("@@log ") {
            var lines = [
                #"@@log me {"at":\#(now - 86_400),"command":"rm -rf /var/www/old-site","device":"iPhone","event":"requested","id":"99aa88bb77cc"}"#,
                #"@@log anna {"at":\#(now - 86_300),"device":"Pixel 9","event":"approved","id":"99aa88bb77cc"}"#,
                #"@@log me {"at":\#(now - 86_290),"event":"ran","id":"99aa88bb77cc"}"#,
                #"@@log anna {"at":\#(now - 70),"command":"docker compose -f /srv/shop/compose.yaml down","device":"Pixel 9","event":"requested","id":"0a1b2c3d4e5f"}"#,
            ]
            if let a = answered { lines.append(#"@@log me {"at":\#(now),"device":"iPhone","event":"\#(a.ok ? "approved" : "denied")","id":"\#(a.id)"}"#) }
            return lines.joined(separator: "\n")
        }
        return "@@ok"
    }
}
#endif
