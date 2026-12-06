import SwiftData
import SwiftUI

struct ServerListView: View {
    @Environment(\.inSidebar) private var inSidebar
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows
    @Environment(\.modelContext) private var context
    private var connections: Connections { .shared }
    private var settings: AppSettings { .shared }
    @Query(sort: \Server.createdAt) private var servers: [Server]
    @Query(filter: #Predicate<ChatThread> { $0.server == nil }, sort: \ChatThread.updatedAt, order: .reverse) private var chats: [ChatThread]
    @State private var openChat: ChatThread?
    @State private var importing = false
    @State private var searching = false
    @State private var editing: Server?
    @State private var confirmDelete: Server?
    @State private var pairing = false
    @State private var sharing: Server?
    @State private var addingServer = false
    @State private var showingSettings = false
    @State private var autoOpen: Server?
    @State private var showingConnections = false
    @State private var showingFilesApp = false
    @State private var agentSetupServer: Server?
    @State private var showingMacSetup = false
    @State private var showingBriefing = false
    @AppStorage("home.agentCardDismissed") private var agentCardDismissed = false

    var body: some View {
        List {
            if !settings.isConfigured && !AgentStatus.shared.anySignedIn(on: servers) && !agentCardDismissed, let first = servers.first {
                Section {
                    AgentSetupCard(
                        serverName: first.displayName,
                        usePlan: { agentSetupServer = first },
                        useKey: { showingSettings = true },
                        dismiss: { agentCardDismissed = true })
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
            Section(servers.isEmpty ? "" : "Servers") {
                ForEach(servers) { server in
                    Group {
                        if inSidebar {
                            // In a split view a destination link opens in the detail column.
                            NavigationLink { ServerView(server: server).sidebarPage("server.\(server.id)") } label: { ServerRow(server: server, state: connections.state(for: server)) }
                                .sidebarRow("server.\(server.id)")
                        } else {
                            NavigationLink(value: server) { ServerRow(server: server, state: connections.state(for: server)) }
                        }
                    }
                    // No full swipe: deleting a server always asks first (it also removes its saved login).
                    .swipeActions(allowsFullSwipe: false) {
                        Button("Delete") { confirmDelete = server }.tint(.red)
                        Button("Edit") { editing = server }.tint(.gray)
                    }
                    .swipeActions(edge: .leading) {
                        Button("Share") { sharing = server }.tint(Theme.accent)
                    }
                    .contextMenu {
                        if supportsMultipleWindows {
                            Button { openWindow(id: "server", value: server.id) } label: {
                                Label("Open in New Window", systemImage: "macwindow.badge.plus")
                            }
                        }
                        Button { editing = server } label: { Label("Edit", systemImage: "pencil") }
                        Button { sharing = server } label: { Label("Share", systemImage: "square.and.arrow.up") }
                    }
                }
            }
            if !servers.isEmpty {
                Button { importing = true } label: { Label("Import from another SSH app", systemImage: "square.and.arrow.down") }
                    .font(.subheadline)
                    .accessibilityIdentifier("home.importRow")
            }
            if servers.count >= 2 { FleetSection() }
            if !servers.isEmpty || !chats.isEmpty {
                ChatsSection(chats: chats) { newChat() } delete: { context.delete($0) }
            }
            if !servers.isEmpty {
                Section("Tools") {
                    NavigationLink { BriefingView().sidebarPage("briefing") } label: {
                        Label("Morning Briefing", systemImage: "sun.horizon")
                    }
                    .sidebarRow("briefing")
                    .accessibilityIdentifier("home.briefing")
                    NavigationLink { RunbooksView().sidebarPage("runbooks") } label: {
                        Label("Runbooks", systemImage: "list.number")
                    }
                    .sidebarRow("runbooks")
                    .accessibilityIdentifier("home.runbooks")
                    NavigationLink { WakeOnLANView().sidebarPage("wake") } label: {
                        Label("Wake on LAN", systemImage: "power")
                    }
                    .sidebarRow("wake")
                    .accessibilityIdentifier("home.wake")
                    NavigationLink { CloudServersView().sidebarPage("cloud") } label: {
                        Label("Cloud servers", systemImage: "cloud")
                    }
                    .sidebarRow("cloud")
                    .accessibilityIdentifier("home.cloud")
                    NavigationLink { HostedDeploysView().sidebarPage("hosted") } label: {
                        Label("Hosted deploys", systemImage: "shippingbox")
                    }
                    .sidebarRow("hosted")
                    .accessibilityIdentifier("home.hosted")
                    NavigationLink { ObjectStorageView().sidebarPage("storage") } label: {
                        Label("Object storage", systemImage: "archivebox")
                    }
                    .sidebarRow("storage")
                    .accessibilityIdentifier("home.storage")
                    NavigationLink { AppStoreView().sidebarPage("appstore") } label: {
                        Label("App Store Connect", systemImage: "app.badge.checkmark")
                    }
                    .sidebarRow("appstore")
                    .accessibilityIdentifier("home.appstore")
                    #if targetEnvironment(macCatalyst)
                    NavigationLink { MacSetupView().sidebarPage("macSetup") } label: {
                        Label("Use this Mac from your iPhone", systemImage: "laptopcomputer.and.iphone")
                    }
                    .sidebarRow("macSetup")
                    .accessibilityIdentifier("home.macSetup")
                    #endif
                    NavigationLink { HTTPCollectionsView().sidebarPage("http") } label: {
                        Label("HTTP requests", systemImage: "arrow.left.arrow.right")
                    }
                    .sidebarRow("http")
                    .accessibilityIdentifier("home.http")
                    if settings.chatProviders.count > 0 {
                        NavigationLink { CompareModelsView(prompt: "").sidebarPage("compare") } label: {
                            Label("Compare models", systemImage: "square.split.2x1")
                        }
                        .sidebarRow("compare")
                        .accessibilityIdentifier("home.compare")
                    }
                }
            }
        }
        .overlay {
            if servers.isEmpty && chats.isEmpty {
                // Scrolls at large text sizes instead of clipping; centered otherwise.
                GeometryReader { geo in
                ScrollView {
                VStack(spacing: 22) {
                    Image(systemName: "server.rack")
                        .font(.system(size: 40, weight: .light))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 84, height: 84)
                        .background(Theme.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    VStack(spacing: 8) {
                        Text("Add your first server").font(.title2.weight(.semibold)).multilineTextAlignment(.center)
                        Text("Any Linux machine you can reach over SSH. Run one line on it and scan the QR code — or enter the details yourself.")
                            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    Button { pairing = true } label: {
                        Label("Pair with a QR Code", systemImage: "qrcode.viewfinder").font(.headline).frame(maxWidth: 260).padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier("home.pair")
                    Button { addingServer = true } label: {
                        Text("Add Server").font(.headline).multilineTextAlignment(.center).frame(maxWidth: 260).padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    Button("Import from another SSH app") { importing = true }
                        .font(.subheadline).multilineTextAlignment(.center)
                        .frame(minHeight: 44).contentShape(Rectangle())
                        .accessibilityIdentifier("home.import")
                    Button("Or just chat with a model") { newChat() }
                        .font(.subheadline).multilineTextAlignment(.center)
                        .frame(minHeight: 44).contentShape(Rectangle())
                        .accessibilityIdentifier("home.justChat")
                    WorksWithStrip().padding(.top, 8)
                }
                .padding(32)
                .frame(maxWidth: .infinity, minHeight: geo.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
                }
            }
        }
        .navigationTitle("Deckhand")
        .navigationDestination(for: Server.self) { ServerView(server: $0) }
        .appSheet(item: $agentSetupServer) { ServerToolsView(server: $0) { _ in } }
        #if DEBUG
        .task {
            // DECKHAND_SEED_WINDOW=1: open the first server in its own window (Mac, iPad).
            if ProcessInfo.processInfo.environment["DECKHAND_SEED_WINDOW"] == "1", supportsMultipleWindows, let first = servers.first {
                try? await Task.sleep(for: .seconds(3))
                openWindow(id: "server", value: first.id)
            }
        }
        #endif
        .task {
            // Learn which agents are ready on each server (quietly, for the home screen).
            for server in servers { await AgentStatus.shared.refresh(server) }
        }
        .navigationDestination(item: $autoOpen) { ServerView(server: $0).sidebarPage("server.\($0.id)") }
        .navigationDestination(item: $openChat) { PlainChatView(thread: $0) }
        .appSheet(item: Binding(get: { AppRouter.shared.pendingApproval }, set: { AppRouter.shared.pendingApproval = $0 })) { link in
            ApproveSheet(link: link, server: servers.first { $0.id == link.server })
        }
        .appSheet(item: $sharing) { ServerShareSheet(server: $0) }
        .appSheet(item: Binding(get: { AppRouter.shared.pendingInvestigation }, set: { AppRouter.shared.pendingInvestigation = $0 })) { link in
            NavigationStack {
                if let server = servers.first(where: { $0.id == link.server }) {
                    InvestigationsView(server: server, focus: link.investigation)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { AppRouter.shared.pendingInvestigation = nil } } }
                } else {
                    ContentUnavailableView("Server not found", systemImage: "server.rack", description: Text("This alert is for a server that isn't in Deckhand anymore."))
                }
            }
        }
        .modifier(DeployLinkSheet(servers: servers))
        .appSheet(item: Binding(get: { AppRouter.shared.pendingIncident }, set: { AppRouter.shared.pendingIncident = $0 })) { link in
            // A tapped uptime push: the incident for that check, over whatever is on screen.
            if let server = servers.first(where: { $0.id == link.server }) {
                NavigationStack {
                    IncidentView(server: server, checkID: link.check)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { AppRouter.shared.pendingIncident = nil } } }
                }
            } else {
                ContentUnavailableView("Server not found", systemImage: "server.rack", description: Text("This alert is for a server that isn't in Deckhand anymore."))
            }
        }
        .onChange(of: AppRouter.shared.pendingThread, initial: true) { _, id in
            // A notification or link for a chat: open its server; the server screen opens the chat.
            guard let id, let thread = try? context.fetch(FetchDescriptor<ChatThread>(predicate: #Predicate { $0.id == id })).first,
                  let server = thread.server else { return }
            if autoOpen?.id != server.id { autoOpen = server }
        }
        .modifier(StatusWidgetLinks(servers: servers, autoOpen: $autoOpen))
        .modifier(MenuCommands(addingServer: $addingServer, importing: $importing, showingSettings: $showingSettings, searching: $searching, newChat: newChat))
        #if DEBUG
        .task {
            try? await Task.sleep(for: .milliseconds(500))
            // After DECKHAND_RESET the query can lag behind the seeded insert: wait for the server.
            // Only this launch's server: a leftover from an earlier run may still be listed while it is deleted.
            let since = DebugSeed.seededAt
            func seeded() -> Server? { servers.first { $0.createdAt >= since && $0.modelContext != nil } }
            for _ in 0..<40 where DebugSeed.pendingRun != nil && seeded() == nil {
                try? await Task.sleep(for: .milliseconds(250))
            }
            if DebugSeed.pendingRun != nil, let s = seeded() { autoOpen = s }
            if ProcessInfo.processInfo.environment["DECKHAND_SEED_SCREEN"] == "connections" { showingConnections = true }
            if ProcessInfo.processInfo.environment["DECKHAND_SEED_SCREEN"] == "filesApp" { showingFilesApp = true }
            if ProcessInfo.processInfo.environment["DECKHAND_SEED_SCREEN"] == "briefing" { showingBriefing = true }
            if let link = ProcessInfo.processInfo.environment["DECKHAND_SEED_PAIRLINK"], let url = URL(string: link) { AppRouter.shared.handle(url) }
            if let id = DebugSeed.planChatID, let chat = try? context.fetch(FetchDescriptor<ChatThread>(predicate: #Predicate { $0.id == id })).first {
                openChat = chat
            }
            #if targetEnvironment(macCatalyst)
            if ProcessInfo.processInfo.environment["DECKHAND_SEED_SCREEN"] == "macSetup" { showingMacSetup = true }
            #endif
        }
        .onChange(of: servers.count) {
            // The seeded server arrived later than the wait above: open it now.
            if DebugSeed.pendingRun != nil, autoOpen == nil,
               let s = servers.first(where: { $0.createdAt >= DebugSeed.seededAt }) { autoOpen = s }
        }
        .appSheet(isPresented: $showingConnections) { NavigationStack { ConnectionsView() } }
        .appSheet(isPresented: $showingFilesApp) { NavigationStack { FilesAppView() } }
        #if targetEnvironment(macCatalyst)
        .navigationDestination(isPresented: $showingMacSetup) { MacSetupView().sidebarPage("macSetup") }
        #endif
        #endif
        .navigationDestination(isPresented: $showingBriefing) { BriefingView().sidebarPage("briefing") }
        .onChange(of: AppRouter.shared.pendingBriefing, initial: true) { _, open in
            // The morning push: open the briefing.
            if open { showingBriefing = true; AppRouter.shared.pendingBriefing = false }
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { showingSettings = true } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel("Settings")
            }
            ToolbarItem(placement: .topBarLeading) {
                Button { searching = true } label: { Image(systemName: "magnifyingglass") }
                    .keyboardShortcut("k", modifiers: .command)
                    .accessibilityLabel("Go to")
                    .accessibilityIdentifier("home.search")
            }
            ToolbarItem(placement: .primaryAction) {
                Button { addingServer = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Add Server")
            }
        }
        .appSheet(isPresented: $addingServer) { ServerEditorView(server: nil) }
        .appSheet(isPresented: $pairing) { PairingGuideView() }
        .appSheet(isPresented: $importing) { ImportServersView() }
        .appSheet(isPresented: $searching) {
            CommandPaletteView(openServer: { autoOpen = $0 }, openChat: { openChat = $0 })
        }
        .appSheet(item: $editing) { ServerEditorView(server: $0) }
        .confirmationDialog(
            "Delete “\(confirmDelete?.displayName ?? "")”?",
            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete Server", role: .destructive) {
                if let server = confirmDelete { delete(server) }
                confirmDelete = nil
            }
            .accessibilityIdentifier("server.delete.confirm")
        } message: {
            Text("Its saved password or key is removed from this device too, so you'd have to sign in again. Nothing on the server changes.")
        }
        .appSheet(isPresented: $showingSettings) { SettingsView() }
    }

    /// A chat needs a model key or a plan route first; without either, Settings opens. With a plan route set up,
    /// new chats use it (the user's own plan, no key).
    private func newChat() {
        // The plan route from Settings; without a key and without one, any server with a signed-in CLI.
        var plan = settings.planChat.flatMap { p in servers.contains { $0.id == p.server } ? p : nil }
        if plan == nil, settings.chatProviders.isEmpty,
           let server = servers.first(where: { !AgentStatus.shared.clis(for: $0).isEmpty }),
           let cli = AgentStatus.shared.clis(for: server).last {
            plan = (cli, server.id)
        }
        guard !settings.chatProviders.isEmpty || plan != nil else { showingSettings = true; return }
        let chat = ChatThread(chatWith: settings.chatProviders.contains(settings.providerKind) ? settings.providerKind : settings.chatProviders.first)
        if let plan {
            chat.chatProviderRaw = PlainChatModel.planPrefix + plan.cli.rawValue
            chat.chatHostRaw = plan.server.uuidString
        }
        context.insert(chat)
        openChat = chat
    }

    private func delete(_ server: Server) {
        Task { await connections.disconnect(server) }
        Keychain.set(nil, for: server.secretAccount)
        Keychain.set(nil, for: server.secretAccount + ".passphrase")
        context.delete(server)
        WidgetSnapshots.sync(servers.filter { $0.id != server.id })
    }
}

/// Menu bar and keyboard commands (Mac, iPad) open the same sheets as the buttons.
private struct MenuCommands: ViewModifier {
    @Binding var addingServer: Bool
    @Binding var importing: Bool
    @Binding var showingSettings: Bool
    @Binding var searching: Bool
    let newChat: () -> Void

    func body(content: Content) -> some View {
        content.onChange(of: AppRouter.shared.command) { _, command in
            guard let command else { return }
            AppRouter.shared.command = nil
            switch command {
            case .newServer: addingServer = true
            case .newChat: newChat()
            case .importServers: importing = true
            case .settings: showingSettings = true
            case .search: searching = true
            }
        }
    }
}

/// The status widget: a tap opens its server; at launch its copy forgets deleted servers and follows renames.
/// `deckhand://agents` opens the last used server, whose first tab is the agent picker.
private struct StatusWidgetLinks: ViewModifier {
    let servers: [Server]
    @Binding var autoOpen: Server?

    func body(content: Content) -> some View {
        content
            .onChange(of: AppRouter.shared.pendingServer, initial: true) { _, id in
                guard let id else { return }
                AppRouter.shared.pendingServer = nil
                if let server = servers.first(where: { $0.id == id }), autoOpen?.id != id { autoOpen = server }
            }
            .onChange(of: AppRouter.shared.pendingAgents, initial: true) { _, wanted in
                guard wanted else { return }
                AppRouter.shared.pendingAgents = false
                if let server = Self.lastUsed(servers), autoOpen?.id != server.id { autoOpen = server }
            }
            .task { WidgetSnapshots.sync(servers) }
    }

    /// The server connected to most recently; the first one added if none has connected yet.
    static func lastUsed(_ servers: [Server]) -> Server? {
        servers.filter { $0.lastConnectedAt != nil }.max { $0.lastConnectedAt! < $1.lastConnectedAt! } ?? servers.first
    }
}

struct ServerRow: View {
    let server: Server
    let state: Connections.State
    @Environment(\.dynamicTypeSize) private var typeSize
    @Query private var servers: [Server]
    private var jumpName: String? {
        server.jumpHostID.flatMap { id in servers.first { $0.id == id }?.displayName }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: server.isMac ? "laptopcomputer" : "server.rack")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(
                    LinearGradient(colors: [Color(white: 0.28), Color(white: 0.14)], startPoint: .top, endPoint: .bottom),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(server.displayName).font(.body.weight(.semibold))
                    // Agents signed in on this server.
                    ForEach(AgentStatus.shared.clis(for: server), id: \.self) { BrandIcon(brand: $0.brand, size: 18) }
                }
                Text(breakable(jumpName.map { String(localized: "\(server.address) via \($0)") } ?? server.address))
                    .font(Theme.monoSmall).foregroundStyle(.secondary)
                    // A narrow sidebar must not hyphenate host names; at the largest sizes the address gets a second line.
                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1).truncationMode(.middle)
                // At the largest sizes the status goes under the address, so the address keeps the row's width.
                if typeSize.isAccessibilitySize { status }
            }
            Spacer(minLength: 8)
            if !typeSize.isAccessibilitySize { status }
        }
        .padding(.vertical, 4)
    }

    /// At the largest sizes the address may take two lines: break after "@" and "." (zero-width spaces), never
    /// inside a name with a hyphen.
    private func breakable(_ address: String) -> String {
        guard typeSize.isAccessibilitySize else { return address }
        return address.replacingOccurrences(of: "@", with: "@\u{200B}").replacingOccurrences(of: ".", with: ".\u{200B}")
    }

    private var status: some View {
        HStack(spacing: 6) {
            StatusDot(state: state)
            Text(statusText).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var statusText: String {
        switch state {
        case .connected: String(localized: "Online")
        case .connecting: String(localized: "Connecting")
        case .failed: String(localized: "Offline")
        case .idle: ""
        }
    }
}

/// Logos of everything Deckhand works with.
struct WorksWithStrip: View {
    var body: some View {
        VStack(spacing: 10) {
            Text("WORKS WITH").font(.caption2.weight(.semibold)).tracking(1.2).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                ForEach([Brand.claude, .codex, .openai, .openrouter, .github, .mcp], id: \.self) { BrandIcon(brand: $0, size: 34) }
            }
        }
    }
}

/// Shown until a model or engine is set up.
struct WorksWithCard: View {
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: -6) {
                ForEach([Brand.claude, .codex, .openai, .openrouter], id: \.self) { BrandIcon(brand: $0, size: 32) }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Bring an agent").font(.headline)
                Text("Use your Claude or ChatGPT plan through Claude Code and Codex on your server — or add an API key.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Button(action: action) {
                Text("Set Up").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 2)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.corner + 4, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.corner + 4, style: .continuous).stroke(Theme.hairline))
    }
}

