import DeckhandCore
import SwiftUI

/// The hosting accounts the user connected; tokens live in this device's Keychain.
enum HostedAccounts {
    private struct Stored: Codable { var token: String; var scope: String }

    static func client(_ p: HostedDeploys.Platform) -> HostedDeploys.Client? {
        #if DEBUG
        if ProcessInfo.processInfo.environment["DECKHAND_SEED_HOSTED"] == "1", p == .vercel {
            return HostedDeploys.Client(platform: .vercel, token: "seed", send: HostedDemo.answer)
        }
        #endif
        guard let raw = Keychain.get(p.keychainAccount), let s = try? JSONDecoder().decode(Stored.self, from: Data(raw.utf8)) else { return nil }
        return HostedDeploys.Client(platform: p, token: s.token, scope: s.scope, send: CloudClient.urlSession)
    }

    static func save(_ c: HostedDeploys.Client, token: String) {
        guard let data = try? JSONEncoder().encode(Stored(token: token, scope: c.scope)) else { return }
        Keychain.set(String(decoding: data, as: UTF8.self), for: c.platform.keychainAccount)
    }

    static func disconnect(_ p: HostedDeploys.Platform) { Keychain.set(nil, for: p.keychainAccount) }
}

/// Tools → Hosted deploys: Vercel, Netlify and Cloudflare Pages, connected or not.
struct HostedDeploysView: View {
    @State private var refresh = 0

