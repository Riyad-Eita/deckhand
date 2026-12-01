import DeckhandCore
import SwiftData
import SwiftUI

/// What's on the server: Codex / Claude Code versions and logins, with install, update and login actions.
struct ServerToolsView: View {
    let server: Server
    /// Runs an interactive command in the server's terminal (used for logins).
    let runInTerminal: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    private var connections: Connections { .shared }
    @State private var inventory: ServerInventory?
    @State private var error: String?
    @State private var busy: ServerCLI?
    @State private var installLog: String?
    @State private var signingIn: ServerCLI?
    @State private var githubSignIn = false
    @State private var githubClosed = 0
    @State private var connectingPlatform: PlatformLogins.Platform?
    @State private var platformsChanged = 0

    var body: some View {
        NavigationStack {
            List {
                if let inventory {
                    Section {
                        ForEach(ServerCLI.displayOrder) { cli in
                            cliRow(cli, state: inventory.state(for: cli))
                        }
                    } header: {
                        Text("Coding agents")
                    } footer: {
                        Text("They run on the server with your own Claude or ChatGPT subscription, Antigravity CLI with your Google account, Gemini CLI with a Gemini API key, or OpenCode and Aider with your provider keys. Updates install into your home folder, no root needed.")
                    }
                    PlanUsageSection(server: server)
                    GitHubSection(server: server, showSignIn: { githubSignIn = true }, signInClosed: githubClosed)
                    PlatformLoginsSection(server: server, connect: { connectingPlatform = $0 }, refresh: platformsChanged)
                    ConnectionSyncSection(server: server)
                    Section("Server") {
                        LabeledContent("System", value: inventory.os ?? "Unknown")
                        LabeledContent("Node.js", value: inventory.node ?? "Not installed")
                        LabeledContent("tmux", value: inventory.tmux ?? "Not installed")
                    }
                    if let installLog {
                        Section("Last install") {
                            Text(installLog).font(Theme.monoSmall).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                } else if let error {
                    VStack(spacing: 14) { Text("Could not read the server").font(.title3.weight(.semibold)); ProblemView(message: error) }.frame(maxWidth: .infinity).padding(.vertical, 30)
                } else {
                    HStack { Spacer(); ProgressView("Checking the server…"); Spacer() }
                        .listRowBackground(Color.clear)
                }
            }
            .navigationTitle("Server Tools")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .topBarLeading) {
                    Button { Task { await refresh() } } label: { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel("Refresh")
                        .disabled(busy != nil)
                }
            }
            .task { await refresh() }
            .appSheet(isPresented: $githubSignIn, onDismiss: { githubClosed += 1 }) { GitHubLoginSheet(server: server) }
            .appSheet(item: $connectingPlatform, onDismiss: { platformsChanged += 1 }) { p in
                PlatformTokenSheet(server: server, platform: p) { platformsChanged += 1 }
            }
            .appSheet(item: $signingIn) { cli in
                CLILoginView(server: server, cli: cli) { _ in Task { await refresh() } }
            }
        }
        .hostKeyPrompt(inSheet: true)
    }

    @ViewBuilder private func cliRow(_ cli: ServerCLI, state: ServerInventory.CLIState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                BrandIcon(brand: cli.brand, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(cli.displayName).font(.headline)
                    Text(statusText(state, cli: cli)).font(.subheadline).foregroundStyle(statusColor(state))
                }
                Spacer()
                if busy == cli { ProgressView() }
            }
            HStack(spacing: 10) {
                Button(state.isInstalled ? "Update" : "Install") { Task { await install(cli) } }
                    .buttonStyle(.bordered)
                if state.isInstalled {
                    if state.loggedIn {
                        Button("Switch Account") { logIn(cli) }.buttonStyle(.bordered)
                    } else {
                        Button("Log In") { logIn(cli) }.buttonStyle(.borderedProminent)
                    }
                }
            }
            .controlSize(.small)
            .disabled(busy != nil)
        }
        .padding(.vertical, 4)
    }

    private func logIn(_ cli: ServerCLI) {
        guard cli == .gemini || cli == .opencode || cli == .antigravity || cli == .aider else { signingIn = cli; return }
        // Gemini CLI and OpenCode ask how to sign in (which account or provider) in their own screens: run them in the terminal.
        dismiss()
        runInTerminal(cli.loginCommand)
    }

    private func statusText(_ s: ServerInventory.CLIState, cli: ServerCLI) -> String {
        guard let version = s.version else { return "Not installed" }
        // Antigravity CLI can't be asked whether it's signed in; the first task says so if it isn't.
        if cli == .antigravity { return String(localized: "\(version) · sign-in is checked on the first task") }
        if s.loggedIn { return "\(version) · signed in" + (s.account.map { " (\($0))" } ?? "") }
        return "\(version) · not signed in"
    }

    private func statusColor(_ s: ServerInventory.CLIState) -> Color {
        !s.isInstalled ? .secondary : s.loggedIn ? .green : .orange
    }

    private func refresh() async {
        error = nil
        do {
            let conn = try await connections.connection(for: server)
            let r = try await conn.run(ServerInventory.probeCommand, timeout: .seconds(60))
            inventory = ServerInventory.parse(r.stdout)
            if let inventory { AgentStatus.shared.update(server, from: inventory) }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func install(_ cli: ServerCLI) async {
        busy = cli
        defer { busy = nil }
        do {
            let conn = try await connections.connection(for: server)
            let r = try await conn.run(cli.installCommand, timeout: .seconds(900))
            let tail = (r.stdout + r.stderr).split(separator: "\n").suffix(6).joined(separator: "\n")
            installLog = r.exitCode == 0 ? "\(cli.displayName) is up to date.\n\(tail)" : "Install failed (exit \(r.exitCode)).\n\(tail)"
            await refresh()
        } catch {
            installLog = error.localizedDescription
        }
    }
}

/// Copies the app's MCP connections into the server's Claude Code and Codex.
private struct ConnectionSyncSection: View {
    let server: Server
    @Query(sort: \ConnectionRecord.createdAt) private var connections: [ConnectionRecord]
    @State private var syncing = false
    @State private var results: [String: [ServerCLI: Bool]]?
    @State private var error: String?

    var body: some View {
        Section {
            if connections.isEmpty {
                NavigationLink("Add connections") { ConnectionsView() }
            } else {
                Button {
                    Task { await sync() }
                } label: {
                    HStack {
                        Label("Sync \(connections.filter(\.enabled).count) connections", systemImage: "arrow.triangle.2.circlepath")
                        Spacer()
                        if syncing { ProgressView() }
                    }
                }
                .disabled(syncing)
                if let results {
                    ForEach(results.keys.sorted(), id: \.self) { name in
                        HStack {
                            Text(name).font(Theme.mono)
                            Spacer()
                            ForEach(ServerCLI.allCases) { cli in
                                if let ok = results[name]?[cli] {
                                    Label(cli.displayName, systemImage: ok ? "checkmark.circle" : "xmark.circle")
                                        .font(.caption)
                                        .foregroundStyle(ok ? .green : .red)
                                }
                            }
                        }
                    }
                }
                if let error { ProblemView(message: error, compact: true) }
            }
        } header: {
            Text("Connections")
        } footer: {
            Text("Makes Codex and Claude Code on this server use the same MCP servers as the app. Tokens are stored in a private file in your home folder.")
        }
    }

    private func sync() async {
        syncing = true
        error = nil
        defer { syncing = false }
        do {
            let conn = try await Connections.shared.connection(for: server)
            let enabled = await MCPAuth.resolved(connections.filter(\.enabled))
            results = try await ConnectionSync.sync(enabled, on: conn)
            if enabled.isEmpty { results = [:] }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// How much of the plans is left, as the CLIs report it.
private struct PlanUsageSection: View {
    let server: Server
    @State private var store = PlanUsageStore.shared

    var body: some View {
        Section {
            ForEach(ServerCLI.displayOrder.filter(\.reportsPlanUsage)) { cli in
                let u = store.usage(cli, on: server)
                VStack(alignment: .leading, spacing: 6) {
                    Text(cli.displayName).font(.subheadline.weight(.semibold))
                    if let u, !u.windows.isEmpty {
                        ForEach(u.windows, id: \.minutes) { w in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(w.name).font(.caption)
                                    Spacer()
                                    Text("\(Int(w.usedPercent.rounded())) %").font(.caption.monospacedDigit().weight(.medium))
                                        .foregroundStyle(w.usedPercent >= 80 ? .orange : .secondary)
                                }
                                ProgressView(value: min(1, w.usedPercent / 100)).tint(w.usedPercent >= 80 ? .orange : Theme.accent)
                                if let r = w.resetsAt {
                                    Text("Resets \(r.formatted(date: w.minutes > 1440 ? .abbreviated : .omitted, time: .shortened))")
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("usage.\(cli.rawValue).\(w.minutes)")
                        }
                    } else if let u, let reset = u.limitResets {
                        Label(String(localized: "Limit reached — resets \(reset.formatted(date: .omitted, time: .shortened))"), systemImage: "hourglass")
                            .font(.caption).foregroundStyle(.orange)
                    } else {
                        Text(cli == .claudeCode
                             ? String(localized: "Claude Code reports its usage only when a limit is reached.")
                             : String(localized: "Shows after the first Codex task on this server."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("Plan usage")
        } footer: {
            Text("Big tasks can wait for the reset: in a task, tap Start after the reset when the limit is close.")
        }
        .task { await store.refresh(server, maxAge: 0) }
    }
}
