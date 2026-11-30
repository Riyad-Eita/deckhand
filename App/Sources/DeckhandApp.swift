import SwiftData
import SwiftUI
import UIKit

@main
struct DeckhandApp: App {
    /// Shared so background checks can read the same store.
    static let container: ModelContainer = {
        do { return try ModelContainer(for: Server.self, ChatThread.self, ConnectionRecord.self) }
        catch { fatalError("Couldn't open the app's data: \(error)") }
    }()

    /// When this run of the app started.
    static let launchedAt = Date()

    init() {
        _ = Self.launchedAt
        TaskNotifier.shared.start()
        QueuedTasks.shared.start()
        ServerSyncService.shared.start()
        #if targetEnvironment(macCatalyst)
        MacWatcher.shared.start()
        MenuBarBridge.shared.start()
        #else
        WatchBridge.shared.start()
        #endif
    }

    var body: some Scene {
        WindowGroup(id: "main") {
            RootView()
                #if DEBUG
                // DECKHAND_APPEARANCE=light|dark: screenshots in both looks from UI tests.
                .preferredColorScheme(ProcessInfo.processInfo.environment["DECKHAND_APPEARANCE"].map { $0 == "dark" ? .dark : .light })
                #endif
                .environment(AppSettings.shared)
                .environment(Connections.shared)
                #if DEBUG
                .overlay(alignment: .topLeading) { ReelTick() }
                #endif
        }
        .modelContainer(Self.container)
        .commands { DeckhandCommands() }

        // Mac and iPad: a server in a window of its own ("Open in New Window").
        WindowGroup("Server", id: "server", for: UUID.self) { $id in
            ServerWindow(serverID: id)
                .environment(AppSettings.shared)
                .environment(Connections.shared)
        }
        .modelContainer(Self.container)
    }
}

/// The Mac menu bar (and keyboard shortcuts on the iPad).
struct DeckhandCommands: Commands {
    @FocusedValue(\.terminalOpen) private var terminalOpen
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Server") { AppRouter.shared.command = .newServer }.keyboardShortcut("n")
            Button("New Chat") { AppRouter.shared.command = .newChat }.keyboardShortcut("n", modifiers: [.command, .shift])
            Divider()
            Button("Import Servers…") { AppRouter.shared.command = .importServers }
            if supportsMultipleWindows {
                Divider()
                Button("New Window") { openWindow(id: "main") }.keyboardShortcut("n", modifiers: [.command, .option])
            }
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { AppRouter.shared.command = .settings }.keyboardShortcut(",")
        }
        CommandGroup(after: .textEditing) {
            // In the terminal Cmd+K clears the screen (as in Terminal), so search gives the key up there.
            Button("Search Servers and Tasks") { AppRouter.shared.command = .search }
                .keyboardShortcut(terminalOpen == true ? nil : KeyboardShortcut("k"))
        }
    }
}

struct RootView: View {
    @AppStorage("onboarding.done") private var onboardingDone = false
    @Query private var servers: [Server]
    private var connections: Connections { .shared }
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var context

