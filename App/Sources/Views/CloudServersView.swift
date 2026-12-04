import DeckhandCore
import DeckhandSSH
import SwiftData
import SwiftUI

/// The cloud accounts the user connected, with their tokens from the Keychain.
enum CloudAccounts {
    static func client(_ provider: CloudProvider) -> CloudClient? {
        #if DEBUG
        if ProcessInfo.processInfo.environment["DECKHAND_SEED_CLOUD"] == "1", provider == .hetzner {
            return CloudClient(provider: .hetzner, credential: .token("seed"), send: CloudDemo.answer)
        }
        #endif
        guard let raw = Keychain.get(provider.keychainAccount), !raw.isEmpty else { return nil }
        if provider == .lightsail {
            guard let c = try? JSONDecoder().decode(AWSSigV4.Credentials.self, from: Data(raw.utf8)) else { return nil }
            return CloudClient(provider: provider, credential: .aws(c), send: CloudClient.urlSession)
        }
        return CloudClient(provider: provider, credential: .token(raw), send: CloudClient.urlSession)
    }

    static func disconnect(_ provider: CloudProvider) { Keychain.set(nil, for: provider.keychainAccount) }
}

/// Tools → Cloud servers: the three providers, connected or not.
struct CloudServersView: View {
    @State private var refresh = 0

