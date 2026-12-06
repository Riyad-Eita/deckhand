import DeckhandCore
import Foundation
import Observation
import SwiftData
import SwiftUI

/// Saved runbooks in a JSON file in Application Support (this device only, encrypted while locked).
@MainActor
@Observable
final class RunbookStore {
    static let shared = RunbookStore()

    var runbooks: [Runbook] = [] { didSet { save() } }
    private var loading = false

    private static var file: URL {
        let dir = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "runbooks.json")
    }

    init() {
        loading = true
        #if DEBUG
        // UI tests start empty: an earlier test's entries made rows ambiguous.
        if ProcessInfo.processInfo.environment["DECKHAND_RESET"] == "1" { try? FileManager.default.removeItem(at: Self.file) }
        #endif
        if let data = try? Data(contentsOf: Self.file), let list = try? JSONDecoder().decode([Runbook].self, from: data) { runbooks = list }
        #if DEBUG
        if ProcessInfo.processInfo.environment["DECKHAND_SEED_RUNBOOKS"] == "1" { runbooks = RunbookDemo.books }
        #endif
        loading = false
    }

    private func save() {
        guard !loading, let data = try? JSONEncoder().encode(runbooks) else { return }
        try? data.write(to: Self.file, options: [.atomic, .completeFileProtection])
    }

    func upsert(_ r: Runbook) {
        if let i = runbooks.firstIndex(where: { $0.id == r.id }) { runbooks[i] = r } else { runbooks.append(r) }
    }

    func markRun(_ id: UUID) {
        guard let i = runbooks.firstIndex(where: { $0.id == id }) else { return }
        runbooks[i].lastRun = Date()
    }
}

/// Home → Runbooks: saved procedures, newest run first.
struct RunbooksView: View {
    @State private var store = RunbookStore.shared
    @State private var editing: Runbook?

    var body: some View {
        List {
            if store.runbooks.isEmpty {
                ContentUnavailableView {
                    Label("No runbooks yet", systemImage: "list.number")
                } description: {
                    Text("Save a procedure you repeat — a deploy, a restore, rotating keys — as steps with commands and checks. Or open a task's action log and save what the agent ran.")
                }
                .listRowBackground(Color.clear)
            }
            ForEach(sorted) { book in
                NavigationLink { RunbookDetailView(id: book.id) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(book.title).foregroundStyle(.primary)
                        Text(subtitle(book)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("runbook.\(book.title)")
            }
            .onDelete { offsets in
                let ids = offsets.map { sorted[$0].id }
                store.runbooks.removeAll { ids.contains($0.id) }
            }
        }
        .navigationTitle("Runbooks")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { editing = Runbook(title: "", steps: [.init(command: "")]) } label: { Image(systemName: "plus") }
                    .accessibilityLabel("New runbook")
                    .accessibilityIdentifier("runbook.new")
            }
        }
        .appSheet(item: $editing) { RunbookEditorView(runbook: $0) }
    }

    private var sorted: [Runbook] {
        store.runbooks.sorted { ($0.lastRun ?? $0.created) > ($1.lastRun ?? $1.created) }
    }

    private func subtitle(_ b: Runbook) -> String {
        let steps = String(localized: "\(b.steps.count) steps")
        guard let last = b.lastRun else { return steps }
        return steps + " · " + String(localized: "ran \(last.formatted(.relative(presentation: .named)))")
    }
}

/// One runbook: its steps, then Run.
struct RunbookDetailView: View {
    let id: UUID
    @State private var store = RunbookStore.shared
    @State private var editing: Runbook?

    var body: some View {
        if let book = store.runbooks.first(where: { $0.id == id }) {
            List {
                if !book.notes.isEmpty { Section { Text(book.notes).foregroundStyle(.secondary) } }
                Section {
                    ForEach(Array(book.steps.enumerated()), id: \.element.id) { i, step in
                        StepSummary(number: i + 1, step: step)
                    }
                } header: { Text("Steps") }
                Section {
                    NavigationLink { RunbookRunView(runbook: book) } label: {
                        Label("Run…", systemImage: "play.fill").font(.body.weight(.semibold))
                    }
                    .disabled(book.steps.isEmpty)
                    .accessibilityIdentifier("runbook.run")
                } footer: {
                    Text("Pick one or more servers. Each server runs the steps in order and stops at its first failed step or check.")
                }
            }
            .navigationTitle(book.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Edit") { editing = book }.accessibilityIdentifier("runbook.edit")
                }
            }
            .appSheet(item: $editing) { RunbookEditorView(runbook: $0) }
        } else {
            ContentUnavailableView("Runbook deleted", systemImage: "list.number")
        }
    }
}

