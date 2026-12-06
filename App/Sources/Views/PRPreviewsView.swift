import DeckhandCore
import SwiftUI

/// Server → Pull request previews: every open pull request of a repository runs on this server, rebuilt on every
/// push and removed when it closes. Opens through the SSH tunnel, or at `pr-<n>.<domain>` with HTTPS.
struct PRPreviewsView: View {
    let server: Server
    private var connections: Connections { .shared }
    @State private var root = RootRunner()
    @State private var status: PRPreviews.Status?
    @State private var error: String?
    @State private var adding = false
    @State private var dropping: PRPreviews.Repo?
    @State private var httpsTask: DomainsView.Task?
    @State private var dns: [String: Bool] = [:]

    var body: some View {
        List {
            if let error { ProblemView(message: error, compact: true) }
            if let status {
                if !status.docker {
                    ProblemView(message: String(localized: "Docker isn't available to \(server.username) on this server. Install Docker or add the user to the docker group."), compact: true)
                }
                if status.repos.isEmpty {
                    Section {
                        Text("Each open pull request gets its own copy of the app on this server, built from its Dockerfile or compose file. It's rebuilt on every push and removed when the pull request closes.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                ForEach(status.repos) { repo in repoSection(repo, https: status.https) }
                Section {
                    Button { adding = true } label: { Label("Add a repository", systemImage: "plus") }
                        .accessibilityIdentifier("previews.add")
                } footer: {
                    Text("This server checks GitHub every 2 minutes with gh, so gh must be signed in here.")
                }
            } else if error == nil {
                HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
            }
        }
        .navigationTitle("Pull request previews")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { Task { await checkNow() } } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("Check now")
            }
        }
        .refreshable { await load() }
        .task {
            await load()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                if status?.repos.contains(where: { $0.previews.contains { $0.status == .building } }) == true { await load() }
            }
        }
        .sudoPassword(root, server: server)
        .appSheet(isPresented: $adding) {
            AddPreviewRepoSheet(server: server) { await load() }
        }
        .appSheet(item: $httpsTask) { t in
            RootTaskSheet(server: server, title: LocalizedStringKey(t.change.title), summary: LocalizedStringKey(t.summary),
                          files: t.change.files, script: t.change.script(id: t.id), steps: RootTaskSheet.changeSteps) { _ in
                Task { try? await Task.sleep(for: .seconds(2)); await load() }
            }
        }
        .confirmationDialog("Turn off previews for \(dropping?.config.repo ?? "")?", isPresented: .init(get: { dropping != nil }, set: { if !$0 { dropping = nil } }), titleVisibility: .visible) {
            Button("Remove previews", role: .destructive) { if let r = dropping { Task { await drop(r) } } }
        } message: {
            Text("All its previews stop. Their containers, images, volumes and checkouts are removed.")
        }
    }

    @ViewBuilder private func repoSection(_ repo: PRPreviews.Repo, https: Bool) -> some View {
        Section {
            if repo.previews.isEmpty {
                Text(repo.checked == nil ? String(localized: "Checking for pull requests…") : String(localized: "No open pull requests."))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(repo.previews) { p in
                NavigationLink {
                    PRPreviewDetailView(server: server, repo: repo.config, preview: p)
                } label: { PreviewRow(preview: p) }
                    .accessibilityIdentifier("preview.\(p.number)")
            }
            if let domain = repo.config.domain {
                if !https {
                    Button {
                        if let c = PRPreviews.httpsSetupChange(user: server.username) {
                            httpsTask = .init(id: ConfigChange.makeID(title: c.title), change: c,
                                              summary: String(localized: "Installs Caddy if needed and lets the previews add their own sites, so each one is served at pr-<number>.\(domain) with HTTPS."))
                        }
                    } label: { Label("Set up HTTPS for pr-<number>.\(domain)", systemImage: "lock") }
                }
                if dns[domain] == false {
                    Label("*.\(domain) doesn't point at this server yet. Add a wildcard DNS record (A or CNAME) for it.", systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.orange)
                }
            }
            Button("Turn off previews", role: .destructive) { dropping = repo }
                .accessibilityIdentifier("previews.drop.\(repo.config.slug)")
        } header: {
            Text(repo.config.repo)
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if let e = repo.error { Text(e).foregroundStyle(.red) }
                Text("Up to \(repo.config.max) at once · \(repo.config.memory) memory and \(repo.config.cpus) CPU per container")
                if let checked = repo.checked { Text("Checked \(checked.formatted(.relative(presentation: .named)))") }
            }
        }
        .task(id: repo.config.domain) {
            if let d = repo.config.domain, dns[d] == nil { await checkDNS(d) }
        }
    }

