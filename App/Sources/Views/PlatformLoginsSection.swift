import DeckhandCore
import SwiftUI

/// Server Tools → GitLab, Docker Hub, Vercel, Cloudflare on this server, the way GitHub is.
struct PlatformLoginsSection: View {
    let server: Server
    /// The parent shows the token sheet (a sheet on a list section inside a sheet doesn't present reliably).
    let connect: (PlatformLogins.Platform) -> Void
    /// Changes when the sheet closed, to read the state again.
    let refresh: Int
    @State private var connected: Set<PlatformLogins.Platform>?
    @State private var removing: PlatformLogins.Platform?

    var body: some View {
        Section {
            ForEach(PlatformLogins.Platform.allCases) { p in
                HStack {
                    Text(p.displayName)
                    Spacer()
                    if let connected {
                        if connected.contains(p) {
                            Button("Remove", role: .destructive) { removing = p }.buttonStyle(.borderless).font(.subheadline)
                        } else {
                            Button("Connect") { connect(p) }.buttonStyle(.borderless).font(.subheadline)
                                .accessibilityIdentifier("platform.connect.\(p.rawValue)")
                        }
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("platform.\(p.rawValue)")
            }
        } header: { Text("Other platforms") } footer: {
            Text("Git push and pull to GitLab, docker login for Docker Hub, and VERCEL_TOKEN / CLOUDFLARE_API_TOKEN for their CLIs and the agents. Each token is checked first and then kept in private files on this server.")
        }
        .task(id: refresh) { await load() }
        .confirmationDialog("Remove \(removing?.displayName ?? "") from this server?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("Remove", role: .destructive) { if let p = removing { Task { await remove(p) } } }
        }
    }

    private func load() async {
        #if DEBUG
        if ProcessInfo.processInfo.environment["DECKHAND_SEED_PLATFORMS"] == "1" { if connected == nil { connected = [.gitlab] }; return }
        #endif
        guard let conn = try? await Connections.shared.connection(for: server),
              let r = try? await conn.run(PlatformLogins.statusCommand, timeout: .seconds(20)) else { return }
        connected = PlatformLogins.parseStatus(r.stdout)
    }

    private func remove(_ p: PlatformLogins.Platform) async {
        #if DEBUG
        if ProcessInfo.processInfo.environment["DECKHAND_SEED_PLATFORMS"] == "1" { connected?.remove(p); return }
        #endif
        if let conn = try? await Connections.shared.connection(for: server) { _ = try? await conn.run(PlatformLogins.removeCommand(p), timeout: .seconds(30)) }
        await load()
    }
}

struct PlatformTokenSheet: View {
    let server: Server
    let platform: PlatformLogins.Platform
    let done: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var token = ""
    @State private var user = ""
    @State private var working = false
    @State private var error: String?

    private var ready: Bool {
        PlatformLogins.validToken(token.trimmingCharacters(in: .whitespaces)) && (!platform.needsUser || PlatformLogins.validUser(user.trimmingCharacters(in: .whitespaces).lowercased()))
    }

    var body: some View {
        NavigationStack {
            Form {
                if let error { ProblemView(message: error, compact: true) }
                Section {
                    if platform.needsUser {
                        TextField("Docker Hub user name", text: $user).textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    SecureField("Token", text: $token).accessibilityIdentifier("platform.token")
                    Link("Create a token at \(platform.displayName)", destination: platform.tokenPage)
                } footer: {
                    switch platform {
                    case .gitlab: Text("A personal access token with read_repository and write_repository (add api for glab).")
                    case .dockerHub: Text("A personal access token with Read & Write; it is used instead of your password.")
                    case .vercel: Text("An account token; the Vercel CLI and the agents use it as VERCEL_TOKEN.")
                    case .cloudflare: Text("An API token with the permissions your projects need (e.g. Workers and Pages: Edit); used as CLOUDFLARE_API_TOKEN.")
                    }
                }
            }
            .navigationTitle(platform.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button { Task { await save() } } label: { if working { ProgressView() } else { Text("Connect") } }
                        .disabled(!ready || working)
                        .accessibilityIdentifier("platform.save")
                }
            }
        }
    }

    private func save() async {
        working = true
        defer { working = false }
        let t = token.trimmingCharacters(in: .whitespaces), u = user.trimmingCharacters(in: .whitespaces).lowercased()
        #if DEBUG
        if ProcessInfo.processInfo.environment["DECKHAND_SEED_PLATFORMS"] == "1" { done(); dismiss(); return }
        #endif
        do {
            // Checked from the phone first, so a wrong token never lands on the server.
            let (data, response) = try await URLSession.shared.data(for: PlatformLogins.checkRequest(platform, token: t, user: u))
            guard PlatformLogins.checkAnswer(platform, status: (response as? HTTPURLResponse)?.statusCode ?? 0, data: data) != nil else {
                error = String(localized: "\(platform.displayName) didn't accept the token."); return
            }
            guard let cmd = PlatformLogins.saveCommand(platform, user: u) else { return }
            let conn = try await Connections.shared.connection(for: server)
            let channel = try await conn.openChannel(cmd)
            defer { channel.close() }
            try await channel.send(t)
            var out = ""
            for try await line in channel.lines { out += line + "\n" }
            if let failed = out.components(separatedBy: "\n").first(where: { $0.hasPrefix("@@failed") }) {
                error = String(failed.dropFirst(9)); return
            }
            guard out.contains("@@ok") else { error = String(localized: "The server didn't confirm. Try again."); return }
            done(); dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

