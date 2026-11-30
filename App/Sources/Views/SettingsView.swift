import DeckhandCore
import SwiftData
import SwiftUI

/// Menus at normal text sizes; a separate list at accessibility sizes, where a value beside its label gets cut off.
struct AdaptivePickerStyle: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize
    func body(content: Content) -> some View {
        if typeSize.isAccessibilitySize { content.pickerStyle(.navigationLink) } else { content.pickerStyle(.menu) }
    }
}

struct SettingsView: View {
    private var settings: AppSettings { .shared }
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            Form {
                Section {
                    Picker(selection: $settings.providerKind) {
                        ForEach(ProviderKind.allCases) { kind in
                            Label {
                                Text(LocalizedStringKey(kind.displayName))
                            } icon: {
                                if let brand = Brand.forProvider(kind) {
                                    Image(brand.asset).renderingMode(.template)
                                } else {
                                    Image(systemName: "server.rack")
                                }
                            }
                            .tag(kind)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            BrandIcon(brand: Brand.forProvider(settings.providerKind), fallback: "server.rack", size: 26)
                            Text("Provider")
                        }
                    }
                    .modifier(AdaptivePickerStyle())
                    SecureField(settings.providerKind == .custom ? "API key (optional)" : "API key", text: $settings.apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(Theme.mono)
                    if !modelChoices.isEmpty {
                        Picker("Model", selection: $settings.model) {
                            ForEach(modelChoices, id: \.id) { m in
                                if m.recommended { Label(m.id, systemImage: "star.fill").tag(m.id) } else { Text(m.id).tag(m.id) }
                            }
                        }
                        .modifier(AdaptivePickerStyle())
                        .accessibilityIdentifier("settings.model")
                    }
                    TextField("Model id", text: $settings.model, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(Theme.mono)
                } header: {
                    Text("Model")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(keyHint)
                        if settings.liveModels[settings.providerKind] != nil {
                            Text("Models come from your provider's current list; ★ marks the recommended ones.")
                        } else if let e = settings.modelListError[settings.providerKind] {
                            Text("Couldn't load the model list: \(e)")
                        }
                    }
                }
                .task(id: "\(settings.providerKind.rawValue)|\(settings.apiKey.count)|\(settings.baseURL)") {
                    try? await Task.sleep(for: .milliseconds(700))   // typing a key: ask once it's in
                    if !Task.isCancelled { await settings.refreshModels(settings.providerKind) }
                }

                SpendLimitsSection()

                PlanChatSection()

                if settings.providerKind == .custom || settings.providerKind == .openRouter {
                    Section("Endpoint") {
                        if let url = URL(string: settings.baseURL), ServerModelURL.parse(url) != nil {
                            Label(String(localized: "On \(ServerTunnels.serverName(for: url) ?? String(localized: "a removed server")), through SSH"),
                                  systemImage: "server.rack")
                                .accessibilityIdentifier("settings.serverModel")
                            Button("Use another address") { settings.baseURL = ProviderKind.custom.defaultBaseURL.absoluteString }
                        } else {
                            TextField("Base URL", text: $settings.baseURL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.URL)
                                .font(Theme.mono)
                        }
                    }
                    if settings.providerKind == .custom { LocalModelsSection() }
                }

                AppLockSection()

                Section {
                    Picker("Effort", selection: $settings.effort) {
                        Text("Low").tag("low")
                        Text("Medium").tag("medium")
                        Text("High").tag("high")
                        Text("Max").tag("max")
                    }
                    Picker("Approvals", selection: $settings.approvalPolicy) {
                        ForEach(ApprovalPolicy.allCases) { Text(LocalizedStringKey($0.title)).tag($0) }
                    }
                    Toggle("Hide Secrets", isOn: $settings.hideSecrets)
                        .accessibilityIdentifier("settings.hideSecrets")
                    Toggle("Web research", isOn: $settings.webResearch)
                        .accessibilityIdentifier("settings.webResearch")
                } header: {
                    Text("Agent")
                } footer: {
                    Text("“Ask before changes” lets the agent read files and list folders on its own and waits for you before it runs commands or edits files. “Hide Secrets” masks tokens, keys and passwords in the chat (tap to show) and replaces them before command output goes to your model. “Web research” lets the agent search and read the web — with Claude through Anthropic's web tools (searches are billed to your key), with other models by fetching pages through your server — and shows the sources it used.")
                }

                Section {
                    Picker("Access", selection: $settings.cliAccess) {
                        ForEach(CLIAccess.allCases) { Text(LocalizedStringKey($0.title)).tag($0) }
                    }
                    CLIDefaultsSection()
                } header: {
                    Text("Codex & Claude Code on the server")
                } footer: {
                    Text("Server runs can't stop to ask you. “Full access” runs any command, with sudo if you enter your sudo password once (kept in memory, deleted on the server when the task ends); your house rules still block what they forbid. “Edit files” only changes files in the task's folder and can't run most commands. Model and effort can also be changed per task in the chat header; “Server setting” uses the CLI's own config.")
                }

                Section {
                    NavigationLink {
                        ConnectionsView()
                    } label: {
                        HStack(spacing: 10) {
                            BrandIcon(brand: .mcp, size: 26)
                            Text("Connections")
                        }
                    }
                } footer: {
                    Text("MCP servers like GitHub, documentation or your own tools — for every agent.")
                }

                Section {
                    Toggle("Keep terminal sessions", isOn: $settings.keepTerminalSessions)
                } header: {
                    Text("Terminal")
                } footer: {
                    Text("Opens the terminal inside tmux or screen on the server, so your session keeps running when the connection drops and you can pick up where you left off.")
                }

                Section {
                    Toggle("Sync servers with iCloud", isOn: $settings.syncServers)
                        .accessibilityIdentifier("settings.syncServers")
                    if settings.syncServers {
                        Toggle("Also passwords and keys (iCloud Keychain)", isOn: $settings.syncKeys)
                            .disabled(KeyProtection.shared.enabled)
                            .accessibilityIdentifier("settings.syncKeys")
                    }
                    if DeviceKeys.secureEnclaveAvailable {
                        Toggle("New keys in the Secure Enclave", isOn: $settings.secureEnclaveKeys)
                            .disabled(settings.syncServers && settings.syncKeys)
                            .accessibilityIdentifier("settings.secureEnclave")
                    }
                } header: {
                    Text("Your devices")
                } footer: {
                    if settings.syncServers && KeyProtection.shared.enabled {
                        Text("Keys protected with \(Device.biometry) stay on this device by design — turn that off to sync them through iCloud Keychain.")
                    } else if settings.syncServers && settings.syncKeys {
                        Text("Passwords and keys travel end-to-end encrypted through iCloud Keychain; Apple can't read them. API keys for models stay on this device.")
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Your server list on your iPhone, iPad and Mac — names, addresses and users only. Passwords and keys stay on each device; a server that arrives from another device asks you to sign in once.")
                            if DeviceKeys.secureEnclaveAvailable && settings.secureEnclaveKeys {
                                Text("New keys are made in the Secure Enclave: they can't be copied off this \(Device.name), not even from a backup.")
                            }
                        }
                    }
                }

                VoiceSettingsSection()
                NotificationSettingsSection()

                Section {
                    NavigationLink { KeysView() } label: {
                        RowLabel(title: String(localized: "SSH keys"), subtitle: String(localized: "Rotate keys, remove lost devices")) {
                            Image(systemName: "key").foregroundStyle(Theme.accent).frame(width: 26)
                        }
                    }
                    .accessibilityIdentifier("settings.keys")
                    NavigationLink { AppBackupView() } label: {
                        RowLabel(title: String(localized: "Move to a new \(Device.name)"), subtitle: String(localized: "Encrypted backup of servers and settings")) {
                            Image(systemName: "iphone.and.arrow.forward").foregroundStyle(Theme.accent).frame(width: 26)
                        }
                    }
                    .accessibilityIdentifier("settings.appBackup")
                    if FilesAppSharing.isAvailable {
                        NavigationLink { FilesAppView() } label: {
                            RowLabel(title: String(localized: "Files app"), subtitle: String(localized: "Your servers next to iCloud Drive")) {
                                Image(systemName: "folder").foregroundStyle(Theme.accent).frame(width: 26)
                            }
                        }
                        .accessibilityIdentifier("settings.filesApp")
                    }
                    NavigationLink { CrashReportsView() } label: {
                        RowLabel(title: String(localized: "Crash reports"), subtitle: String(localized: "From iOS, kept on this \(Device.name), shared only by you")) {
                            Image(systemName: "stethoscope").foregroundStyle(Theme.accent).frame(width: 26)
                        }
                    }
                    .accessibilityIdentifier("settings.crashReports")
                }

                Section {
                    LabeledContent("Keys", value: "Stored in this \(Device.name)'s Keychain")
                    LabeledContent("Requests", value: "Go straight to your provider")
                    NavigationLink("Open-source licenses") { LicensesView() }
                        .accessibilityIdentifier("settings.licenses")
                    Link("Privacy policy", destination: LegalNoticeView.privacyPolicy)
                    NavigationLink("Legal notice") { LegalNoticeView() }
                        .accessibilityIdentifier("settings.legalNotice")
                } header: {
                    Text("Privacy")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    /// Live from the provider when it answered (recommended ones first, starred), else the built-in suggestions;
    /// a model typed by hand stays in the list.
    private var modelChoices: [(id: String, recommended: Bool)] {
        let list = settings.modelChoices(for: settings.providerKind)
        return list.contains { $0.id == settings.model } || settings.model.isEmpty ? list : list + [(settings.model, false)]
    }

    private var keyHint: String {
        switch settings.providerKind {
        case .anthropic: "Create a key at console.anthropic.com → API Keys."
        case .openAI: "Create a key at platform.openai.com → API keys."
        case .openRouter: "Create a key at openrouter.ai → Keys. One key, many models."
        case .gemini: "Create a key at aistudio.google.com → Get API key."
        case .mistral: "Create a key at console.mistral.ai → API Keys."
        case .custom: "Any OpenAI-compatible server, e.g. Ollama on your own machine."
        }
    }
}

/// Plain chats without an API key: Claude Code or Codex on one of your servers (or your Mac) answers, signed in
/// with your own Claude or ChatGPT plan — the same official CLIs the server tasks use.
/// Spending limits for the own key: per task and per day, with a warning from 80 % on.
private struct SpendLimitsSection: View {
    private var settings: AppSettings { .shared }

    var body: some View {
        @Bindable var settings = settings
        Section {
            limitRow("Per task", value: $settings.taskLimitUSD, id: "settings.limit.task")
            limitRow("Per day", value: $settings.dayLimitUSD, id: "settings.limit.day")
            LabeledContent("Spent today", value: String(format: "$%.2f", settings.spentToday))
                .accessibilityIdentifier("settings.spentToday")
        } header: {
            Text("Spending limits")
        } footer: {
            Text("For your own API key. A task stops before it goes over; from 80 % the chat warns you. Costs use list prices and count only this \(Device.name). Models without a known price count tokens only.")
        }
    }

    private func limitRow(_ title: LocalizedStringKey, value: Binding<Double>, id: String) -> some View {
        let on = Binding(get: { value.wrappedValue > 0 }, set: { value.wrappedValue = $0 ? (id.hasSuffix("task") ? 1 : 5) : 0 })
        return VStack(alignment: .leading) {
            Toggle(title, isOn: on).accessibilityIdentifier(id)
            if value.wrappedValue > 0 {
                Stepper(value: value, in: 0.25...500, step: value.wrappedValue < 5 ? 0.25 : 5) {
                    Text(String(format: "$%.2f", value.wrappedValue)).monospacedDigit()
                }
                .accessibilityIdentifier(id + ".amount")
            }
        }
    }
}

/// Ollama and LM Studio on this network or on your servers: found by their usual ports, picked with one tap.
private struct LocalModelsSection: View {
    private var settings: AppSettings { .shared }
    @Query(sort: \Server.name) private var servers: [Server]
    @State private var found: [LocalModelDiscovery.Found]?
    @State private var scanning = false

    var body: some View {
        Section {
            Button {
                Task { await scan() }
            } label: {
                HStack { Text("Find Ollama and LM Studio"); Spacer(); if scanning { ProgressView() } }
            }
            .disabled(scanning)
            .accessibilityIdentifier("settings.findLocal")
            if let found {
                if found.isEmpty {
                    Text("Nothing answered on ports 11434 (Ollama) or 1234 (LM Studio). LM Studio must allow other devices (Developer → Serve on Local Network); Ollama needs OLLAMA_HOST=0.0.0.0.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(found) { f in FoundModelRow(found: f) }
            }
        } footer: {
            Text("Looks on your Wi-Fi network and at your servers' addresses. For a model on a server without opening its port, use Your own AI model on the server's page instead.")
        }
    }

    private func scan() async {
        scanning = true; defer { scanning = false }
        #if DEBUG
        if let seed = ProcessInfo.processInfo.environment["DECKHAND_SEED_LOCALMODELS"] {
            found = seed.split(separator: "|").compactMap { (item: Substring) -> LocalModelDiscovery.Found? in
                let p: [String] = item.split(separator: ",").map(String.init)
                guard p.count >= 3, let kind = LocalModelDiscovery.Kind(rawValue: p[0]) else { return nil }
                return LocalModelDiscovery.Found(kind: kind, host: p[1], models: Array(p[2...]))
            }
            return
        }
        #endif
        let lan: [String] = LocalModelDiscovery.localIPv4().map { LocalModelDiscovery.subnetHosts(around: $0) } ?? []
        var hosts = lan
        for server in servers where !lan.contains(server.host) { hosts.append(server.host) }
        #if targetEnvironment(macCatalyst)
        hosts.insert("127.0.0.1", at: 0)
        #endif
        found = await LocalModelDiscovery.scan(hosts: hosts)
    }
}

private struct FoundModelRow: View {
    let found: LocalModelDiscovery.Found
    private var settings: AppSettings { .shared }

    var body: some View {
        Button(action: pick) {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("\(found.kind.displayName) on \(found.host)").foregroundStyle(.primary)
                    Spacer()
                    if settings.baseURL == found.baseURL { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                }
                Text(modelsLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .accessibilityIdentifier("settings.local.\(found.host)")
    }

    private var modelsLine: String {
        found.models.prefix(4).joined(separator: ", ") + (found.models.count > 4 ? " …" : "")
    }

    private func pick() {
        settings.baseURL = found.baseURL
        if let m = found.models.first, !found.models.contains(settings.model) { settings.model = m }
    }
}

private struct PlanChatSection: View {
    private var settings: AppSettings { .shared }
    @Query(sort: \Server.name) private var servers: [Server]
    @State private var check: String?
    @State private var checking = false

    var body: some View {
        @Bindable var settings = settings
        Section {
            Picker("Answer with", selection: $settings.planChatCLI) {
                Text("Off").tag("")
                ForEach(ServerCLI.displayOrder) { Text($0.displayName).tag($0.rawValue) }
            }
            .modifier(AdaptivePickerStyle())
            .accessibilityIdentifier("settings.plan.cli")
            if !settings.planChatCLI.isEmpty {
                Picker("On", selection: $settings.planChatServer) {
                    if !servers.contains(where: { $0.id.uuidString == settings.planChatServer }) { Text("Choose…").tag(settings.planChatServer) }
                    ForEach(servers) { Text($0.displayName).tag($0.id.uuidString) }
                }
                .modifier(AdaptivePickerStyle())
                .accessibilityIdentifier("settings.plan.server")
                if let plan = settings.planChat, let server = servers.first(where: { $0.id == plan.server }) {
                    Button {
                        Task { await verify(plan.cli, on: server) }
                    } label: {
                        HStack {
                            Text("Check Sign-In")
                            Spacer()
                            if checking { ProgressView() } else if let check { Text(check).foregroundStyle(.secondary) }
                        }
                    }
                    .accessibilityIdentifier("settings.plan.check")
                }
            }
        } header: {
            Text("Chats with your plan")
        } footer: {
            Text("New chats need no API key: Claude Code or Codex on that server answers with your Claude or ChatGPT plan. Sign in once on the server (Tools → Server Tools → Log In). Anthropic and OpenAI don't allow apps to sign in to your plan directly, so it goes through their own apps on your server or Mac.")
        }
        .onChange(of: settings.planChatCLI) { check = nil }
        .onChange(of: settings.planChatServer) { check = nil }
    }

    private func verify(_ cli: ServerCLI, on server: Server) async {
        checking = true
        defer { checking = false }
        await AgentStatus.shared.refresh(server)
        check = switch AgentStatus.shared.isSignedIn(cli, on: server) {
        case true?: String(localized: "Signed in")
        case false?: String(localized: "Not signed in")
        case nil: String(localized: "Can't reach the server")
        }
    }
}

private struct VoiceSettingsSection: View {
    @State private var voice = VoiceInput.shared
    @State private var confirmDelete = false

    var body: some View {
        @Bindable var settings = AppSettings.shared
        Section {
            Toggle("Live dictation", isOn: $settings.liveDictation)
                .accessibilityIdentifier("settings.liveDictation")
            switch voice.state {
            case .notInstalled:
                Button { voice.install() } label: {
                    Label("Download Whisper (\(VoiceInput.approximateSize))", systemImage: "arrow.down.circle")
                }
            case .downloading(let fraction):
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: fraction) {
                        Text("Downloading Whisper…")
                    } currentValueLabel: {
                        Text(fraction, format: .percent.precision(.fractionLength(0)))
                    }
                    Button("Cancel", role: .cancel) { voice.cancelInstall() }.font(.footnote)
                }
            case .installed:
                LabeledContent("Whisper large-v3", value: "Installed")
                Button("Remove Model", role: .destructive) { confirmDelete = true }
            case .failed(let message):
                ProblemView(message: message, compact: true)
                Button("Try Again") { voice.install() }
            }
        } header: {
            Text("Voice input")
        } footer: {
            Text("Live dictation writes while you speak and stops after a pause, with Apple's speech recognition on this \(Device.name) (the language model downloads once). Without it, or in languages it doesn't know, the optional Whisper model turns a recording into text, also on this \(Device.name).")
        }
        .confirmationDialog("Remove the Whisper model?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { voice.remove() }
        }
    }
}

/// Local notifications always; optional push straight from the server through an ntfy topic.
private struct NotificationSettingsSection: View {
    private var settings: AppSettings { .shared }
    @State private var testResult: String?
    @State private var testing = false

    var body: some View {
        @Bindable var settings = settings
        Section {
            Toggle("Push from the server (ntfy)", isOn: Binding(
                get: { !settings.ntfyTopicURL.isEmpty },
                set: { settings.ntfyTopicURL = $0 ? TaskNotifier.newTopicURL() : "" }))
            if !settings.ntfyTopicURL.isEmpty {
                TextField("Topic URL", text: $settings.ntfyTopicURL)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .font(Theme.monoSmall)
                HStack {
                    Button("Copy topic") { UIPasteboard.general.string = settings.ntfyTopicURL }
                    Spacer()
                    Button {
                        Task {
                            testing = true
                            let ok = await TaskNotifier.testNtfy(settings.ntfyTopicURL)
                            testResult = ok ? String(localized: "Sent — check the ntfy app.") : String(localized: "Couldn't reach the topic.")
                            testing = false
                        }
                    } label: { if testing { ProgressView() } else { Text("Send a test") } }
                }
                .buttonStyle(.borderless)
                if let testResult { Text(testResult).font(.footnote).foregroundStyle(.secondary) }
                Link("Get the ntfy app", destination: URL(string: "https://apps.apple.com/app/ntfy/id1625396347")!)
            }
        } header: {
            Text("Notifications")
        } footer: {
            Text("Deckhand tells you when a task is done or needs your approval. Once the app is closed, iOS only lets it check now and then — with ntfy, your server pushes the moment a task ends. Subscribe to the topic in the ntfy app; only the task's title is sent. You can use your own ntfy server.")
        }
    }
}

/// App lock: on/off (needs one successful Face ID / passcode check) and how long the app may stay in the background.
private struct AppLockSection: View {
    private var settings: AppSettings { .shared }
    @Query private var servers: [Server]
    @State private var method = AppLock.shared.method
    @State private var keysProtected = KeyProtection.shared.enabled
    @State private var switching = false

    var body: some View {
        @Bindable var settings = settings
        Section {
            Toggle(isOn: Binding(get: { settings.appLock }, set: { on in
                if !on { settings.appLock = false; return }
                Task { if await AppLock.shared.confirmEnable() { settings.appLock = true } }
            })) {
                Label(String(localized: "Lock with \(method ?? Device.biometry)"), systemImage: method == "Touch ID" ? "touchid" : "faceid")
            }
            .disabled(method == nil)
            .accessibilityIdentifier("settings.appLock")
            if settings.appLock {
                Picker("Lock after", selection: $settings.lockDelay) {
                    ForEach(AppLockPolicy.delays, id: \.self) { d in
                        Text(label(for: d)).tag(d)
                    }
                }
            }
            Toggle(isOn: Binding(get: { keysProtected }, set: { on in
                switching = true
                Task {
                    let accounts = servers.flatMap { [$0.secretAccount, $0.secretAccount + ".passphrase"] }
                    if await KeyProtection.shared.setEnabled(on, accounts: accounts) { keysProtected = on }
                    switching = false
                }
            })) {
                Label(String(localized: "\(method ?? Device.biometry) for server keys"), systemImage: "key.viewfinder")
            }
            .disabled(method == nil || switching)
            .accessibilityIdentifier("settings.keyProtection")
            #if DEBUG
            if ProcessInfo.processInfo.environment["DECKHAND_SHOW_KEY_STATE"] == "1", let first = servers.first {
                // UI tests: whether the first server's secret carries the Face ID access control.
                Text(!Keychain.exists(first.secretAccount) ? "keys: none" : Keychain.isProtected(first.secretAccount) ? "keys: protected" : "keys: plain")
                    .font(.caption.monospaced())
                    .accessibilityIdentifier("settings.keyState")
            }
            #endif
        } header: {
            Text("Security")
        } footer: {
            if method == nil {
                Text("Set a passcode on this \(Device.name) to use App Lock.")
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Deckhand asks for \(method ?? Device.biometry) when it opens and after it was in the background, and hides its content in the app switcher. Background checks and notifications keep working.")
                    Text("With \(method ?? Device.biometry) for server keys, passwords and keys can't be read without a check — one check keeps them open while you use the app and for 10 minutes after. While they're locked, background checks and notifications that need SSH pause; tasks already running on a server keep going and ntfy pushes from the server still arrive.")
                }
            }
        }
    }

    private func label(for delay: TimeInterval) -> String {
        switch delay {
        case 0: String(localized: "Immediately")
        case 3600: String(localized: "After 1 hour")
        default: String(localized: "After \(Int(delay / 60)) min")
        }
    }
}
