import DeckhandCore
import SwiftUI

/// DNS at Cloudflare: zones and records, add / edit / delete with checks, and the step to serving a name with HTTPS
/// on this server (the domain wizard).
struct DNSView: View {
    let server: Server
    static let tokenAccount = "cloudflare.token"
    @State private var token = Keychain.get(DNSView.tokenAccount) ?? ""
    @State private var draftToken = ""
    @State private var zones: [CloudflareDNS.Zone]?
    @State private var error: String?

    var body: some View {
        List {
            if let error { ProblemView(message: error, compact: true) }
            if token.isEmpty {
                Section {
                    SecureField("Cloudflare API token", text: $draftToken).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("dns.token")
                    Button("Connect") { Keychain.set(draftToken, for: Self.tokenAccount); token = draftToken; draftToken = ""; Task { await load() } }
                        .disabled(draftToken.count < 20)
                    Link("Create a token at Cloudflare", destination: CloudflareDNS.tokenPage)
                } header: { Text("Cloudflare") } footer: {
                    Text("Use the template “Edit zone DNS”. The token stays in this device's Keychain and only goes to Cloudflare.")
                }
            } else if let zones {
                Section("Zones") {
                    if zones.isEmpty { Text("This token can't see any zone.").foregroundStyle(.secondary) }
                    ForEach(zones) { z in
                        NavigationLink { ZoneView(server: server, zone: z, token: token) } label: {
                            HStack { Text(z.name).font(.body.weight(.medium)); Spacer(); Text(z.status).font(.caption).foregroundStyle(.secondary) }
                        }
                        .accessibilityIdentifier("dns.zone.\(z.name)")
                    }
                }
                Section { Button("Disconnect Cloudflare", role: .destructive) { Keychain.set(nil, for: Self.tokenAccount); token = ""; self.zones = nil } }
            } else if error == nil {
                HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
            }
        }
        .navigationTitle("DNS")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        #if DEBUG
        if let seed = ProcessInfo.processInfo.environment["DECKHAND_SEED_DNS_ZONES"] { token = "seed"; zones = try? CloudflareDNS.parseZones(Data(seed.utf8)); return }
        #endif
        guard !token.isEmpty else { return }
        do {
            let (data, _) = try await URLSession.shared.data(for: CloudflareDNS.zonesRequest(token: token))
            zones = try CloudflareDNS.parseZones(data); error = nil
        } catch { self.error = error.localizedDescription }
    }
}

private struct ZoneView: View {
    let server: Server
    let zone: CloudflareDNS.Zone
    let token: String
    @State private var records: [CloudflareDNS.Record]?
    @State private var editing: EditTarget?
    @State private var deleting: CloudflareDNS.Record?
    @State private var error: String?

    struct EditTarget: Identifiable { let id = UUID(); var record: CloudflareDNS.Record; var isNew: Bool }

    var body: some View {
        List {
            if let error { ProblemView(message: error, compact: true) }
            if let records {
                ForEach(CloudflareDNS.types.filter { t in records.contains { $0.type == t } } + Array(Set(records.map(\.type)).subtracting(CloudflareDNS.types)).sorted(), id: \.self) { type in
                    Section(type) {
                        ForEach(records.filter { $0.type == type }) { r in
                            Button { editing = EditTarget(record: r, isNew: false) } label: { RecordRow(record: r, zone: zone.name) }
                                .buttonStyle(.plain)
                                .swipeActions { Button("Delete", role: .destructive) { deleting = r } }
                                .contextMenu {
                                    if ["A", "AAAA", "CNAME"].contains(r.type) {
                                        NavigationLink { DomainsView(server: server, suggestedName: r.name) } label: {
                                            Label("Serve with HTTPS on \(server.displayName)", systemImage: "lock")
                                        }
                                    }
                                }
                                .accessibilityIdentifier("dns.record.\(r.type).\(r.name)")
                        }
                    }
                }
            } else if error == nil {
                HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
            }
        }
        .navigationTitle(zone.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { editing = EditTarget(record: .init(type: "A", name: "", content: ""), isNew: true) } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Add a record").accessibilityIdentifier("dns.add")
            }
        }
        .refreshable { await load() }
        .task { await load() }
        .appSheet(item: $editing) { t in
            RecordEditor(server: server, zone: zone, record: t.record, isNew: t.isNew) { r in try await save(r, isNew: t.isNew) }
        }
        .confirmationDialog(deleting.map { "Delete \($0.type) \($0.name)?" } ?? "", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) { if let r = deleting { Task { await delete(r) } } }
        } message: { Text("Names that use it stop resolving within minutes.") }
    }

    private func load() async {
        #if DEBUG
        if let seed = ProcessInfo.processInfo.environment["DECKHAND_SEED_DNS_RECORDS"] { records = try? CloudflareDNS.parseRecords(Data(seed.utf8)); return }
        #endif
        do {
            let (data, _) = try await URLSession.shared.data(for: CloudflareDNS.recordsRequest(zone: zone.id, token: token))
            records = try CloudflareDNS.parseRecords(data); error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func save(_ r: CloudflareDNS.Record, isNew: Bool) async throws {
        let req = isNew ? CloudflareDNS.createRequest(zone: zone.id, record: r, token: token) : CloudflareDNS.updateRequest(zone: zone.id, record: r, token: token)
        let (data, _) = try await URLSession.shared.data(for: req)
        _ = try CloudflareDNS.result(data)
        await load()
    }

    private func delete(_ r: CloudflareDNS.Record) async {
        do {
            let (data, _) = try await URLSession.shared.data(for: CloudflareDNS.deleteRequest(zone: zone.id, record: r.id, token: token))
            _ = try CloudflareDNS.result(data); await load()
        } catch { self.error = error.localizedDescription }
    }
}

private struct RecordRow: View {
    let record: CloudflareDNS.Record
    let zone: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(record.name == zone ? "@" : String(record.name.dropLast(zone.count + 1))).font(.body.weight(.medium)).lineLimit(1)
                if record.proxied { Image(systemName: "cloud.fill").font(.caption).foregroundStyle(.orange).accessibilityLabel("Proxied") }
            }
            Text((record.priority.map { "\($0) " } ?? "") + record.content).font(Theme.monoSmall).foregroundStyle(.secondary).lineLimit(2)
        }
    }
}