    private func sh(_ cmd: String) async throws -> String {
        #if DEBUG
        if PreviewsDemo.enabled { return PreviewsDemo.answer(cmd) }
        #endif
        return try await connections.connection(for: server).run(cmd, timeout: .seconds(60)).stdout
    }

    private func load() async {
        do {
            status = PRPreviews.parseStatus(try await sh(PRPreviews.statusCommand)); error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func checkNow() async {
        _ = try? await sh(PRPreviews.checkNowCommand)
        try? await Task.sleep(for: .seconds(2))
        await load()
    }

    private func drop(_ r: PRPreviews.Repo) async {
        guard let cmd = PRPreviews.dropCommand(slug: r.config.slug) else { return }
        do {
            _ = try await sh(cmd)
            status?.repos.removeAll { $0.id == r.id }
        } catch { self.error = error.localizedDescription }
    }

    private func checkDNS(_ domain: String) async {
        guard let out = try? await sh(Domains.checkCommand(PRPreviews.dnsProbeName(domain))) else { return }
        dns[domain] = Domains.parseCheck(out).dnsOK
    }
}

private struct PreviewRow: View {
    let preview: PRPreviews.Preview
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            AdaptiveStack {
                HStack(alignment: .firstTextBaseline) {
                    Text("#\(String(preview.number))").font(.body.monospacedDigit()).foregroundStyle(.secondary)
                    Text(preview.title).font(.body.weight(.medium)).lineLimit(3)
                }
                Spacer(minLength: 8)
                PreviewStatusPill(status: preview.status)
            }
            HStack(spacing: 6) {
                if let b = preview.branch { Text(b).lineLimit(1) }
                if let sha = preview.sha { Text(String(sha.prefix(7))).monospaced().fixedSize() }
                if let link = preview.link { Text(link.replacingOccurrences(of: "https://", with: "")).lineLimit(1) }
            }
            .font(.caption).foregroundStyle(.secondary)
            if preview.status == .failed, let e = preview.error { Text(e).font(.caption).foregroundStyle(.red) }
        }
    }
}

struct PreviewStatusPill: View {
    let status: PRPreviews.Preview.Status
    var body: some View {
        let (text, color): (Text, Color) = switch status {
        case .building: (Text("Building"), Theme.accent)
        case .ready: (Text("Live"), Theme.ok)
        case .failed: (Text("Failed"), Theme.bad)
        case .waiting: (Text("Waiting"), .secondary)
        }
        text.font(.caption2.weight(.semibold)).foregroundStyle(color).lineLimit(1).fixedSize()
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(color.opacity(0.13), in: Capsule())
    }
}

/// One preview: open it (tunnel or HTTPS), rebuild, the build log.
struct PRPreviewDetailView: View {
    let server: Server
    let repo: PRPreviews.Config
    let preview: PRPreviews.Preview
    @State private var log: String?
    @State private var browsing: BrowserTarget?
    @State private var rebuilding = false
    @State private var error: String?
    private var connections: Connections { .shared }

