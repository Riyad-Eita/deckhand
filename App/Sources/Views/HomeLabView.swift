import DeckhandCore
import SwiftUI

/// Server → Home lab: Proxmox, Home Assistant and Synology, through this server's SSH login.
struct HomeLabView: View {
    let server: Server

    var body: some View {
        List {
            Section {
                NavigationLink { ProxmoxView(server: server) } label: { Label("Proxmox VE", systemImage: "square.stack.3d.down.right") }
                    .accessibilityIdentifier("homelab.proxmox")
                NavigationLink { HomeAssistantView(server: server) } label: { Label("Home Assistant", systemImage: "house") }
                    .accessibilityIdentifier("homelab.ha")
                NavigationLink { SynologyView(server: server) } label: { Label("Synology", systemImage: "externaldrive.connected.to.line.below") }
                    .accessibilityIdentifier("homelab.synology")
            } footer: {
                Text("All through this server's SSH login — no extra ports to open. Proxmox and Synology are read on the machine itself; Home Assistant is called from this server.")
            }
        }
        .navigationTitle("Home lab")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Runs a command on the server, or answers from the demo data in DEBUG.
@MainActor
private func homeLabRun(_ server: Server, _ command: String, demo: String) async throws -> String {
    #if DEBUG
    if ProcessInfo.processInfo.environment["DECKHAND_SEED_HOMELAB"] == "1" { return demo }
    #endif
    let conn = try await Connections.shared.connection(for: server)
    return try await conn.run(command, timeout: .seconds(60)).stdout
}

// MARK: Proxmox

private struct ProxmoxView: View {
    let server: Server
    @State private var guests: [Proxmox.Guest]?
    @State private var notProxmox = false
    @State private var error: String?
    @State private var busy: String?
    @State private var confirm: (Proxmox.Action, Proxmox.Guest)?

    var body: some View {
        List {
            if let error { ProblemView(message: error, compact: true) }
            if notProxmox {
                Text("This server isn't a Proxmox VE host (pvesh isn't there). Add the Proxmox host itself as a server.").foregroundStyle(.secondary)
            } else if let guests {
                if guests.isEmpty { Text("No virtual machines or containers.").foregroundStyle(.secondary) }
                ForEach(guests) { g in
                    HStack(spacing: 12) {
                        Circle().fill(g.running ? Color.green : Color.secondary.opacity(0.4)).frame(width: 9, height: 9)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(g.name).font(.body.weight(.medium))
                            Text(detail(g)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if busy == g.id { ProgressView() }
                    }
                    .contextMenu { actions(g) }
                    .swipeActions { actions(g) }
                    .accessibilityIdentifier("proxmox.\(g.name)")
                }
            } else if error == nil {
                HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
            }
        }
        .navigationTitle("Proxmox VE")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .confirmationDialog(confirmTitle, isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }), titleVisibility: .visible) {
            if let (a, g) = confirm {
                Button(a.title, role: a == .start ? nil : .destructive) { Task { await run(a, g) } }
            }
        }
    }

    private var confirmTitle: String { confirm.map { "\($0.0.title): \($0.1.name)?" } ?? "" }

    @ViewBuilder private func actions(_ g: Proxmox.Guest) -> some View {
        if g.running {
            Button("Shut down") { confirm = (.shutdown, g) }.tint(.orange)
            Button("Reboot") { confirm = (.reboot, g) }
        } else {
            Button("Start") { confirm = (.start, g) }.tint(.green)
        }
    }

    private func detail(_ g: Proxmox.Guest) -> String {
        var parts = ["\(g.kind == .qemu ? "VM" : "CT") \(g.vmid)", g.node]
        if g.running, let cpu = g.cpu { parts.append(String(localized: "CPU \(Int(cpu * 100)) %")) }
        if let m = g.memory, g.running { parts.append(ByteCountFormatter.string(fromByteCount: m.used, countStyle: .memory) + " / " + ByteCountFormatter.string(fromByteCount: m.total, countStyle: .memory)) }
        return parts.joined(separator: " · ")
    }

    private func load() async {
        do {
            let out = try await homeLabRun(server, Proxmox.listCommand, demo: HomeLabDemo.proxmox)
            notProxmox = !Proxmox.isProxmox(out)
            guests = Proxmox.parse(out)
            if !notProxmox, guests?.isEmpty == true, out.contains("sudo") { error = String(localized: "pvesh needs root. Log in to the Proxmox host as root, or allow sudo without a password.") }
            else { error = nil }
        } catch { self.error = error.localizedDescription }
    }

    private func run(_ a: Proxmox.Action, _ g: Proxmox.Guest) async {
        guard let cmd = Proxmox.actionCommand(a, guest: g) else { return }
        busy = g.id
        defer { busy = nil }
        do {
            let out = try await homeLabRun(server, cmd, demo: "@@exit 0")
            if !out.contains("@@exit 0") { error = out.replacingOccurrences(of: "@@exit", with: "exit").trimmingCharacters(in: .whitespacesAndNewlines) }
            try? await Task.sleep(for: .seconds(2))
            await load()
        } catch { self.error = error.localizedDescription }
    }
}

extension Proxmox.Action {
    var title: String {
        switch self {
        case .start: String(localized: "Start")
        case .shutdown: String(localized: "Shut down")
        case .reboot: String(localized: "Reboot")
        case .stop: String(localized: "Stop")
        }
    }
}

// MARK: Home Assistant

private struct HomeAssistantView: View {
    let server: Server
    @AppStorage private var base: String
    @State private var token = ""
    @State private var connected: Bool
    @State private var entities: [HomeAssistant.Entity]?
    @State private var error: String?
    @State private var busy: String?
    @State private var filter = ""