private struct RecordEditor: View {
    let server: Server
    let zone: CloudflareDNS.Zone
    @State var record: CloudflareDNS.Record
    let isNew: Bool
    let save: (CloudflareDNS.Record) async throws -> Void
    @State private var error: String?
    @State private var busy = false
    @Environment(\.dismiss) private var dismiss

    private var prepared: CloudflareDNS.Record {
        var r = record
        r.name = CloudflareDNS.fullName(record.name, zone: zone.name)
        r.content = record.content.trimmingCharacters(in: .whitespaces)
        return r
    }
    private var problem: String? { CloudflareDNS.validate(record, zone: zone.name) }

    var body: some View {
        NavigationStack {
            Form {
                if let error { ProblemView(message: error, compact: true) }
                Section {
                    Picker("Type", selection: $record.type) { ForEach(CloudflareDNS.types, id: \.self) { Text($0).tag($0) } }
                        .disabled(!isNew)
                    LabeledContent("Name") {
                        HStack(spacing: 2) {
                            TextField("www or @", text: $record.name).multilineTextAlignment(.trailing).textInputAutocapitalization(.never).autocorrectionDisabled()
                                .accessibilityIdentifier("dns.name")
                            if !record.name.hasSuffix(zone.name) { Text(".\(zone.name)").foregroundStyle(.secondary).lineLimit(1) }
                        }
                    }
                    TextField(placeholder, text: $record.content, axis: .vertical).font(Theme.mono).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("dns.content")
                    if record.type == "MX" {
                        Stepper("Priority \(record.priority ?? 10)", value: Binding(get: { record.priority ?? 10 }, set: { record.priority = $0 }), in: 0...100)
                    }
                    if ["A", "AAAA", "CNAME"].contains(record.type) {
                        Toggle("Through Cloudflare's proxy", isOn: $record.proxied)
                    }
                    Picker("TTL", selection: $record.ttl) {
                        Text("Auto").tag(1); Text("5 minutes").tag(300); Text("1 hour").tag(3600); Text("1 day").tag(86400)
                        if ![1, 300, 3600, 86400].contains(record.ttl) { Text("\(record.ttl) s").tag(record.ttl) }
                    }
                } footer: {
                    if let problem, !record.content.isEmpty { Text(problem).foregroundStyle(.red) }
                    else if record.proxied { Text("Visitors reach Cloudflare, which forwards to your server; with Caddy on the server, choose SSL mode Full (strict) at Cloudflare.") }
                }
            }
            .navigationTitle(isNew ? "New record" : "Edit record")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await submit() } }.disabled(problem != nil || busy).accessibilityIdentifier("dns.save")
                }
            }
            .onAppear { if !isNew, record.name.hasSuffix("." + zone.name) { record.name = String(record.name.dropLast(zone.name.count + 1)) } else if !isNew, record.name == zone.name { record.name = "@" } }
        }
    }

    private var placeholder: String {
        switch record.type {
        case "A": "203.0.113.10"
        case "AAAA": "2001:db8::1"
        case "CNAME", "NS": "target.example.net"
        case "MX": "mail.example.net"
        default: String(localized: "Content")
        }
    }

    private func submit() async {
        busy = true; defer { busy = false }
        do { try await save(prepared); dismiss() } catch { self.error = error.localizedDescription }
    }
}