    var body: some View {
        List {
            if let error { ProblemView(message: error, compact: true) }
            Section {
                HStack { Text(preview.title).font(.headline); Spacer(); PreviewStatusPill(status: preview.status) }
                if let b = preview.branch { LabeledContent("Branch", value: b) }
                if let sha = preview.sha { LabeledContent("Commit", value: String(sha.prefix(7))) }
                if let m = preview.mode { LabeledContent("Built with", value: m == "compose" ? "Docker Compose" : "Dockerfile") }
                if let e = preview.error { Text(e).font(.footnote).foregroundStyle(.red) }
                if let e = preview.httpsError { Text("HTTPS: \(e)").font(.footnote).foregroundStyle(.orange) }
                if preview.status == .waiting {
                    Text("Only the newest \(repo.max) pull requests get a preview. This one starts when another closes.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            if preview.status == .ready, let port = preview.port {
                Section {
                    if let link = preview.link, let url = URL(string: link) {
                        Button { browsing = BrowserTarget(port: 0, url: url) } label: { Label(link.replacingOccurrences(of: "https://", with: ""), systemImage: "lock") }
                            .accessibilityIdentifier("preview.openLink")
                    }
                    Button { browsing = BrowserTarget(port: port) } label: { Label("Open through SSH", systemImage: "point.3.connected.trianglepath.dotted") }
                        .accessibilityIdentifier("preview.openTunnel")
                } footer: {
                    Text("Through SSH it works without a domain: the app forwards port \(String(port)) on the server, which only listens on localhost.")
                }
            }
            Section {
                Button { Task { await rebuild() } } label: {
                    HStack { Label("Rebuild now", systemImage: "hammer"); Spacer(); if rebuilding { ProgressView() } }
                }
                .disabled(rebuilding || preview.status == .waiting)
                if let url = preview.url.flatMap(URL.init(string:)) {
                    Link(destination: url) { Label("Pull request on GitHub", systemImage: "arrow.triangle.pull") }
                }
            }
            Section("Build log") {
                if let log {
                    Text(log).font(Theme.monoSmall).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                } else { ProgressView() }
            }
        }
        .navigationTitle("#\(String(preview.number))")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadLog() }
        .appSheet(item: $browsing) { BrowserSheet(server: server, port: $0.port, path: $0.path, publicURL: $0.url) }
    }

    private func sh(_ cmd: String?) async throws -> String {
        guard let cmd else { return "" }
        #if DEBUG
        if PreviewsDemo.enabled { return PreviewsDemo.answer(cmd) }
        #endif
        return try await connections.connection(for: server).run(cmd, timeout: .seconds(60)).stdout
    }

    private func loadLog() async {
        do { log = try await sh(PRPreviews.logCommand(slug: repo.slug, number: preview.number)) }
        catch { self.error = error.localizedDescription }
    }

    private func rebuild() async {
        rebuilding = true
        defer { rebuilding = false }
        do { _ = try await sh(PRPreviews.rebuildCommand(slug: repo.slug, number: preview.number)) }
        catch { self.error = error.localizedDescription }
        try? await Task.sleep(for: .seconds(2))
        await loadLog()
    }
}

private struct AddPreviewRepoSheet: View {
    let server: Server
    let done: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var repo = ""
    @State private var port = "3000"
    @State private var service = ""
    @State private var memory = "512m"
    @State private var cpus = "1"
    @State private var max = 3
    @State private var domain = ""
    @State private var comment = true
    @State private var saving = false
    @State private var error: String?