    init(server: Server) {
        self.server = server
        _base = AppStorage(wrappedValue: "http://localhost:8123", "ha.base.\(server.id.uuidString)")
        _connected = State(initialValue: Keychain.get("ha.token.\(server.id.uuidString)") != nil || ProcessInfo.processInfo.environment["DECKHAND_SEED_HOMELAB"] == "1")
    }

    private var account: String { "ha.token.\(server.id.uuidString)" }

    var body: some View {
        List {
            if let error { ProblemView(message: error, compact: true) }
            if connected {
                if entities != nil {
                    ForEach(groups, id: \.key) { domain, list in
                        Section(domain.replacingOccurrences(of: "_", with: " ").capitalized) {
                            ForEach(list) { e in row(e) }
                        }
                    }
                    Section {
                        Button("Disconnect Home Assistant", role: .destructive) { Keychain.set(nil, for: account); connected = false; entities = nil }
                    }
                } else if error == nil {
                    HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
                }
            } else {
                Section {
                    TextField("Address as the server sees it", text: $base).keyboardType(.URL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Long-lived access token", text: $token).accessibilityIdentifier("ha.token")
                    Button("Connect") { Task { await connect() } }
                        .disabled(!HomeAssistant.validURL(base) || token.count < 20 || !tokenLooksSafe)
                } footer: {
                    Text("In Home Assistant: your profile → Security → Long-lived access tokens. The server calls Home Assistant at this address (localhost when it runs there). The token stays in this device's Keychain; on the server it only exists for the moment of each call, in a private file.")
                }
            }
        }
        .searchable(text: $filter)
        .navigationTitle("Home Assistant")
        .navigationBarTitleDisplayMode(.inline)
        .task { if connected { await load() } }
        .refreshable { await load() }
    }

    private var groups: [(key: String, value: [HomeAssistant.Entity])] {
        let all = entities ?? []
        let shown = filter.isEmpty ? all : all.filter { $0.name.localizedCaseInsensitiveContains(filter) || $0.id.contains(filter.lowercased()) }
        return Dictionary(grouping: shown, by: \.domain).sorted { $0.key < $1.key }
    }

    private var tokenLooksSafe: Bool { token.trimmingCharacters(in: .whitespaces).range(of: #"^[A-Za-z0-9._\-]+$"#, options: .regularExpression) != nil }

    private func row(_ e: HomeAssistant.Entity) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(e.name)
                Text(e.id).font(.caption2.monospaced()).foregroundStyle(.secondary)
            }
            Spacer()
            if busy == e.id { ProgressView() }
            else if e.toggles {
                Toggle("", isOn: Binding(get: { e.isOn }, set: { _ in Task { await toggle(e) } })).labelsHidden()
                    .accessibilityIdentifier("ha.toggle.\(e.id)")
            } else {
                Text(e.state).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }

    private func call(path: String, body: String? = nil) async throws -> String {
        #if DEBUG
        if ProcessInfo.processInfo.environment["DECKHAND_SEED_HOMELAB"] == "1" { return body == nil ? HomeLabDemo.homeAssistant : "[]\n@@status 200" }
        #endif
        guard let cmd = HomeAssistant.requestCommand(base: base, path: path, body: body),
              let t = Keychain.get(account) ?? (token.isEmpty ? nil : token) else { throw HomeAssistantFailure(String(localized: "Home Assistant can't be reached from the server at this address.")) }
        let conn = try await Connections.shared.connection(for: server)
        let channel = try await conn.openChannel(cmd)
        defer { channel.close() }
        try await channel.send(t.trimmingCharacters(in: .whitespaces))
        var out = ""
        for try await line in channel.lines { out += line + "\n" }
        if let f = HomeAssistant.failure(out) { throw HomeAssistantFailure(f) }
        return out
    }

    private func connect() async {
        do {
            _ = try await call(path: "/api/states")
            Keychain.set(token.trimmingCharacters(in: .whitespaces), for: account)
            token = ""; connected = true; error = nil
            await load()
        } catch { self.error = error.localizedDescription }
    }

    private func load() async {
        do { entities = HomeAssistant.parseStates(try await call(path: "/api/states")); error = nil }
        catch { self.error = error.localizedDescription }
    }

    private func toggle(_ e: HomeAssistant.Entity) async {
        busy = e.id
        defer { busy = nil }
        let t = HomeAssistant.toggle(e)
        do {
            _ = try await call(path: t.path, body: t.body)
            if ProcessInfo.processInfo.environment["DECKHAND_SEED_HOMELAB"] == "1", let i = entities?.firstIndex(where: { $0.id == e.id }) {
                entities?[i].state = e.isOn ? "off" : "on"
            } else {
                await load()
            }
        } catch { self.error = error.localizedDescription }
    }
}

private struct HomeAssistantFailure: LocalizedError { let message: String; init(_ m: String) { message = m }; var errorDescription: String? { message } }

// MARK: Synology

private struct SynologyView: View {
    let server: Server
    @State private var status: Synology.Status?
    @State private var error: String?

    var body: some View {
        List {
            if let error { ProblemView(message: error, compact: true) }
            if let status {
                if !status.isSynology {
                    Text("This server isn't a Synology NAS. Turn on SSH in DSM (Control Panel → Terminal & SNMP) and add the NAS as a server.").foregroundStyle(.secondary)
                } else {
                    Section {
                        if let m = status.model { LabeledContent("Model", value: m) }
                        if let v = status.version { LabeledContent("System", value: v) }
                    }
                    Section("Volumes") {
                        ForEach(status.volumes) { v in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack { Text(v.path).font(.body.weight(.medium)); Spacer(); Text("\(v.used) / \(v.size)").foregroundStyle(.secondary) }
                                ProgressView(value: Double(v.percent), total: 100).tint(v.percent >= 90 ? .red : v.percent >= 80 ? .orange : Theme.accent)
                            }
                        }
                    }
                    Section("Disk arrays") {
                        ForEach(status.arrays) { a in
                            Label {
                                HStack { Text("\(a.name) · \(a.level.uppercased())"); Spacer(); Text(a.healthy ? String(localized: "Healthy") : String(localized: "Degraded — \(a.detail)")).foregroundStyle(a.healthy ? Color.secondary : Color.red) }
                            } icon: { Image(systemName: a.healthy ? "checkmark.shield" : "exclamationmark.triangle.fill").foregroundStyle(a.healthy ? .green : .red) }
                        }
                    }
                    if !status.packages.isEmpty {
                        Section("Packages") {
                            ForEach(status.packages) { p in
                                LabeledContent(p.name, value: p.running ? String(localized: "Running") : String(localized: "Stopped"))
                            }
                        }
                    }
                }
            } else if error == nil {
                HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
            }
        }
        .navigationTitle("Synology")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do { status = Synology.parse(try await homeLabRun(server, Synology.statusCommand, demo: HomeLabDemo.synology)); error = nil }
        catch { self.error = error.localizedDescription }
    }
}

#if DEBUG
/// DECKHAND_SEED_HOMELAB=1: a Proxmox host, Home Assistant and a Synology NAS (no network).
enum HomeLabDemo {
    static let proxmox = """
    [{"type":"qemu","vmid":101,"name":"web","node":"pve","status":"running","cpu":0.04,"mem":2147483648,"maxmem":4294967296,"uptime":86400},
     {"type":"lxc","vmid":102,"name":"pihole","node":"pve","status":"running","cpu":0.01,"mem":134217728,"maxmem":536870912},
     {"type":"qemu","vmid":110,"name":"windows-test","node":"pve","status":"stopped","maxmem":8589934592}]
    """
    static let homeAssistant = """
    [{"entity_id":"light.kitchen","state":"on","attributes":{"friendly_name":"Kitchen"}},
     {"entity_id":"light.desk","state":"off","attributes":{"friendly_name":"Desk lamp"}},
     {"entity_id":"switch.printer","state":"off","attributes":{"friendly_name":"3D printer"}},
     {"entity_id":"sensor.living_temp","state":"21.5","attributes":{"friendly_name":"Living room","unit_of_measurement":"°C"}}]
    @@status 200
    """
    static let synology = """
    @@model DS920+
    @@version DSM 7.2.2-72806
    @@vol /volume1 10T 6.1T 61%
    @@md md2 raid5 [UUUU]
    @@pkg ContainerManager on
    @@pkg HyperBackup on
    @@pkg PlexMediaServer off
    """
}
#endif
