import DeckhandCore
import SwiftData
import SwiftUI

/// The Tailscale key the user connected, in the Keychain.
enum TailscaleAccount {
    private static let account = "tailscale.credential"

    static var credential: Tailscale.Credential? {
        guard let raw = Keychain.get(account) else { return nil }
        return try? JSONDecoder().decode(Tailscale.Credential.self, from: Data(raw.utf8))
    }

    static func save(_ c: Tailscale.Credential?) {
        Keychain.set(c.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) }, for: account)
    }

    static func client() -> Tailscale.Client? {
        #if DEBUG
        if ProcessInfo.processInfo.environment["DECKHAND_SEED_TAILSCALE"] == "1" {
            return Tailscale.Client(.token("tskey-api-seed-0000000000")) { _ in (Data(TailscaleDemo.devices.utf8), 200) }
        }
        #endif
        return credential.map { Tailscale.Client($0, send: CloudClient.urlSession) }
    }
}

/// New server → Pick from Tailscale: the machines in the tailnet; one tap fills in the address and name.
struct TailscaleDevicesView: View {
    let onPick: (Tailscale.Device) -> Void

    @Environment(\.dismiss) private var dismiss
    @Query private var saved: [Server]
    @State private var client = TailscaleAccount.client()
    @State private var devices: [Tailscale.Device]?
    @State private var error: String?
    @State private var useOAuth = false
    @State private var token = ""
    @State private var clientID = ""
    @State private var secret = ""
    @State private var loading = false

    var body: some View {
        NavigationStack {
            List {
                if let error { ProblemView(message: error, compact: true) }
                if client != nil { deviceList } else { connectForm }
            }
            .navigationTitle("Tailscale")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .refreshable { await load() }
            .task { await load() }
        }
    }

    @ViewBuilder private var deviceList: some View {
        if devices != nil {
            Section {
                if servers.isEmpty { Text("No computers in this tailnet yet.").foregroundStyle(.secondary) }
                ForEach(servers) { row($0) }
            } footer: {
                Text("Tap a machine to use its MagicDNS name. It needs an SSH server (or Tailscale SSH) and your user on it.")
            }
            if !others.isEmpty {
                Section("Phones and tablets") { ForEach(others) { row($0) } }
            }
            Section {
                Button("Disconnect Tailscale", role: .destructive) {
                    TailscaleAccount.save(nil); client = nil; devices = nil; error = nil
                }
            }
        } else if error == nil {
            HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
        }
    }

    private var servers: [Tailscale.Device] { (devices ?? []).filter(\.isServerLike) }
    private var others: [Tailscale.Device] { (devices ?? []).filter { !$0.isServerLike } }

    private func row(_ d: Tailscale.Device) -> some View {
        let added = saved.contains { d.matches(host: $0.host) }
        return Button { onPick(d); dismiss() } label: {
            HStack(spacing: 12) {
                Image(systemName: d.symbol).frame(width: 28).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(d.suggestedName).foregroundStyle(.primary)
                    Text(d.host).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if added {
                    Text("Added").font(.caption).foregroundStyle(.secondary)
                } else if let online = d.online {
                    Circle().fill(online ? Color.green : Color.secondary.opacity(0.4)).frame(width: 8, height: 8)
                        .accessibilityLabel(online ? Text("Online") : Text("Offline"))
                }
            }
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .disabled(added)
        .accessibilityIdentifier("tailscale.device.\(d.suggestedName)")
    }

    @ViewBuilder private var connectForm: some View {
        Section {
            Picker("Sign in with", selection: $useOAuth) {
                Text("API access token").tag(false)
                Text("OAuth client").tag(true)
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            if useOAuth {
                TextField("Client ID", text: $clientID)
                SecureField("Client secret", text: $secret)
            } else {
                SecureField("tskey-api-…", text: $token).accessibilityIdentifier("tailscale.token")
            }
            Button {
                Task { await connect() }
            } label: {
                if loading { ProgressView() } else { Text("Connect") }
            }
            .disabled(loading || !entered.looksValid)
            if useOAuth {
                Link("Create an OAuth client at Tailscale", destination: Tailscale.oauthPage)
            } else {
                Link("Create an access token at Tailscale", destination: Tailscale.keysPage)
            }
        } footer: {
            if useOAuth {
                Text("An OAuth client with the devices:core:read scope doesn't expire. Deckhand only reads the device list. The secret stays in this device's Keychain and only goes to Tailscale.")
            } else {
                Text("Admin console → Settings → Keys → Generate access token. Tokens expire after at most 90 days. Deckhand only reads the device list. The token stays in this device's Keychain and only goes to Tailscale.")
            }
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
    }

    private var entered: Tailscale.Credential {
        let t = { (s: String) in s.trimmingCharacters(in: .whitespacesAndNewlines) }
        return useOAuth ? .oauth(clientID: t(clientID), secret: t(secret)) : .token(t(token))
    }

    private func connect() async {
        loading = true
        defer { loading = false }
        let c = entered
        let candidate = Tailscale.Client(c, send: CloudClient.urlSession)
        do {
            devices = try await candidate.devices()
            TailscaleAccount.save(c)   // kept only once Tailscale accepted it
            client = candidate
            error = nil
            token = ""; secret = ""
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func load() async {
        guard let client else { return }
        do {
            devices = try await client.devices()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

#if DEBUG
/// DECKHAND_SEED_TAILSCALE=1: a tailnet with three computers and a phone, for UI tests and screenshots (no network).
enum TailscaleDemo {
    static let devices = """
    {"devices":[
     {"nodeId":"n1","name":"web-1.tail1234.ts.net","hostname":"web-1","os":"linux","addresses":["100.101.102.103"],"connectedToControl":true,"authorized":true},
     {"nodeId":"n2","name":"db.tail1234.ts.net","hostname":"db","os":"linux","addresses":["100.101.102.104"],"connectedToControl":true,"authorized":true},
     {"nodeId":"n3","name":"build-mac.tail1234.ts.net","hostname":"build-mac","os":"macOS","addresses":["100.101.102.105"],"connectedToControl":false,"authorized":true},
     {"nodeId":"n4","name":"phone.tail1234.ts.net","hostname":"phone","os":"iOS","addresses":["100.101.102.106"],"connectedToControl":true,"authorized":true}
    ]}
    """
}
#endif
