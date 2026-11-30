import DeckhandCore
import SwiftUI

/// Uptime → Status page: a public page for the people who use your services, built and hosted by the server from
/// the uptime checks, with updates you post here.
struct StatusPageView: View {
    let server: Server
    let checks: [Uptime.Check]
    private var connections: Connections { .shared }

    @State private var status: StatusPage.Status?
    @State private var error: String?
    @State private var busy = false
    @State private var title = ""
    @State private var chosen: [String] = []
    @State private var servePort = true
    @State private var port = "8090"
    @State private var folder = ""
    @State private var editingNote: StatusPage.Note?
    @State private var preview = false
    @State private var confirmRemove = false

    var body: some View {
        List {
            if let error { ProblemView(message: error, compact: true) }
            if let status {
                if status.config == nil {
                    Section {
                        Text("A simple page that shows whether your services work — for the people who use them, without another subscription. Your server builds it every minute from the checks below and hosts it itself.")
                            .font(.subheadline)
                    }
                }
                settings(status)
                if let config = status.config { live(config, status: status); notes(status) }
            } else if error == nil {
                HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
            }
        }
        .navigationTitle("Status page")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .appSheet(item: $editingNote) { note in
            NoteEditor(note: note) { saved in Task { await saveNote(saved) } }
        }
        .appSheet(isPresented: $preview) {
            if let p = status?.config?.port { BrowserSheet(server: server, port: p) }
        }
        .confirmationDialog("Take the status page down?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Take Down", role: .destructive) { Task { await run(StatusPage.removeCommand) } }
        }
    }

    @ViewBuilder private func settings(_ status: StatusPage.Status) -> some View {
        Section {
            TextField("Title, e.g. Acme status", text: $title).accessibilityIdentifier("status.title")
        } header: { Text("Page") }
        Section {
            if checks.isEmpty { Text("Add uptime checks first.").foregroundStyle(.secondary) }
            ForEach(checks) { c in
                Toggle(isOn: Binding(get: { chosen.contains(c.id) }, set: { on in
                    if on { chosen.append(c.id) } else { chosen.removeAll { $0 == c.id } }
                })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c.name)
                        Text(c.target).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .accessibilityIdentifier("status.check.\(c.name)")
            }
        } header: { Text("Shown on the page") } footer: {
            Text("Only the names and whether they work are public — never the addresses, services or ports behind them.")
        }
        Section {
            Picker("Hosting", selection: $servePort) {
                Text("On a port").tag(true)
                Text("My web server").tag(false)
            }
            .pickerStyle(.segmented)
            if servePort {
                LabeledContent("Port") {
                    TextField("8090", text: $port).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                        .accessibilityIdentifier("status.port")
                }
            } else {
                TextField("Folder, e.g. /var/www/status", text: $folder)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("status.folder")
            }
            Button {
                Task { await save() }
            } label: {
                HStack {
                    Text(status.config == nil ? "Publish the page" : "Save")
                    Spacer()
                    if busy { ProgressView() }
                }
            }
            .disabled(busy || !StatusPage.isValid(config))
            .accessibilityIdentifier("status.save")
        } header: { Text("Hosting") } footer: {
            Text(servePort
                 ? "The server serves the page on this port (Python's web server, started again by the uptime runner when needed). Open the port in the firewall, or put your web server or a tunnel in front of it."
                 : "The page is written to this folder as index.html; point your web server (nginx, Caddy, Apache) at it. The login user needs write access.")
        }
    }

    @ViewBuilder private func live(_ config: StatusPage.Config, status: StatusPage.Status) -> some View {
        Section {
            if let p = config.port {
                LabeledContent("Address", value: "http://\(server.host):\(p)/")
                    .textSelection(.enabled)
                Button { preview = true } label: { Label("Open the page", systemImage: "safari") }
                    .accessibilityIdentifier("status.open")
                Label(status.serving ? "Being served" : "Not served right now — starts with the next uptime run",
                      systemImage: status.serving ? "checkmark.circle.fill" : "clock")
                    .font(.footnote).foregroundStyle(status.serving ? .green : .secondary)
            } else {
                LabeledContent("Folder", value: config.folder)
            }
            if let built = status.builtAt {
                LabeledContent("Updated", value: built.formatted(.relative(presentation: .named)))
            }
            Button("Take the page down", role: .destructive) { confirmRemove = true }
        } header: { Text("Live") }
    }

    @ViewBuilder private func notes(_ status: StatusPage.Status) -> some View {
        Section {
            if status.notes.isEmpty { Text("No updates yet.").foregroundStyle(.secondary) }
            ForEach(status.notes) { n in
                Button { editingNote = n } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(n.title).foregroundStyle(.primary)
                            Spacer()
                            Text(n.state.title).font(.caption.weight(.semibold)).foregroundStyle(n.state == .resolved ? .green : .orange)
                        }
                        Text(n.date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .swipeActions {
                    Button("Delete", role: .destructive) {
                        Task { await saveNotes(status.notes.filter { $0.id != n.id }) }
                    }
                }
            }
            Button { editingNote = StatusPage.Note(title: "") } label: { Label("Post an update", systemImage: "plus.bubble") }
                .accessibilityIdentifier("status.addNote")
        } header: { Text("Updates") } footer: {
            Text("Updates show on the page while they're open and for two weeks after they're resolved.")
        }
    }

    private var config: StatusPage.Config {
        StatusPage.Config(title: title.trimmingCharacters(in: .whitespaces), checks: chosen,
                          folder: servePort ? "" : folder.trimmingCharacters(in: .whitespaces),
                          port: servePort ? Int(port) : nil)
    }

    private func load() async {
        #if DEBUG
        if UptimeDemo.enabled {
            if status == nil { status = StatusPageDemo.status(checks: checks) }
            fill()
            return
        }
        #endif
        do {
            let conn = try await connections.connection(for: server)
            status = StatusPage.parse(try await conn.run(StatusPage.statusCommand, timeout: .seconds(30)).stdout)
            error = nil
            fill()
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// The form starts from what the server has (or sensible defaults).
    private func fill() {
        guard title.isEmpty else { return }
        if let c = status?.config {
            title = c.title; chosen = c.checks; servePort = c.port != nil
            port = c.port.map(String.init) ?? "8090"; folder = c.folder
        } else {
            title = String(localized: "\(server.displayName) status")
            chosen = checks.map(\.id)
        }
    }

    private func save() async {
        #if DEBUG
        if UptimeDemo.enabled { status?.config = config; status?.serving = config.port != nil; status?.builtAt = Date(); return }
        #endif
        await run(StatusPage.saveCommand(config))
    }

    private func saveNote(_ note: StatusPage.Note) async {
        var list = status?.notes ?? []
        if let i = list.firstIndex(where: { $0.id == note.id }) { list[i] = note } else { list.insert(note, at: 0) }
        await saveNotes(list)
    }

    private func saveNotes(_ notes: [StatusPage.Note]) async {
        #if DEBUG
        if UptimeDemo.enabled { status?.notes = notes.sorted { $0.date > $1.date }; return }
        #endif
        await run(StatusPage.saveNotesCommand(notes))
    }

    private func run(_ command: String) async {
        busy = true
        defer { busy = false }
        do {
            let conn = try await connections.connection(for: server)
            let out = try await conn.run(command, timeout: .seconds(60)).stdout
            if out.contains("@@nopython") { error = String(localized: "The status page needs python3 on the server.") }
        } catch {
            self.error = error.localizedDescription
        }
        title = ""
        await load()
    }
}

/// Write or update one note; changing its state is how an incident moves along.
private struct NoteEditor: View {
    @State var note: StatusPage.Note
    let save: (StatusPage.Note) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What's happening, e.g. Slow checkout", text: $note.title).accessibilityIdentifier("note.title")
                    TextField("Details for your users (optional)", text: $note.body, axis: .vertical).lineLimit(3...8)
                }
                Section {
                    Picker("State", selection: $note.state) {
                        ForEach(StatusPage.Note.State.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("note.state")
                }
            }
            .navigationTitle("Update")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Post") {
                        var n = note
                        n.title = n.title.trimmingCharacters(in: .whitespaces)
                        save(n); dismiss()
                    }
                    .disabled(note.title.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("note.post")
                }
            }
        }
    }
}

extension StatusPage.Note.State {
    var title: String {
        switch self {
        case .investigating: String(localized: "Investigating")
        case .identified: String(localized: "Identified")
        case .monitoring: String(localized: "Monitoring")
        case .resolved: String(localized: "Resolved")
        }
    }
}

#if DEBUG
enum StatusPageDemo {
    static func status(checks: [Uptime.Check]) -> StatusPage.Status {
        StatusPage.Status(config: nil, notes: [], serving: false, builtAt: nil)
    }
}
#endif