    var body: some View {
        List {
            Section {
                ForEach(HostedDeploys.Platform.allCases) { p in
                    NavigationLink { HostedPlatformView(platform: p) } label: {
                        HStack {
                            Label(p.displayName, systemImage: "shippingbox")
                            Spacer()
                            Text(HostedAccounts.client(p) == nil ? "Not connected" : "Connected").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("hosted.\(p.rawValue)")
                }
            } footer: {
                Text("Start deploys and follow them on hosted platforms with your own token: state, preview addresses and build logs. Tokens stay in this device's Keychain and only go to the platform.")
            }
        }
        .id(refresh)
        .onAppear { refresh += 1 }
        .navigationTitle("Hosted deploys")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// One platform: connect with a token, then the projects.
struct HostedPlatformView: View {
    let platform: HostedDeploys.Platform
    @State private var client: HostedDeploys.Client?
    @State private var projects: [HostedDeploys.Project]?
    @State private var error: String?
    @State private var token = ""
    @State private var team = ""
    @State private var connecting = false

    init(platform: HostedDeploys.Platform) {
        self.platform = platform
        _client = State(initialValue: HostedAccounts.client(platform))
    }

    var body: some View {
        List {
            if let error { ProblemView(message: error, compact: true) }
            if let client {
                if let projects {
                    Section {
                        if projects.isEmpty { Text("No projects in this account yet.").foregroundStyle(.secondary) }
                        ForEach(projects) { p in
                            NavigationLink { HostedProjectView(client: client, project: p) } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(p.name)
                                    if let u = p.url { Text(u.host() ?? u.absoluteString).font(.caption).foregroundStyle(.secondary) }
                                }
                            }
                            .accessibilityIdentifier("hosted.project.\(p.name)")
                        }
                    }
                    Section {
                        Button("Disconnect \(platform.displayName)", role: .destructive) {
                            HostedAccounts.disconnect(platform); self.client = nil; self.projects = nil
                        }
                    }
                } else if error == nil {
                    HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
                }
            } else {
                Section {
                    SecureField("Token", text: $token).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("hosted.token")
                    if platform == .vercel {
                        TextField("Team ID (optional)", text: $team).textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    Button { Task { await connect() } } label: {
                        if connecting { ProgressView() } else { Text("Connect") }
                    }
                    .disabled(connecting || token.trimmingCharacters(in: .whitespacesAndNewlines).count < 10)
                    Link("Create a token at \(platform.displayName)", destination: platform.tokenPage)
                } header: { Text(platform.displayName) } footer: {
                    switch platform {
                    case .vercel: Text("Account Settings → Tokens. For a team's projects, scope the token to the team and enter its ID (Team Settings → General).")
                    case .netlify: Text("User settings → Applications → Personal access tokens.")
                    case .cloudflare: Text("My Profile → API Tokens → Create Token, with Account → Cloudflare Pages → Edit.")
                    }
                }
            }
        }
        .navigationTitle(platform.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
    }

    private func connect() async {
        connecting = true
        defer { connecting = false }
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let c = try await HostedDeploys.Client(platform: platform, token: t, scope: team.trimmingCharacters(in: .whitespaces),
                                                   send: CloudClient.urlSession).connect()
            HostedAccounts.save(c, token: t)
            client = c; token = ""; error = nil
            await load()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func load() async {
        guard let client else { return }
        do { projects = try await client.projects(); error = nil } catch { self.error = error.localizedDescription }
    }
}

/// One project: deploy now, and the recent deployments (refreshing while one builds).
struct HostedProjectView: View {
    let client: HostedDeploys.Client
    let project: HostedDeploys.Project
    @State private var deployments: [HostedDeploys.Deployment]?
    @State private var error: String?
    @State private var deploying = false
    @State private var confirm = false

    var body: some View {
        List {
            if let error { ProblemView(message: error, compact: true) }
            Section {
                if let u = project.url { Link(destination: u) { Label(u.host() ?? u.absoluteString, systemImage: "globe") } }
                Button { confirm = true } label: {
                    HStack {
                        Label("Deploy now", systemImage: "arrow.up.circle.fill").font(.body.weight(.semibold))
                        Spacer()
                        if deploying { ProgressView() }
                    }
                }
                .disabled(deploying || deployments == nil)
                .accessibilityIdentifier("hosted.deploy")
            } footer: {
                Text(deployFooter)
            }
            if let deployments {
                Section("Deployments") {
                    if deployments.isEmpty { Text("No deployments yet.").foregroundStyle(.secondary) }
                    ForEach(deployments) { d in
                        NavigationLink { HostedDeploymentView(client: client, project: project, deployment: d) } label: { DeploymentRow(d: d) }
                            .accessibilityIdentifier("hosted.deployment.\(d.id)")
                    }
                }
            } else if error == nil {
                HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
            }
        }
        .navigationTitle(project.name)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task {
            // Follows running deployments until they finish.
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(deployments?.contains(where: \.isRunning) == true ? 5 : 30))
            }
        }
        .confirmationDialog("Deploy \(project.name)?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Deploy") { Task { await deploy() } }
        } message: { Text(deployFooter) }
    }

    private var production: HostedDeploys.Deployment? { deployments?.first { $0.production && $0.state == .ready } ?? deployments?.first { $0.production } }

    private var deployFooter: String {
        switch client.platform {
        case .vercel: String(localized: "Builds the current production deployment again, with its settings.")
        case .netlify: String(localized: "Starts a new build of the production branch.")
        case .cloudflare: String(localized: "Builds the production branch (\(project.productionBranch ?? "main")) again.")
        }
    }

    private func load() async {
        do { deployments = try await client.deployments(project); error = nil } catch { self.error = error.localizedDescription }
    }

    private func deploy() async {
        deploying = true
        defer { deploying = false }
        do {
            try await client.deploy(project, from: production)
            try? await Task.sleep(for: .seconds(2))
            await load()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct DeploymentRow: View {
    let d: HostedDeploys.Deployment
    var body: some View {
        HStack(spacing: 10) {
            DeployStateIcon(state: d.state)
            VStack(alignment: .leading, spacing: 2) {
                Text(d.message ?? d.branch ?? d.id).lineLimit(1)
                HStack(spacing: 4) {
                    Text(d.production ? String(localized: "Production") : String(localized: "Preview"))
                    if let b = d.branch, d.message != nil { Text("·"); Text(b).lineLimit(1) }
                    if let c = d.created { Text("·"); Text(c, format: .relative(presentation: .named)) }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct DeployStateIcon: View {
    let state: HostedDeploys.Deployment.State
    var body: some View {
        Group {
            switch state {
            case .ready: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
            case .canceled: Image(systemName: "minus.circle").foregroundStyle(.secondary)
            case .building: ProgressView().controlSize(.small)
            case .queued: Image(systemName: "clock").foregroundStyle(.secondary)
            }
        }
        .frame(width: 22)
        .accessibilityLabel(state.title)
    }
}

extension HostedDeploys.Deployment.State {
    var title: String {
        switch self {
        case .queued: String(localized: "Queued")
        case .building: String(localized: "Building")
        case .ready: String(localized: "Ready")
        case .failed: String(localized: "Failed")
        case .canceled: String(localized: "Canceled")
        }
    }
}

/// One deployment: state, its preview address, and the build log.
struct HostedDeploymentView: View {
    let client: HostedDeploys.Client
    let project: HostedDeploys.Project
    @State var deployment: HostedDeploys.Deployment
    @State private var log: [String]?
    @State private var noLog = false
    @State private var error: String?

    var body: some View {
        List {
            Section {
                LabeledContent("State") { HStack(spacing: 6) { DeployStateIcon(state: deployment.state); Text(deployment.state.title) } }
                if let m = deployment.message { LabeledContent("Change", value: m) }
                if let b = deployment.branch { LabeledContent("Branch", value: b) }
                if let c = deployment.created { LabeledContent("Started", value: c.formatted(date: .abbreviated, time: .shortened)) }
                if let u = deployment.url {
                    Link(destination: u) { Label(deployment.production ? String(localized: "Open") : String(localized: "Open the preview"), systemImage: "safari") }
                        .accessibilityIdentifier("hosted.preview")
                }
                if let d = deployment.dashboard { Link(destination: d) { Label("Open in \(client.platform.displayName)", systemImage: "arrow.up.right.square") } }
            }
            if let e = deployment.error {
                Section("Error") { Text(e).font(Theme.monoSmall).foregroundStyle(.red).textSelection(.enabled) }
            }
            Section("Build log") {
                if let error { ProblemView(message: error, compact: true) }
                if noLog {
                    Text("\(client.platform.displayName) doesn't offer build logs over its API; open the deployment in \(client.platform.displayName) to read it.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if let log {
                    if log.isEmpty { Text("No lines yet.").foregroundStyle(.secondary) }
                    Text(log.suffix(400).joined(separator: "\n")).font(Theme.monoSmall).textSelection(.enabled)
                        .accessibilityIdentifier("hosted.log")
                } else {
                    ProgressView()
                }
            }
        }
        .navigationTitle(deployment.message ?? deployment.id)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            while !Task.isCancelled {
                await load()
                guard deployment.isRunning else { break }
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    private func load() async {
        do {
            if deployment.isRunning, let fresh = try await client.deployments(project).first(where: { $0.id == deployment.id }) { deployment = fresh }
            if let lines = try await client.log(project, deployment) { log = lines } else { noLog = true }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

#if DEBUG
/// DECKHAND_SEED_HOSTED=1: a Vercel account with one project and three deployments (no network).
enum HostedDemo {
    @Sendable static func answer(_ r: URLRequest) async throws -> (Data, Int) {
        let path = r.url?.path ?? ""
        let now = Int(Date().timeIntervalSince1970 * 1000)
        let body: String
        switch (r.httpMethod ?? "GET", path) {
        case ("GET", "/v10/projects"):
            body = #"{"projects":[{"id":"prj_shop","name":"shop","targets":{"production":{"alias":["shop.example.com"]}}}]}"#
        case ("GET", "/v7/deployments"):
            body = """
            {"deployments":[
             {"uid":"dpl_3","url":"shop-git-checkout-acme.vercel.app","readyState":"BUILDING","target":null,"created":\(now - 40_000),"meta":{"githubCommitRef":"checkout","githubCommitMessage":"One-page checkout"}},
             {"uid":"dpl_2","url":"shop-git-search-acme.vercel.app","readyState":"ERROR","target":null,"created":\(now - 3_600_000),"meta":{"githubCommitRef":"search","githubCommitMessage":"Search as you type"}},
             {"uid":"dpl_1","url":"shop-acme.vercel.app","readyState":"READY","target":"production","created":\(now - 86_400_000),"meta":{"githubCommitRef":"main","githubCommitMessage":"Faster product pages"}}],"pagination":{}}
            """
        case ("GET", let p) where p.hasSuffix("/events"):
            body = #"[{"type":"command","created":1,"text":"Running \"npm run build\""},{"type":"stdout","created":2,"text":"> shop@1.4.0 build"},{"type":"stdout","created":3,"text":"✓ Compiled successfully in 14.2s"},{"type":"stdout","created":4,"text":"Collecting page data ..."}]"#
        case ("POST", "/v13/deployments"):
            body = #"{"id":"dpl_4","readyState":"QUEUED"}"#
        default:
            body = #"{"user":{"id":"demo"}}"#
        }
        return (Data(body.utf8), 200)
    }
}
#endif