    private var config: PRPreviews.Config {
        PRPreviews.Config(repo: repo.trimmingCharacters(in: .whitespaces), port: Int(port) ?? 0,
                          service: service.isEmpty ? nil : service, memory: memory, cpus: cpus, max: max,
                          domain: domain.isEmpty ? nil : domain.lowercased(), comment: !domain.isEmpty && comment)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let error { ProblemView(message: error, compact: true) }
                Section {
                    TextField("owner/name", text: $repo).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("previews.repo")
                    LabeledContent("Port inside the container") {
                        TextField("3000", text: $port).keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(maxWidth: 90)
                    }
                    LabeledContent("Compose service") {
                        TextField("only with a compose file", text: $service).multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                } header: { Text("Repository") } footer: {
                    Text("Built from the pull request's Dockerfile, or with its compose file when you name the service that serves the app.")
                }
                Section("Limits") {
                    LabeledContent("Memory per container") { TextField("512m", text: $memory).multilineTextAlignment(.trailing).frame(maxWidth: 90).textInputAutocapitalization(.never) }
                    LabeledContent("CPUs per container") { TextField("1", text: $cpus).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(maxWidth: 90) }
                    Stepper("At most \(max) previews", value: $max, in: 1...10)
                }
                Section {
                    TextField("preview.example.com (optional)", text: $domain).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    if !domain.isEmpty { Toggle("Comment the link on the pull request", isOn: $comment) }
                } header: { Text("Domain") } footer: {
                    Text("With a domain, each preview is served at pr-<number>.<domain> with HTTPS. That needs a wildcard DNS record pointing at this server. Without one, open previews through SSH.")
                }
            }
            .navigationTitle("Add a repository")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Turn on") { Task { await save() } }
                        .disabled(repo.isEmpty || saving)
                        .accessibilityIdentifier("previews.save")
                }
            }
        }
    }

    private func save() async {
        if let p = config.problem { error = p; return }
        guard let cmd = PRPreviews.installCommand(config) else { return }
        saving = true
        defer { saving = false }
        do {
            let out: String
            #if DEBUG
            if PreviewsDemo.enabled { out = "@@ok" } else { out = try await Connections.shared.connection(for: server).run(cmd, timeout: .seconds(60)).stdout }
            #else
            out = try await Connections.shared.connection(for: server).run(cmd, timeout: .seconds(60)).stdout
            #endif
            if out.contains("@@nodocker") { error = String(localized: "Docker isn't available to this user."); return }
            if out.contains("@@nogh") { error = String(localized: "gh isn't installed on this server. Connect GitHub on this server first."); return }
            if out.contains("@@nopython") { error = String(localized: "python3 is missing on this server."); return }
            if out.contains("@@nocron") { error = String(localized: "cron is missing on this server."); return }
            await done()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

#if DEBUG
/// DECKHAND_SEED_PREVIEWS=1: a repository with a live preview, one building and one waiting (no server).
enum PreviewsDemo {
    static var enabled: Bool { ProcessInfo.processInfo.environment["DECKHAND_SEED_PREVIEWS"] == "1" }
    static func answer(_ cmd: String) -> String {
        if cmd.contains("tail -n 300") {
            return """
            Preview of #42 (8c1e2f7) at 2026-11-30 14:02:11
            $ git -C pr-42 fetch -q --depth 1 origin pull/42/head
            $ docker build -q -t deckhand-pr-acme-shop:42 pr-42
            sha256:4f0c2a9e1b7d
            $ docker run -d --name deckhand-pr-acme-shop-42 --memory 512m --cpus 1 -p 127.0.0.1:42000:3000 deckhand-pr-acme-shop:42
            $ caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile
            $ gh pr comment 42 -R acme/shop
            """
        }
        if cmd.contains("getent ahosts") { return "@@resolves 203.0.113.10\n@@local 203.0.113.10\n@@caddy yes" }
        if cmd.contains("@@repo") || cmd.contains("config.json)") {
            let now = Int(Date().timeIntervalSince1970)
            return """
            @@installed
            @@https
            @@repo {"comment":true,"cpus":"1","domain":"preview.example.com","max":2,"memory":"512m","port":3000,"repo":"acme/shop"}
            @@state {"checked":\(now - 40),"previews":{"42":{"number":42,"title":"New checkout flow","branch":"checkout-v2","sha":"8c1e2f7a9b","status":"ready","port":42000,"link":"https://pr-42.preview.example.com","mode":"docker","http":200,"commented":true},"44":{"number":44,"title":"Dark mode for the dashboard","branch":"dark-mode","sha":"d41f0be3c2","status":"building","port":42001},"39":{"number":39,"title":"Upgrade to Node 24","branch":"node-24","status":"waiting"}}}
            """
        }
        return "@@ok"
    }
}
#endif