    private var showOnboarding: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.environment["DECKHAND_SEED_HOST"] != nil { return false }
        if ProcessInfo.processInfo.environment["DECKHAND_SEED_ONBOARDING"] == "1" { return !onboardingDone }
        #endif
        return !onboardingDone && servers.isEmpty
    }

    var body: some View {
        #if DEBUG
        if let mode = ProcessInfo.processInfo.environment["DECKHAND_WIDGET_PREVIEW"] {
            WidgetPreviewGallery(live: mode == "live")
        } else {
            main
        }
        #else
        main
        #endif
    }

    @Environment(\.horizontalSizeClass) private var horizontalSize

    private var main: some View {
        Group {
            if horizontalSize == .regular {
                // Mac and iPad: servers, chats and tools in a sidebar; what you pick opens next to it.
                NavigationSplitView {
                    ServerListView()
                        .environment(\.inSidebar, true)
                        .navigationSplitViewColumnWidth(min: 300, ideal: 340, max: 420)
                } detail: {
                    NavigationStack { SidebarPlaceholder() }
                }
            } else {
                NavigationStack { ServerListView() }
            }
        }
        .fullScreenCover(isPresented: Binding(get: { showOnboarding }, set: { if !$0 { onboardingDone = true } })) {
            OnboardingView { onboardingDone = true }
                .hostKeyPrompt(inSheet: true)
                .serverLinkImport(enabled: true)
                // Mac Catalyst presents the cover in its own window: pass the shared objects explicitly.
                .environment(AppSettings.shared)
                .environment(Connections.shared)
        }
        .hostKeyPrompt()
        .appLockCover()
        .serverLinkImport(enabled: !showOnboarding)
        .onOpenURL { AppRouter.shared.handle($0) }
        .onAppear {
            AppLock.shared.appeared(); CrashReporter.shared.start()
            #if targetEnvironment(macCatalyst)
            // A window that fits a server list and a chat; not smaller than an iPad in portrait.
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                scene.sizeRestrictions?.minimumSize = CGSize(width: 760, height: 620)
                #if DEBUG
                // DECKHAND_WINDOW_SIZE=WxH in Mac points (store screenshots: 1440x900 → 2880x1800).
                let size = (ProcessInfo.processInfo.environment["DECKHAND_WINDOW_SIZE"] ?? "").split(separator: "x").compactMap { Double($0) }
                if size.count == 2 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        scene.requestGeometryUpdate(.Mac(systemFrame: CGRect(x: 40, y: 60, width: size[0], height: size[1]))) { error in
                            NSLog("DECKHAND_WINDOW_SIZE: \(error)")
                        }
                    }
                }
                #endif
            }
            #endif
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            KeyProtection.shared.lockNow()
        }
        .onChange(of: scenePhase) { _, phase in
            AppLock.shared.scenePhaseChanged(phase)
            if phase == .background { KeyProtection.shared.didEnterBackground() }
            if phase == .active { KeyProtection.shared.didBecomeActive() }
            guard phase == .background else { return }
            let active = ((try? context.fetch(FetchDescriptor<ChatThread>())) ?? []).contains { $0.cliRunActive || $0.queuedPrompt != nil }
            TaskNotifier.shared.scheduleCheck(hasActiveRuns: active)
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            ShareIntake.process(context)   // things shared to Deckhand while it was closed
            await FilesAppSharing.shared.refresh(servers: servers)   // removed or renamed servers in the Files app
            await connections.checkConnections()
            await QueuedTasks.shared.drain()
            await connections.heartbeat()
        }
        #if DEBUG
        .onAppear { DebugSeed.apply(context) }
        .task {
            // DECKHAND_SEED_INTENT=status|run:<command>: run a Siri/Shortcuts intent on the first server and
            // write its answer to tmp/intent-result.txt (checks the intents without Siri).
            if let spec = ProcessInfo.processInfo.environment["DECKHAND_SEED_INTENT"] {
                try? await Task.sleep(for: .seconds(2))
                await DebugSeed.runIntent(spec)
            }
            // DECKHAND_SEED_NTFY=<topic URL>: the ntfy topic (lock-screen approvals, uptime pushes).
            if let t = ProcessInfo.processInfo.environment["DECKHAND_SEED_NTFY"] { AppSettings.shared.ntfyTopicURL = t }
            // DECKHAND_SEED_COMMAND=newServer|newChat|importServers|settings|search: as if chosen in the menu bar.
            if let c = ProcessInfo.processInfo.environment["DECKHAND_SEED_COMMAND"] {
                try? await Task.sleep(for: .seconds(2))
                AppRouter.shared.command = ["newServer": .newServer, "newChat": .newChat, "importServers": .importServers, "settings": .settings, "search": .search][c]
            }
            // DECKHAND_SEED_OPEN_URL=deckhand://thread/<id>: open it like a tapped notification.
            if let s = ProcessInfo.processInfo.environment["DECKHAND_SEED_OPEN_URL"], let url = URL(string: s) {
                try? await Task.sleep(for: .seconds(1))
                AppRouter.shared.handle(url)
            }
            // DECKHAND_SNAPSHOT=<file.png>: the app draws its own windows into a PNG every 2 s (Mac screenshots
            // without screen-recording permission).
            if let path = ProcessInfo.processInfo.environment["DECKHAND_SNAPSHOT"] {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    DebugSeed.snapshot(to: URL(fileURLWithPath: path))
                }
            }
        }
        #endif
    }
}