/// Shown until an agent is ready somewhere: the two ways to get one, in plain words.
struct AgentSetupCard: View {
    let serverName: String
    let usePlan: () -> Void
    let useKey: () -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Set up your agent").font(.headline)
                    Text("The agent does the work on your servers. Pick one way — you can add the other later.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: dismiss) {
                    Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel("Not now")
                .padding(-12)
            }
            option(icons: [.claude, .codex], title: "Your Claude or ChatGPT plan",
                   detail: "Claude Code or Codex runs on \(serverName). Sign in once — no API key needed.",
                   action: usePlan, id: "agentCard.plan")
            option(icons: [], symbol: "key.fill", title: "Your own API key",
                   detail: "Anthropic, OpenAI, OpenRouter or a local model. The agent runs in the app.",
                   action: useKey, id: "agentCard.key")
        }
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.corner + 4, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.corner + 4, style: .continuous).stroke(Theme.hairline))
    }

    private func option(icons: [Brand], symbol: String? = nil, title: LocalizedStringKey, detail: LocalizedStringKey,
                        action: @escaping () -> Void, id: String) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ZStack {
                    if let symbol {
                        Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.accent)
                            .frame(width: 40, height: 40).background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    } else {
                        HStack(spacing: -10) { ForEach(icons, id: \.self) { BrandIcon(brand: $0, size: 30) } }.frame(width: 40, height: 40)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(detail).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(12)
            .background(Color(uiColor: .systemBackground).opacity(0.6), in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

/// Plain chats on the home screen: the latest five and "New chat".
private struct ChatsSection: View {
    let chats: [ChatThread]
    let new: () -> Void
    let delete: (ChatThread) -> Void

    var body: some View {
        Section {
            ForEach(chats.prefix(5)) { chat in
                NavigationLink { PlainChatView(thread: chat).sidebarPage("chat.\(chat.id)") } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(chat.title).lineLimit(1)
                        Text(chat.updatedAt.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .sidebarRow("chat.\(chat.id)")
                .swipeActions { Button("Delete", role: .destructive) { delete(chat) } }
            }
            Button(action: new) { Label("New chat", systemImage: "bubble.left.and.text.bubble.right") }
                .accessibilityIdentifier("home.newChat")
        } header: {
            Text("Chats")
        } footer: {
            if chats.isEmpty { Text("Talk to any of your models directly — no server needed.") }
        }
    }
}

/// "Run a command on several servers" — from two servers on.
private struct FleetSection: View {
    var body: some View {
        Section {
            NavigationLink { FleetRunView().sidebarPage("fleet") } label: {
                Label("Run a command on several servers", systemImage: "square.stack.3d.forward.dottedline")
            }
            .sidebarRow("fleet")
            .accessibilityIdentifier("home.fleet")
            NavigationLink { HardeningProfilesView().sidebarPage("profiles") } label: {
                Label("Apply a hardening profile", systemImage: "shield.lefthalf.filled")
            }
            .sidebarRow("profiles")
            .accessibilityIdentifier("home.profiles")
        }
    }
}


/// A tapped site-check push (`deckhand://deploy/<server>/<app>`): the app, with its check and one-tap rollback.
private struct DeployLinkSheet: ViewModifier {
    let servers: [Server]

    func body(content: Content) -> some View {
        content.appSheet(item: Binding(get: { AppRouter.shared.pendingDeploy }, set: { AppRouter.shared.pendingDeploy = $0 })) { link in
            NavigationStack {
                if let server = servers.first(where: { $0.id == link.server }) {
                    AppDetailView(server: server, name: link.app)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { AppRouter.shared.pendingDeploy = nil } } }
                } else {
                    ContentUnavailableView("Server not found", systemImage: "server.rack", description: Text("This alert is for a server that isn't in Deckhand anymore."))
                }
            }
        }
    }
}