private struct StepSummary: View {
    let number: Int
    let step: Runbook.Step

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)").font(.subheadline.monospacedDigit().weight(.semibold)).foregroundStyle(.secondary).frame(width: 22)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(step.displayTitle).font(.subheadline.weight(.semibold))
                    if step.pause { Image(systemName: "hand.raised").font(.caption).foregroundStyle(.orange).accessibilityLabel("Asks first") }
                }
                Text(step.command).font(Theme.monoSmall).foregroundStyle(.secondary).lineLimit(4)
                if !step.check.isEmpty {
                    Label { Text(step.check).font(Theme.monoSmall).lineLimit(2) } icon: { Image(systemName: "checkmark.seal") }
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let danger = step.danger {
                    Label(danger, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// Create or change a runbook.
struct RunbookEditorView: View {
    @State var runbook: Runbook
    @Environment(\.dismiss) private var dismiss
    @State private var store = RunbookStore.shared

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title, e.g. Deploy the shop", text: $runbook.title).accessibilityIdentifier("runbook.title")
                    TextField("Notes (optional)", text: $runbook.notes, axis: .vertical).lineLimit(1...4)
                }
                ForEach($runbook.steps) { $step in
                    Section {
                        TextField("Step title (optional)", text: $step.title)
                        TextField("Command", text: $step.command, axis: .vertical)
                            .font(Theme.mono).lineLimit(1...8)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .accessibilityIdentifier("runbook.step.command")
                        TextField("Check (optional), e.g. curl -fsS localhost", text: $step.check, axis: .vertical)
                            .font(Theme.mono).lineLimit(1...4)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        Toggle("Ask before this step", isOn: $step.pause)
                        if let danger = step.danger {
                            Label(danger, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red)
                        }
                    } header: {
                        HStack {
                            Text("Step \(index(of: step) + 1)")
                            Spacer()
                            if index(of: step) > 0 {
                                Button { move(step, by: -1) } label: { Image(systemName: "arrow.up") }.accessibilityLabel("Move up")
                            }
                            if index(of: step) < runbook.steps.count - 1 {
                                Button { move(step, by: 1) } label: { Image(systemName: "arrow.down") }.accessibilityLabel("Move down")
                            }
                            if runbook.steps.count > 1 {
                                Button(role: .destructive) { runbook.steps.removeAll { $0.id == step.id } } label: { Image(systemName: "trash") }
                                    .accessibilityLabel("Delete step")
                            }
                        }
                        .buttonStyle(.borderless)
                    }
                }
                Section {
                    Button { runbook.steps.append(.init(command: "")) } label: { Label("Add a step", systemImage: "plus") }
                        .accessibilityIdentifier("runbook.addStep")
                } footer: {
                    Text("A check runs after its command; exit code 0 means the step worked. {{name}} or {{name:default}} in a command is asked for before each run.")
                }
            }
            .navigationTitle(store.runbooks.contains { $0.id == runbook.id } ? "Edit Runbook" : "New Runbook")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(!canSave).accessibilityIdentifier("runbook.save")
                }
            }
        }
    }

    private var cleaned: Runbook {
        var r = runbook
        r.title = r.title.trimmingCharacters(in: .whitespaces)
        r.steps = r.steps.filter { !$0.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return r
    }

    private var canSave: Bool { !cleaned.title.isEmpty && !cleaned.steps.isEmpty }

    private func index(of step: Runbook.Step) -> Int { runbook.steps.firstIndex { $0.id == step.id } ?? 0 }

    private func move(_ step: Runbook.Step, by offset: Int) {
        let i = index(of: step), j = i + offset
        guard runbook.steps.indices.contains(j) else { return }
        runbook.steps.swapAt(i, j)
    }

    private func save() {
        store.upsert(cleaned)
        dismiss()
    }
}

