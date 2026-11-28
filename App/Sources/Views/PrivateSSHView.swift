import DeckhandCore
import DeckhandSSH
import SwiftUI

/// SSH only through Tailscale: install and sign in on the server, prove this device reaches it over the tailnet,
/// switch Deckhand to the private address, and only then close SSH to the internet (guarded: it reopens by itself
/// unless Deckhand confirms over Tailscale).
struct PrivateSSHView: View {
    let server: Server
    private var connections: Connections { .shared }
    @Environment(\.openURL) private var openURL
    @State private var root = RootRunner()
    @State private var status: PrivateSSH.Status?
    @State private var inspection: SSHPort.Inspection?
    @State private var loginURL: URL?
    @State private var busy: String?
    @State private var message: String?
    @State private var problem: String?
    @State private var confirmClose = false
    @State private var confirmReopen = false

    static let tailscaleApp = URL(string: "https://apps.apple.com/app/tailscale/id1470499037")!

    private var onTailnet: Bool { status?.ipv4 != nil && server.host == status?.ipv4 }
    private var closed: Bool { inspection.map(PrivateSSH.publicClosed) ?? false }

    var body: some View {
        List {
            if let problem { ProblemView(message: problem, compact: true) }
            if let message { Label(message, systemImage: "checkmark.shield.fill").foregroundStyle(.green) }
            if let status {
                Section {
                    LabeledContent("Tailscale", value: stateText(status))
                    if let ip = status.ipv4 { LabeledContent("Address") { Text(ip).font(.body.monospaced()).textSelection(.enabled) } }
                    if let name = status.dnsName { LabeledContent("Name") { Text(name).font(.caption.monospaced()).textSelection(.enabled) } }
                    if let inspection {
                        LabeledContent("SSH from the internet", value: closed ? String(localized: "Closed") : inspection.firewall == .none ? String(localized: "Reachable (no firewall)") : String(localized: "Reachable"))
                    }
                } header: { Text("This server") }
                steps(status)
            } else if problem == nil {
                HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
            }
            if let busy {
                Section { HStack(spacing: 10) { ProgressView().controlSize(.small); Text(busy) } }
            }
        }
        .navigationTitle("Private SSH")
        .navigationBarTitleDisplayMode(.inline)
        .task { await refresh() }
        .refreshable { await refresh() }
        .sudoPassword(root, server: server)
        .interactiveDismissDisabled(busy != nil)
        .confirmationDialog("Close SSH to the internet?", isPresented: $confirmClose, titleVisibility: .visible) {
            Button("Close it", role: .destructive) { Task { await closePublic() } }
        } message: {
            Text("Afterwards only devices in your tailnet can log in. If Deckhand can't confirm over Tailscale, the server opens SSH again by itself within 5 minutes.")
        }
        .confirmationDialog("Open SSH to the internet again?", isPresented: $confirmReopen, titleVisibility: .visible) {
            Button("Open it") { Task { await reopenPublic() } }
        }
    }

    @ViewBuilder private func steps(_ s: PrivateSSH.Status) -> some View {
        if !s.installed {
            Section {
                Button { Task { await install() } } label: { Label("Install Tailscale", systemImage: "arrow.down.circle") }
                    .disabled(busy != nil)
                    .accessibilityIdentifier("private.install")
            } footer: { Text("Installs Tailscale with its official installer. Free for personal use; you sign in with your own account.") }
        } else if !s.running {
            Section {
                Button { Task { await signIn() } } label: { Label("Sign in to Tailscale", systemImage: "person.badge.key") }
                    .disabled(busy != nil)
                    .accessibilityIdentifier("private.signIn")
                if let loginURL { Link("Open the sign-in page again", destination: loginURL) }
            } footer: { Text("Opens Tailscale's sign-in page. Use the same account as on this device.") }
        } else if !onTailnet {
            Section {
                Link(destination: Self.tailscaleApp) { Label("Get Tailscale for this device", systemImage: "arrow.up.forward.app") }
                Button { Task { await useTailnet() } } label: { Label("Connect through Tailscale", systemImage: "point.3.connected.trianglepath.dotted") }
                    .disabled(busy != nil)
                    .accessibilityIdentifier("private.use")
            } header: { Text("This device") } footer: {
                Text("Turn Tailscale on on this device with the same account, then connect. Deckhand logs in at \(s.ipv4 ?? "") and keeps that address for this server.")
            }
        } else if let inspection {
            Section {
                if closed {
                    Label("SSH only answers on Tailscale.", systemImage: "lock.shield.fill").foregroundStyle(.green)
                    Button("Open SSH to the internet again") { confirmReopen = true }.disabled(busy != nil)
                } else if let why = PrivateSSH.problem(inspection) {
                    Text(String(localized: String.LocalizationValue(why))).foregroundStyle(.orange)
                } else {
                    Button(role: .destructive) { confirmClose = true } label: { Label("Close SSH to the internet", systemImage: "lock") }
                        .disabled(busy != nil)
                        .accessibilityIdentifier("private.close")
                }
            } footer: {
                Text("Port scanners and password guessers can't reach SSH anymore. If Tailscale stops on the server, you get back in through your hosting provider's console. A firewall at your provider is separate; you can close port \(inspection.ports.map(String.init).joined(separator: ", ")) there too.")
            }
        }
    }