    var body: some View {
        List {
            Section {
                ForEach(CloudProvider.allCases) { p in
                    NavigationLink { CloudProviderView(provider: p) } label: {
                        HStack {
                            Label(p.displayName, systemImage: "cloud")
                            Spacer()
                            Text(CloudAccounts.client(p) == nil ? "Not connected" : "Connected")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("cloud.provider.\(p.rawValue)")
                }
            } footer: {
                Text("Create a server with your own account, ready to use: Deckhand adds it with a key made on this device and knows its identity from the first connect. Tokens stay in this device's Keychain and only go to the provider.")
            }
            if CloudProvider.allCases.contains(where: { CloudAccounts.client($0) != nil }) {
                Section {
                    NavigationLink { CloudCostView() } label: { Label("Costs this month", systemImage: "eurosign.circle") }
                        .accessibilityIdentifier("cloud.costs")
                } footer: {
                    Text("What your accounts cost, a budget with an alert, and what you pay for without using it.")
                }
            }
        }
        .id(refresh)
        .onAppear { refresh += 1 }
        .navigationTitle("Cloud servers")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// One provider: connect with a token, then its servers.
struct CloudProviderView: View {
    let provider: CloudProvider
    @Query private var saved: [Server]
    @State private var client: CloudClient?
    @State private var servers: [CloudServer]?
    @State private var error: String?
    @State private var creating = false
    @State private var token = ""
    @State private var accessKey = ""
    @State private var secret = ""
    @State private var region = "eu-central-1"

    init(provider: CloudProvider) {
        self.provider = provider
        _client = State(initialValue: CloudAccounts.client(provider))
    }

    var body: some View {
        List {
            if let error { ProblemView(message: error, compact: true) }
            if let client {
                if let servers {
                    Section {
                        if servers.isEmpty { Text("No servers in this account yet.").foregroundStyle(.secondary) }
                        ForEach(servers) { s in
                            NavigationLink {
                                CloudServerView(client: client, server: s, saved: match(s)) { await load() }
                            } label: { CloudServerRow(server: s, inDeckhand: match(s) != nil) }
                            .accessibilityIdentifier("cloud.server.\(s.name)")
                        }
                    }
                    Section {
                        Button { creating = true } label: { Label("Create a server", systemImage: "plus.circle.fill") }
                            .accessibilityIdentifier("cloud.create")
                    }
                    Section {
                        Button("Disconnect \(provider.displayName)", role: .destructive) {
                            CloudAccounts.disconnect(provider); self.client = nil; self.servers = nil
                        }
                    }
                } else if error == nil {
                    HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
                }
            } else {
                connectForm
            }
        }
        .navigationTitle(provider.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
        .appSheet(isPresented: $creating) {
            if let client { CloudCreateView(client: client) { await load() } }
        }
    }

    @ViewBuilder private var connectForm: some View {
        Section {
            if provider == .lightsail {
                TextField("Access key ID", text: $accessKey).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Secret access key", text: $secret)
                TextField("Region, e.g. eu-central-1", text: $region).textInputAutocapitalization(.never).autocorrectionDisabled()
            } else {
                SecureField("API token", text: $token).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("cloud.token")
            }
            Button("Connect") { connect() }
                .disabled(provider == .lightsail ? (accessKey.count < 16 || secret.count < 20
                                                        || !CloudClient.isValidAWSRegion(region.trimmingCharacters(in: .whitespaces).lowercased())) : token.count < 20)
            Link("Create a token at \(provider.displayName)", destination: provider.tokenPage)
        } header: { Text(provider.displayName) } footer: {
            switch provider {
            case .hetzner: Text("In your project: Security → API tokens → Generate, with Read & Write.")
            case .digitalOcean: Text("API → Generate New Token, with write access (or custom scopes: droplet, ssh_key, actions, regions, sizes, snapshot).")
            case .lightsail: Text("An IAM user's access key with Lightsail permissions. Servers are created in this region.")
            }
        }
    }

    private func connect() {
        if provider == .lightsail {
            let c = AWSSigV4.Credentials(accessKeyID: accessKey.trimmingCharacters(in: .whitespaces),
                                         secretAccessKey: secret.trimmingCharacters(in: .whitespaces), region: region.trimmingCharacters(in: .whitespaces).lowercased())
            guard let data = try? JSONEncoder().encode(c) else { return }
            Keychain.set(String(decoding: data, as: UTF8.self), for: provider.keychainAccount)
        } else {
            Keychain.set(token.trimmingCharacters(in: .whitespacesAndNewlines), for: provider.keychainAccount)
        }
        token = ""; secret = ""
        client = CloudAccounts.client(provider)
        Task { await load() }
    }

    private func match(_ s: CloudServer) -> Server? {
        saved.first { $0.host == s.ipv4 || ($0.host == s.ipv6 && s.ipv6 != nil) }
    }

    private func load() async {
        guard let client else { return }
        do { servers = try await client.servers(); error = nil } catch { self.error = error.localizedDescription }
    }
}

private struct CloudServerRow: View {
    let server: CloudServer
    let inDeckhand: Bool
    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(server.isRunning ? Color.green : server.isBusy ? .orange : .secondary).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(server.name).font(.body.weight(.medium))
                Text([server.ipv4, server.plan, server.region].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if inDeckhand { Text("In Deckhand").font(.caption2.weight(.semibold)).foregroundStyle(Theme.accent) }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Create

/// Name, region and plan; then the server is created, started and added to Deckhand with a pinned identity.
struct CloudCreateView: View {
    let client: CloudClient
    let created: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var options: CloudOptions?
    @State private var name = "server-\(Int.random(in: 100...999))"
    @State private var region = ""
    @State private var plan = ""
    @State private var harden = true
    @State private var steps: [(String, StepState)] = []
    @State private var error: String?
    @State private var result: Server?
    @State private var open: Server?
    @State private var confirming = false

    enum StepState { case running, done, failed }

    private var plans: [CloudPlan] { options?.plans(in: region) ?? [] }
    private var chosen: CloudPlan? { plans.first { $0.id == plan } }

    var body: some View {
        NavigationStack {
            Form {
                if let error { ProblemView(message: error, compact: true) }
                if steps.isEmpty { form } else { progress }
            }
            .navigationTitle("New server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(result == nil ? "Cancel" : "Done") { dismiss() }.disabled(!steps.isEmpty && result == nil && error == nil)
                }
            }
            .task { await loadOptions() }
            .confirmationDialog("Create \(name)?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Create for \(chosen?.price ?? "")/month") { Task { await create() } }
            } message: {
                Text("\(client.provider.displayName) bills this server to your account until you delete it.")
            }
            .navigationDestination(item: $open) { server in
                if harden { ProvisionView(server: server) } else { ServerView(server: server) }
            }
        }
    }

    @ViewBuilder private var form: some View {
        if let options {
            Section {
                TextField("Name", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("cloud.name")
                Picker("Region", selection: $region) {
                    ForEach(options.regions) { Text($0.name.isEmpty ? $0.id : "\($0.name) (\($0.id))").tag($0.id) }
                }
                Picker("Plan", selection: $plan) {
                    ForEach(plans) { p in
                        Text("\(p.id) — \(p.summary)\(p.price.map { " · \($0)/mo" } ?? "")").tag(p.id)
                    }
                }
                .pickerStyle(.navigationLink)
                .onChange(of: region) { if !plans.contains(where: { $0.id == plan }) { plan = plans.first?.id ?? "" } }
            } footer: {
                if !name.isEmpty && !CloudNewServer.isValidName(name) { Text("Use letters, digits and dashes.").foregroundStyle(.red) }
            }
            Section {
                LabeledContent("System", value: "Ubuntu 24.04")
                LabeledContent("Login", value: client.provider.loginUser)
                Toggle("Harden it next", isOn: $harden)
            } footer: {
                Text("Deckhand makes a login key and the server's identity on this device and hands them to the server when it starts, so the first connection is already trusted. Hardening adds an admin user, turns off root and password logins and sets up a firewall — you check each step.")
            }
            Section {
                Button { confirming = true } label: {
                    Text(chosen?.price.map { "Create — \($0)/month" } ?? "Create").frame(maxWidth: .infinity).font(.headline)
                }
                .disabled(!CloudNewServer.isValidName(name) || region.isEmpty || plan.isEmpty)
                .accessibilityIdentifier("cloud.createButton")
            }
        } else if error == nil {
            HStack { Spacer(); ProgressView(); Spacer() }
        }
    }

    @ViewBuilder private var progress: some View {
        Section {
            ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                HStack(spacing: 10) {
                    switch step.1 {
                    case .running: ProgressView().controlSize(.small)
                    case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                    }
                    Text(step.0)
                }
            }
        }
        if let result {
            Section {
                Button(harden ? "Harden \(result.displayName)" : "Open \(result.displayName)") { open = result }
                    .font(.headline)
                    .accessibilityIdentifier("cloud.open")
            }
        }
    }

    private func loadOptions() async {
        do {
            let o = try await client.options()
            options = o
            let preferred = ["fsn1", "nbg1", "fra1", "ams3", "eu-central-1a"]
            region = preferred.first { id in o.regions.contains { $0.id == id } } ?? o.regions.first?.id ?? ""
            plan = o.plans(in: region).first?.id ?? ""
        } catch { self.error = error.localizedDescription }
    }

    private func step(_ title: String) -> Int { steps.append((title, .running)); return steps.count - 1 }
    private func finish(_ i: Int, _ ok: Bool = true) { steps[i].1 = ok ? .done : .failed }

    private func create() async {
        error = nil
        let device = UIDevice.current.name.replacingOccurrences(of: " ", with: "-")
        let login = DeviceKeys.generate(comment: "deckhand@\(device)")
        let host = SSHKeys.generateEd25519(comment: "host")
        let spec = CloudNewServer(name: name, region: region, plan: plan, loginPublicKey: login.publicKey,
                                  hostPrivateKey: host.privateKey, hostPublicKey: host.publicKey)
        var i = step(String(localized: "Creating \(name) at \(client.provider.displayName)"))
        do {
            let new = try await client.create(spec)
            finish(i)
            i = step(String(localized: "Starting"))
            let running = try await client.waitUntilRunning(new)
            finish(i)
            guard let ip = running.ipv4 else { throw CloudError(String(localized: "The server has no public address.")) }
            i = step(String(localized: "Waiting for SSH on \(ip)"))
            try await waitForSSH(ip: ip, user: client.provider.loginUser, key: login.privateKey, pinned: CloudNewServer.keyOnly(host.publicKey))
            finish(i)
            let server = Server(name: name, host: ip, username: client.provider.loginUser, authKind: .key)
            server.pinnedHostKey = CloudNewServer.keyOnly(host.publicKey)
            context.insert(server)
            Keychain.set(login.privateKey, for: server.secretAccount)
            try? context.save()
            i = step(String(localized: "Added to Deckhand"))
            finish(i)
            result = server
            await created()
        } catch {
            finish(i, false)
            self.error = error.localizedDescription
        }
    }

    /// cloud-init installs the key and the identity while the server boots; retry until a pinned login works.
    private func waitForSSH(ip: String, user: String, key: String, pinned: String) async throws {
        let clock = ContinuousClock()
        let end = clock.now + .seconds(300)
        var last: Error?
        while clock.now < end {
            let conn = SSHConnection(endpoint: DemoHosts.endpoint(host: ip, port: 22, username: user), credential: .privateKey(key, passphrase: nil))
            do {
                try await conn.connect(pinnedHostKey: pinned) { _, _ in false }
                await conn.disconnect()
                return
            } catch SSHError.hostKeyChanged {
                throw CloudError(String(localized: "The server answered with a different identity than the one Deckhand gave it. Don't use it; delete it at the provider."))
            } catch {
                last = error
            }
            try await Task.sleep(for: .seconds(5))
        }
        throw CloudError(String(localized: "The server runs, but SSH didn't answer within five minutes. \(last?.localizedDescription ?? "")"))
    }
}

// MARK: - One server

struct CloudServerView: View {
    let client: CloudClient
    @State var server: CloudServer
    let saved: Server?
    let changed: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var working: String?
    @State private var message: String?
    @State private var error: String?
    @State private var resizing = false
    @State private var snapshotting = false
    @State private var deleting = false

    var body: some View {
        List {
            if let error { ProblemView(message: error, compact: true) }
            if let message { Label(message, systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
            Section {
                LabeledContent("Status", value: server.status)
                if let v4 = server.ipv4 { LabeledContent("IPv4") { Text(v4).font(.body.monospaced()).textSelection(.enabled) } }
                if let v6 = server.ipv6 { LabeledContent("IPv6") { Text(v6).font(.caption.monospaced()).textSelection(.enabled) } }
                LabeledContent("Plan", value: server.plan)
                if !server.summary.isEmpty { LabeledContent("Size", value: server.summary) }
                LabeledContent("Region", value: server.region)
            }
            if let saved {
                Section { NavigationLink("Open in Deckhand") { ServerView(server: saved) } }
            }
            Section {
                if client.provider.canResize {
                    Button { resizing = true } label: { Label("Change plan", systemImage: "arrow.up.and.down.square") }
                }
                Button { snapshotting = true } label: { Label("Take a snapshot", systemImage: "camera") }
                Button(role: .destructive) { deleting = true } label: { Label("Delete server", systemImage: "trash") }
                    .accessibilityIdentifier("cloud.delete")
            } footer: {
                if let working { HStack { ProgressView().controlSize(.small); Text(working) } }
            }
            .disabled(working != nil)
        }
        .navigationTitle(server.name)
        .navigationBarTitleDisplayMode(.inline)
        .appSheet(isPresented: $resizing) {
            CloudResizeSheet(client: client, server: server) { plan in await run(String(localized: "Changing the plan — the server restarts…")) { try await client.resize(server, to: plan); server.plan = plan; return String(localized: "The plan is now \(plan).") } }
        }
        .alert("Take a snapshot", isPresented: $snapshotting) {
            Button("Take snapshot") {
                Task { await run(String(localized: "Taking the snapshot…")) { try await client.snapshot(server, name: "\(server.name)-\(Date().formatted(.iso8601.year().month().day()))"); return String(localized: "Snapshot taken.") } }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("A copy of the whole disk. The provider bills its storage until you delete it there.") }
        .appSheet(isPresented: $deleting) {
            CloudDeleteSheet(server: server, inDeckhand: saved != nil) { alsoRemove in
                await run(String(localized: "Deleting…")) {
                    try await client.delete(server)
                    if alsoRemove, let saved {
                        Keychain.set(nil, for: saved.secretAccount)
                        context.delete(saved)
                    }
                    return String(localized: "Deleted.")
                }
                if error == nil { await changed(); dismiss() }
            }
        }
    }

    private func run(_ what: String, _ action: () async throws -> String) async {
        working = what; error = nil; message = nil
        defer { working = nil }
        do {
            message = try await action()
            if let fresh = try? await client.servers().first(where: { $0.id == server.id }) { server = fresh }
            await changed()
        } catch { self.error = error.localizedDescription }
    }
}

private struct CloudResizeSheet: View {
    let client: CloudClient
    let server: CloudServer
    let resize: (String) async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var plans: [CloudPlan]?
    @State private var plan = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                if let error { ProblemView(message: error, compact: true) }
                if let plans {
                    Picker("Plan", selection: $plan) {
                        ForEach(plans) { p in Text("\(p.id) — \(p.summary)\(p.price.map { " · \($0)/mo" } ?? "")").tag(p.id) }
                    }
                    .pickerStyle(.inline)
                } else if error == nil { ProgressView() }
            }
            .navigationTitle("Change plan")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                Text("The server is switched off for a minute while the plan changes. The disk keeps its size, so you can go back to a smaller plan.")
                    .font(.footnote).foregroundStyle(.secondary).padding()
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Change") { let p = plan; dismiss(); Task { await resize(p) } }.disabled(plan.isEmpty || plan == server.plan)
                }
            }
            .task {
                do { plans = try await client.options().plans(in: server.region).filter { $0.id != server.plan } }
                catch { self.error = error.localizedDescription }
            }
        }
    }
}

/// Deleting can't be undone: type the server's name.
private struct CloudDeleteSheet: View {
    let server: CloudServer
    let inDeckhand: Bool
    let delete: (Bool) async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var typed = ""
    @State private var alsoRemove = true

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(server.name, text: $typed).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("cloud.deleteName")
                } header: { Text("Type \(server.name) to delete it") } footer: {
                    Text("The server and everything on its disk are gone for good. Snapshots stay.")
                }
                if inDeckhand { Toggle("Also remove it from Deckhand", isOn: $alsoRemove) }
                Section {
                    Button("Delete \(server.name)", role: .destructive) { let a = alsoRemove; dismiss(); Task { await delete(a && inDeckhand) } }
                        .disabled(typed != server.name)
                        .accessibilityIdentifier("cloud.deleteConfirm")
                }
            }
            .navigationTitle("Delete server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

#if DEBUG
/// DECKHAND_SEED_CLOUD=1: a Hetzner account with two servers, for UI tests and screenshots (no network).
enum CloudDemo {
    @Sendable static func answer(_ r: URLRequest) async throws -> (Data, Int) {
        let path = r.url?.path ?? ""
        let body: String
        switch (r.httpMethod ?? "GET", path) {
        case ("GET", "/v1/servers"):
            body = """
            {"servers":[
             {"id":1,"name":"shop","status":"running","public_net":{"ipv4":{"ip":"192.0.2.10"},"ipv6":{"ip":"2001:db8:10::/64"}},"server_type":{"name":"cx32","cores":4,"memory":8.0,"disk":80,"prices":[{"location":"fsn1","price_monthly":{"gross":"8.09"}}]},"datacenter":{"location":{"name":"fsn1"}}},
             {"id":2,"name":"staging","status":"off","public_net":{"ipv4":{"ip":"192.0.2.11"}},"server_type":{"name":"cx22","cores":2,"memory":4.0,"disk":40,"prices":[{"location":"nbg1","price_monthly":{"gross":"4.51"}}]},"datacenter":{"location":{"name":"nbg1"}}}]}
            """
        case ("GET", "/v1/locations"):
            body = #"{"locations":[{"name":"fsn1","city":"Falkenstein","country":"DE"},{"name":"nbg1","city":"Nuremberg","country":"DE"},{"name":"hel1","city":"Helsinki","country":"FI"}]}"#
        case ("GET", "/v1/server_types"):
            body = """
            {"server_types":[
             {"name":"cx22","cores":2,"memory":4.0,"disk":40,"prices":[{"location":"fsn1","price_monthly":{"gross":"4.51"}},{"location":"nbg1","price_monthly":{"gross":"4.51"}},{"location":"hel1","price_monthly":{"gross":"4.51"}}]},
             {"name":"cx32","cores":4,"memory":8.0,"disk":80,"prices":[{"location":"fsn1","price_monthly":{"gross":"8.09"}},{"location":"nbg1","price_monthly":{"gross":"8.09"}}]},
             {"name":"cx42","cores":8,"memory":16.0,"disk":160,"prices":[{"location":"fsn1","price_monthly":{"gross":"19.51"}}]}]}
            """
        case ("GET", "/v1/volumes"):
            body = #"{"volumes":[{"name":"shop-data","size":100,"server":1},{"name":"old-backups","size":50,"server":null}]}"#
        case ("GET", "/v1/pricing"):
            body = #"{"pricing":{"currency":"EUR","volume":{"price_per_gb_month":{"gross":"0.0440"}}}}"#
        case ("GET", "/v1/floating_ips"):
            body = #"{"floating_ips":[{"ip":"192.0.2.99","server":null}]}"#
        case ("GET", "/v1/primary_ips"):
            body = #"{"primary_ips":[]}"#
        case ("POST", let p) where p.hasPrefix("/v1/servers/"):
            body = #"{"action":{"id":1,"status":"running"}}"#
        case ("GET", "/v1/actions/1"):
            try await Task.sleep(for: .seconds(1))
            body = #"{"action":{"id":1,"status":"success"}}"#
        case ("DELETE", _):
            body = #"{"action":{"id":1}}"#
        default:
            return (Data(#"{"error":{"message":"Not in the demo."}}"#.utf8), 400)
        }
        return (Data(body.utf8), 200)
    }
}
#endif