/// Run a runbook: servers, placeholders, one after another or all at once; then each server's steps as they go.
struct RunbookRunView: View {
    let runbook: Runbook
    private var connections: Connections { .shared }
    @Query(sort: \Server.createdAt) private var servers: [Server]
    @State private var selected: Set<UUID> = []
    @State private var values: [String: String] = [:]
    @State private var parallel = false
    @State private var states: [UUID: [Int: RunbookRun.StepState]] = [:]
    @State private var running = false
    @State private var confirmDanger = false
    @State private var gates = RunbookGates()
    @State private var open: Set<String> = []

    private var chosen: [Server] { servers.filter { selected.contains($0.id) } }
    private var dangers: [String] { runbook.filled(values).steps.compactMap(\.danger) }

    var body: some View {
        List {
            if states.isEmpty { setup }
            if !states.isEmpty {
                ForEach(chosen) { s in
                    Section {
                        ForEach(Array(runbook.steps.enumerated()), id: \.element.id) { i, step in
                            stepRow(server: s, index: i, step: step)
                        }
                    } header: {
                        HStack {
                            Text(s.displayName)
                            Spacer()
                            Text(summary(for: s.id)).foregroundStyle(.secondary)
                        }
                    }
                }
                if !running {
                    Section {
                        Button("Run again") { states = [:] }.accessibilityIdentifier("runbook.again")
                    }
                }
            }
        }
        .navigationTitle(runbook.title)
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Steps that can do damage", isPresented: $confirmDanger, titleVisibility: .visible) {
            Button(String(localized: "Run on \(chosen.count) servers"), role: .destructive) { Task { await run() } }
        } message: { Text(dangers.joined(separator: "\n")) }
        .onDisappear { gates.stopAll() }
        .onAppear {
            if selected.isEmpty, servers.count == 1 { selected = [servers[0].id] }
            for p in runbook.placeholders where values[p.name] == nil { values[p.name] = p.defaultValue }
        }
    }

    @ViewBuilder private var setup: some View {
        Section {
            ForEach(servers) { s in
                Button {
                    if selected.contains(s.id) { selected.remove(s.id) } else { selected.insert(s.id) }
                } label: {
                    HStack {
                        Image(systemName: selected.contains(s.id) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected.contains(s.id) ? Theme.accent : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.displayName).foregroundStyle(.primary)
                            Text(s.address).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("runbook.server.\(s.displayName)")
            }
        } header: { Text("Servers") }
        if !runbook.placeholders.isEmpty {
            Section("Values") {
                ForEach(runbook.placeholders) { p in
                    LabeledContent(p.name) {
                        TextField(p.defaultValue.isEmpty ? String(localized: "Value") : p.defaultValue,
                                  text: Binding(get: { values[p.name] ?? "" }, set: { values[p.name] = $0 }))
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .accessibilityIdentifier("runbook.value.\(p.name)")
                    }
                }
            }
        }
        Section {
            if chosen.count > 1 {
                Toggle("All servers at once", isOn: $parallel)
            }
            Button {
                if dangers.isEmpty { Task { await run() } } else { confirmDanger = true }
            } label: {
                Label(chosen.count > 1 ? String(localized: "Run on \(chosen.count) servers") : String(localized: "Run"), systemImage: "play.fill")
            }
            .disabled(running || chosen.isEmpty || !missing.isEmpty)
            .accessibilityIdentifier("runbook.start")
        } footer: {
            if !missing.isEmpty {
                Text("Fill in \(missing.joined(separator: ", ")).")
            } else if chosen.count > 1 {
                Text(parallel ? "Every server runs the steps at the same time; a failure stops only that server."
                     : "One server after another; the rest are skipped after a server fails.")
            } else {
                Text("Runs as the server's login user. Steps that ask first wait for your tap.")
            }
        }
    }

    private var missing: [String] {
        runbook.placeholders.filter { (values[$0.name] ?? "").trimmingCharacters(in: .whitespaces).isEmpty }.map(\.name)
    }

    @ViewBuilder private func stepRow(server: Server, index i: Int, step: Runbook.Step) -> some View {
        let state = states[server.id]?[i] ?? .waiting
        let key = "\(server.id)-\(i)"
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                icon(state).frame(width: 20)
                Text(step.displayTitle).font(.subheadline.weight(.semibold))
                Spacer()
                if case .done(_, let secs) = state {
                    Text(String(format: "%.1f s", secs)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            if state == .paused {
                HStack {
                    Button("Run this step") { gates.open(server.id, i, .run) }.buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("runbook.gate.run")
                    Button("Skip") { gates.open(server.id, i, .skip) }.buttonStyle(.bordered)
                    Button("Stop", role: .destructive) { gates.open(server.id, i, .stop) }.buttonStyle(.bordered)
                }
                .controlSize(.small)
            }
            switch state {
            case .done(let out, _), .failed(let out):
                if !out.isEmpty {
                    Text(out).font(Theme.monoSmall).foregroundStyle(state.isFailure ? Color.red : Color.secondary)
                        .lineLimit(open.contains(key) ? nil : 6)
                        .textSelection(.enabled)
                        .onTapGesture { if open.contains(key) { open.remove(key) } else { open.insert(key) } }
                }
            default: EmptyView()
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private func icon(_ state: RunbookRun.StepState) -> some View {
        switch state {
        case .waiting: Image(systemName: "circle").foregroundStyle(.tertiary)
        case .paused: Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
        case .running: ProgressView().controlSize(.small)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        case .skipped: Image(systemName: "minus.circle").foregroundStyle(.secondary)
        }
    }

    private func summary(for id: UUID) -> String {
        let s = states[id] ?? [:]
        if s.values.contains(where: \.isFailure) { return String(localized: "Failed") }
        if s.count == runbook.steps.count, s.values.allSatisfy(\.finished) { return String(localized: "Done") }
        return ""
    }

    private func run() async {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        running = true
        defer { running = false }
        let book = runbook.filled(values)
        let targets = chosen
        states = Dictionary(uniqueKeysWithValues: targets.map { ($0.id, [:]) })
        RunbookStore.shared.markRun(runbook.id)
        let connections = self.connections
        let gates = self.gates
        let fleet = targets.map { s in
            FleetRun.Target(id: s.id) { @MainActor in try await connections.connection(for: s) as any RemoteShell }
        }
        await RunbookRun.run(book, on: fleet, parallel: parallel && targets.count > 1,
                             gate: { id, i in await gates.wait(id, i) },
                             update: { id, i, state in await MainActor.run { states[id, default: [:]][i] = state } })
    }
}

/// Paused steps wait here until the user taps Run, Skip or Stop.
@MainActor
final class RunbookGates {
    private var waiting: [String: CheckedContinuation<RunbookRun.Decision, Never>] = [:]

    func wait(_ server: UUID, _ step: Int) async -> RunbookRun.Decision {
        await withCheckedContinuation { waiting["\(server)-\(step)"] = $0 }
    }

    func open(_ server: UUID, _ step: Int, _ decision: RunbookRun.Decision) {
        waiting.removeValue(forKey: "\(server)-\(step)")?.resume(returning: decision)
    }

    /// Leaving the screen stops paused runs instead of leaving them hanging.
    func stopAll() {
        let all = waiting.values
        waiting = [:]
        for c in all { c.resume(returning: .stop) }
    }
}

extension RunbookRun.StepState {
    var isFailure: Bool { if case .failed = self { true } else { false } }
}

#if DEBUG
/// DECKHAND_SEED_RUNBOOKS=1: two runbooks for UI tests and screenshots.
enum RunbookDemo {
    static let books: [Runbook] = [
        Runbook(title: "Deploy the shop", notes: "Pull, build, restart, check the site.", steps: [
            .init(title: "Pull", command: "cd ~/shop && git pull --ff-only"),
            .init(title: "Build", command: "cd ~/shop && npm ci && npm run build"),
            .init(title: "Restart", command: "sudo systemctl restart shop", check: "systemctl is-active shop", pause: true),
            .init(title: "Site answers", command: "curl -fsS -o /dev/null -w '%{http_code}\\n' localhost:8080"),
        ]),
        Runbook(title: "Check a release", steps: [
            .init(title: "Hello", command: "echo released {{version:1.0}}"),
            .init(title: "Ask first", command: "echo second step", pause: true),
            .init(title: "Check", command: "echo third", check: "test 1 -eq 2"),
            .init(title: "Never", command: "echo never"),
        ]),
    ]
}
#endif