    private func stateText(_ s: PrivateSSH.Status) -> String {
        if !s.installed { return String(localized: "Not installed") }
        if s.running { return String(localized: "Running") }
        return s.state == "NeedsLogin" ? String(localized: "Needs sign-in") : (s.state.isEmpty ? String(localized: "Stopped") : s.state)
    }

    private func refresh() async {
        await refreshStatus()
        guard problem == nil, status != nil else { return }
        #if DEBUG
        if ProcessInfo.processInfo.environment["DECKHAND_SEED_PRIVATE_SSH"] != nil { return }
        #endif
        if await root.run(SSHPort.inspectScript, on: server) { inspection = SSHPort.parse(root.lines.joined(separator: "\n")) }
    }

    /// Tailscale's state on the server (no root needed).
    private func refreshStatus() async {
        do {
            #if DEBUG
            if let seed = ProcessInfo.processInfo.environment["DECKHAND_SEED_PRIVATE_SSH"] {
                status = PrivateSSH.parseStatus(seed)
                inspection = PrivateSSH.demoInspection
                return
            }
            #endif
            let conn = try await connections.connection(for: server)
            let r = try await conn.run(PrivateSSH.statusScript, timeout: .seconds(20))
            status = PrivateSSH.parseStatus(r.stdout)
            problem = nil
        } catch { problem = error.localizedDescription }
    }

    private func install() async {
        busy = String(localized: "Installing Tailscale…"); problem = nil
        defer { busy = nil }
        guard await root.run(PrivateSSH.installScript, on: server), root.lines.contains("@@installed") else {
            problem = String(localized: "Tailscale couldn't be installed (\(root.failedStep ?? root.lines.last ?? "error")).")
            return
        }
        await refresh()
    }

    private func signIn() async {
        busy = String(localized: "Waiting for the sign-in…"); problem = nil
        defer { busy = nil }
        guard await root.run(PrivateSSH.loginScript, on: server) else { problem = root.failedStep ?? "error"; return }
        switch PrivateSSH.parseLogin(root.lines.joined(separator: "\n")) {
        case .url(let u): loginURL = u; openURL(u)
        case .alreadyRunning: break
        case .failed(let why): problem = why; return
        }
        // The server joins as soon as the sign-in finishes in the browser.
        for _ in 0..<200 {
            await refreshStatus()
            if status?.running == true { await refresh(); return }
            try? await Task.sleep(for: .seconds(3))
        }
        problem = String(localized: "The sign-in didn't finish. Open the page again and try once more.")
    }

    private func useTailnet() async {
        guard let ip = status?.ipv4 else { return }
        busy = String(localized: "Logging in at \(ip)…"); problem = nil
        defer { busy = nil }
        do {
            let conn = try await connections.testLogin(server, port: server.port, host: ip)
            await connections.adopt(conn, for: server, port: server.port, host: ip)
            message = String(localized: "Deckhand now reaches \(server.displayName) through Tailscale.")
            await refresh()
        } catch {
            problem = String(localized: "This device can't reach \(ip): \(error.localizedDescription) Is Tailscale on and signed in to the same account?")
        }
    }

    private func closePublic() async {
        guard let inspection, let change = PrivateSSH.closePublic(inspection: inspection), let ip = status?.ipv4 else { return }
        busy = String(localized: "Closing SSH to the internet…"); problem = nil; message = nil
        defer { busy = nil }
        let id = ConfigChange.makeID(title: change.title)
        guard await root.run(change.script(id: id), on: server) else {
            problem = String(localized: "The firewall couldn't be changed (\(root.failedStep ?? "error")). Its previous rules were put back.")
            return
        }
        // Prove a fresh login over Tailscale, then keep the change.
        do {
            let again = try await connections.testLogin(server, port: server.port, host: ip)
            guard await root.run(ConfigChange.confirmScript(id: id), on: server, connection: again) else { throw CLIError("confirm") }
            await connections.adopt(again, for: server, port: server.port, host: ip)
            message = String(localized: "SSH only answers on Tailscale now.")
        } catch {
            problem = String(localized: "The login over Tailscale after the change failed, so the server opens SSH again by itself within 5 minutes.")
        }
        await refresh()
    }

    private func reopenPublic() async {
        guard let inspection, let change = PrivateSSH.reopenPublic(inspection: inspection) else { return }
        busy = String(localized: "Opening SSH to the internet…"); problem = nil; message = nil
        defer { busy = nil }
        if await root.run(change.script(id: ConfigChange.makeID(title: change.title)), on: server) {
            message = String(localized: "SSH answers on the internet again. Deckhand keeps using Tailscale.")
        } else {
            problem = String(localized: "The firewall couldn't be changed (\(root.failedStep ?? "error")).")
        }
        await refresh()
    }
}