/// The import screen for a `deckhand://add` link. Attached to the root and to the onboarding cover (a sheet on a
/// covered view can't appear), enabled on whichever is in front.
struct ServerLinkImportModifier: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View {
        content.appSheet(item: Binding(get: { enabled ? AppRouter.shared.pendingImport : nil },
                                    set: { AppRouter.shared.pendingImport = $0 })) { link in
            ImportServersView(fromLink: link.candidates)
        }
    }
}

extension View {
    func serverLinkImport(enabled: Bool) -> some View {
        modifier(ServerLinkImportModifier(enabled: enabled)).modifier(PairingLinkModifier(enabled: enabled))
    }
}

/// Shows the first-connect host key question. Attach it to the root and to every sheet, because an alert
/// on a view that is covered by a sheet cannot appear.
struct HostKeyPromptModifier: ViewModifier {
    private var connections: Connections { .shared }
    @Environment(\.isPresented) private var isPresented
    let inSheet: Bool

    func body(content: Content) -> some View {
        content.alert(
            "Trust this server?",
            isPresented: Binding(
                get: { connections.hostKeyPrompt != nil && (inSheet || !connections.sheetOpen) },
                set: { if !$0 { connections.hostKeyPrompt?.respond(false) } }),
            presenting: connections.hostKeyPrompt
        ) { prompt in
            Button("Trust") { prompt.respond(true) }
            Button("Cancel", role: .cancel) { prompt.respond(false) }
        } message: { prompt in
            if prompt.renewed {
                Text("New key for \(prompt.serverName). Its fingerprint is\n\(prompt.fingerprint)\n\nOnly trust it if it matches the server's own (on the server: ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub).")
            } else {
                Text("First connection to \(prompt.serverName). Its host key fingerprint is\n\(prompt.fingerprint)\n\nDeckhand remembers it and warns you if it ever changes.")
            }
        }
        .onAppear { if inSheet { connections.sheetOpen = true } }
        .onDisappear { if inSheet { connections.sheetOpen = false } }
    }
}

extension View {
    func hostKeyPrompt(inSheet: Bool = false) -> some View { modifier(HostKeyPromptModifier(inSheet: inSheet)) }
}

/// Shown next to the sidebar until something is picked.
struct SidebarPlaceholder: View {
    var body: some View {
        ContentUnavailableView("Select a server", systemImage: "server.rack",
                               description: Text("Pick a server, a chat or a tool on the left."))
            .accessibilityIdentifier("sidebar.placeholder")
            .sidebarPage(nil)
    }
}

extension EnvironmentValues {
    /// The home list is the sidebar of a split view (Mac, iPad): links open in the detail column.
    @Entry var inSidebar = false
}

extension FocusedValues {
    /// True while the focused window shows a terminal.
    @Entry var terminalOpen: Bool?
}

#if DEBUG
/// DECKHAND_REEL_TICK=1: one corner pixel changes every frame. The simulator's screen recording only writes frames when
/// something changes, which bends its timeline during still moments; this keeps it running at wall-clock speed.
/// The pixel sits under the device frame's rounded corner in the reels.
private struct ReelTick: View {
    private let on = ProcessInfo.processInfo.environment["DECKHAND_REEL_TICK"] == "1"
    var body: some View {
        if on {
            TimelineView(.animation) { context in
                let odd = Int(context.date.timeIntervalSinceReferenceDate * 60) % 2 == 0
                Rectangle().fill(Color(white: odd ? 0.02 : 0.06)).frame(width: 2, height: 2)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
#endif
