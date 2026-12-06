#if DEBUG
import DeckhandCore
import Foundation
import SwiftData
import UIKit

/// Simulator test hook: `SIMCTL_CHILD_DECKHAND_SEED_HOST=… xcrun simctl launch …` adds a server once.
/// Variables: DECKHAND_SEED_HOST, _PORT, _USER, _KEY (private key text), _NAME, _APIKEY (Anthropic), _OPEN (open server).
enum DebugSeed {
    /// DECKHAND_DEMO_ADDRESS="Name=shown address;…" replaces the address shown for a server (screenshots only).
    static func displayAddress(for server: Server) -> String? {
        for pair in (ProcessInfo.processInfo.environment["DECKHAND_DEMO_ADDRESS"] ?? "").split(separator: ";") {
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2, kv[0] == server.name { return kv[1] }
        }
        return nil
    }

    /// A reply that uses every Markdown block the chat renders.
    static let markdownReply = Message(role: .assistant, blocks: [.text("""
    ## What happens
    `FORECAST.get(city)` returns **None** for unknown cities, so the handler answers *404*:

    ```python
    def do_GET(self):
        city = self.path.strip("/").lower() or "berlin"
        temp = FORECAST.get(city)  # None for unknown cities
        self.send_response(200 if temp is not None else 404)
    ```

    | City | °C | Status |
    | --- | --- | --- |
    | berlin | 14 | 200 |
    | paris | – | 404 |

    1. Add the missing cities to `FORECAST`
    2. Or return a clear error message

    - Restart with `systemctl restart weather-api`
    - Then check `curl localhost:8080/paris`

    > Nothing was changed yet — tell me which fix you want.
    """)])

    /// A finished incident diagnosis with a suggested fix (the "Apply fix" bar).
    static let fixChat: [Message] = [
        .user("The uptime check \"Shop\" is failing: https://shop.example.com expects HTTP 200, last result: HTTP 502 after 14 ms."),
        Message(role: .assistant, blocks: [.text("""
        **nginx is up, but the app behind it isn't.** `shop.service` crashed at 10:02 after the last deploy: \
        it can't read `DATABASE_URL`, because the new `.env` was copied without it.

        ## Suggested fix
        Restore the variable from the previous release and restart the app:
        ```sh
        grep DATABASE_URL /srv/shop/releases/previous/.env >> /srv/shop/current/.env
        sudo systemctl restart shop
        ```
        """)]),
    ]

    /// An applied incident fix whose reply proposes a regression check.
    static let checkOfferChat: [Message] = [
        .user("Apply the suggested fix now."),
        Message(role: .assistant, blocks: [.text("""
        Restarted `shop`; https://shop.example.com answers 200 again.

        ```check
        name: Shop database
        url: https://example.com/
        expect: 200
        keyword: Example Domain
        ```
        """)]),
    ]

    /// DECKHAND_SEED_ASC=demo: App Store Connect answers with made-up apps (screenshots, UI tests).
    static let appStoreFetch: AppStoreConnect.Client.Fetch = { req in
        let path = req.url?.path ?? ""
        let app = path.split(separator: "/").dropFirst(2).first.map(String.init) ?? ""
        let body: String
        switch true {
        case path == "/v1/apps":
            body = #"{"data":[{"type":"apps","id":"a1","attributes":{"name":"Weather Lab","bundleId":"com.example.weather"}},{"type":"apps","id":"a2","attributes":{"name":"Shop Keeper","bundleId":"com.example.shop"}}]}"#
        case path.hasSuffix("/appStoreVersions"):
            body = app == "a1"
                ? #"{"data":[{"type":"appStoreVersions","id":"v3","attributes":{"platform":"IOS","versionString":"2.4","appStoreState":"IN_REVIEW","createdDate":"2026-11-10T09:00:00Z"}},{"type":"appStoreVersions","id":"v2","attributes":{"platform":"IOS","versionString":"2.3","appStoreState":"READY_FOR_SALE","createdDate":"2026-10-28T09:00:00Z"}},{"type":"appStoreVersions","id":"v1","attributes":{"platform":"MAC_OS","versionString":"2.3","appStoreState":"READY_FOR_SALE","createdDate":"2026-10-28T09:00:00Z"}}]}"#
                : #"{"data":[{"type":"appStoreVersions","id":"v9","attributes":{"platform":"IOS","versionString":"1.0.1","appStoreState":"PENDING_DEVELOPER_RELEASE","createdDate":"2026-11-08T09:00:00Z"}}]}"#
        case path == "/v1/builds":
            body = #"""
            {"data":[
             {"type":"builds","id":"b3","attributes":{"version":"57","uploadedDate":"2026-11-11T18:20:00Z","expired":false,"processingState":"PROCESSING"},"relationships":{"preReleaseVersion":{"data":{"type":"preReleaseVersions","id":"p24"}},"buildBetaDetail":{"data":{"type":"buildBetaDetails","id":"d3"}}}},
             {"type":"builds","id":"b2","attributes":{"version":"56","uploadedDate":"2026-11-10T08:40:00Z","expired":false,"processingState":"VALID"},"relationships":{"preReleaseVersion":{"data":{"type":"preReleaseVersions","id":"p24"}},"buildBetaDetail":{"data":{"type":"buildBetaDetails","id":"d2"}}}},
             {"type":"builds","id":"b1","attributes":{"version":"55","uploadedDate":"2026-10-27T16:05:00Z","expired":false,"processingState":"VALID"},"relationships":{"preReleaseVersion":{"data":{"type":"preReleaseVersions","id":"p23"}},"buildBetaDetail":{"data":{"type":"buildBetaDetails","id":"d1"}}}}],
             "included":[{"type":"preReleaseVersions","id":"p24","attributes":{"version":"2.4"}},{"type":"preReleaseVersions","id":"p23","attributes":{"version":"2.3"}},
              {"type":"buildBetaDetails","id":"d3","attributes":{"internalBuildState":"PROCESSING","externalBuildState":"PROCESSING"}},
              {"type":"buildBetaDetails","id":"d2","attributes":{"internalBuildState":"IN_BETA_TESTING","externalBuildState":"BETA_APPROVED"}},
              {"type":"buildBetaDetails","id":"d1","attributes":{"internalBuildState":"IN_BETA_TESTING","externalBuildState":"IN_BETA_TESTING"}}]}
            """#
        case path.hasSuffix("/betaGroups"):
            body = #"{"data":[{"type":"betaGroups","id":"g1","attributes":{"name":"Team","isInternalGroup":true,"publicLinkEnabled":null}},{"type":"betaGroups","id":"g2","attributes":{"name":"Early birds","isInternalGroup":false,"publicLinkEnabled":true}}]}"#
        case path.hasSuffix("/customerReviews"):
            body = #"""
            {"data":[
             {"type":"customerReviews","id":"rv1","attributes":{"rating":2,"title":"Syncs twice","body":"Since the last update every forecast shows up twice in the widget.","reviewerNickname":"rainy_day","createdDate":"2026-11-09T08:00:00Z","territory":"USA"},"relationships":{"response":{"data":null}}},
             {"type":"customerReviews","id":"rv2","attributes":{"rating":5,"title":"Endlich genau","body":"Die Regenvorhersage stimmt auf die Minute. Danke!","reviewerNickname":"wetterfrosch","createdDate":"2026-11-05T08:00:00Z","territory":"DEU"},"relationships":{"response":{"data":{"type":"customerReviewResponses","id":"rs2"}}}}],
             "included":[{"type":"customerReviewResponses","id":"rs2","attributes":{"responseBody":"Danke dir!","state":"PUBLISHED"}}]}
            """#
        case path.hasSuffix("/customerReviewResponses") || path.contains("/customerReviewResponses/"):
            return (Data(), req.httpMethod == "DELETE" ? 204 : 201)
        case path.hasSuffix("/betaTesters"):
            body = path.contains("g1")
                ? #"{"data":[{"type":"betaTesters","id":"t1","attributes":{"firstName":"Alex","lastName":"Morgan","email":"alex@example.com","state":"INSTALLED"}},{"type":"betaTesters","id":"t2","attributes":{"firstName":"Sam","lastName":"Lee","email":"sam@example.com","state":"INSTALLED"}}]}"#
                : #"{"data":[{"type":"betaTesters","id":"t3","attributes":{"firstName":"Robin","lastName":"Park","email":"robin@example.com","state":"INSTALLED"}},{"type":"betaTesters","id":"t4","attributes":{"firstName":"","lastName":"","email":"kim@example.com","state":"INVITED"}}]}"#
        default:
            body = #"{"data":[]}"#
        }
        try? await Task.sleep(for: .milliseconds(300))
        return (Data(body.utf8), 200)
    }

    /// A "Plan first" request answered with a plan.
    static let planChat: [Message] = [
        .user(PlanMode.wrap("Move the shop to port 8081")),
        Message(role: .assistant, blocks: [.text("""
        The shop runs behind nginx on port 8080; I'd switch the upstream and reload.

        ```plan
        - Back up /etc/nginx/sites-available/shop
        - Change the upstream port from 8080 to 8081
        - Restart the shop service on port 8081
        - Test with nginx -t, then reload nginx
        ```
        Risk: a typo stops nginx from reloading; the backup makes it quick to undo.
        """)]),
    ]

    /// A long task whose first steps were summarized.
    static let compactedChat: [Message] = [
        .user("Upgrade the shop to Node 22."),
        Message(role: .assistant, blocks: [.text("Installed Node 22 and rebuilt the app.")]),
        .user("Restart it."),
        Message(role: .assistant, blocks: [.text("Restarted `shop`; it answers again.")]),
    ]

    /// A finished chat whose tool output and reply contain made-up secrets (built at runtime, not real keys).
    static var secretsChat: [Message] {
        let token = "ghp_" + String(repeating: "dEmO", count: 9)
        let key = "sk-proj-" + String(repeating: "Demo_", count: 6)
        let call = ToolCall(id: "seed-env", name: "run_command", input: ["command": "cat .env"])
        return [
            .user("Why can't the app reach the database?"),
            Message(role: .assistant, blocks: [.text("Let me look at the settings."), .toolUse(call)]),
            Message(role: .user, blocks: [.toolResult(ToolResult(toolUseID: call.id, content: """
            DATABASE_URL=postgres://app:S3cretDbPass@db:5432/weather
            OPENAI_API_KEY=\(key)
            GITHUB_TOKEN=\(token)
            PORT=8080
            """))]),
            Message(role: .assistant, blocks: [.text("""
            The app points at host **db**, which doesn't resolve on this server. Your `GITHUB_TOKEN` (\(token)) is fine.

            Change `DATABASE_URL` to use `localhost` and restart the app.
            """)]),
        ]
    }

    /// Prompt the next opened chat sends automatically.
    @MainActor static var pendingPrompt: String?
    /// DECKHAND_SEED_RUN="codex|prompt" (or ownKey|…, claudeCode|…, terminal|): open the first server and start it.
    @MainActor static var pendingRun: (engine: String, prompt: String)? = {
        guard let raw = ProcessInfo.processInfo.environment["DECKHAND_SEED_RUN"], let bar = raw.firstIndex(of: "|") else { return nil }
        return (String(raw[..<bar]), String(raw[raw.index(after: bar)...]))
    }()

    /// The view DECKHAND_SEED_A2UI shows: services that need attention, with buttons and a short form.
    static let a2uiDemo = #"""
    {"messages":[{"version":"1.0","createSurface":{"surfaceId":"attention-1",
     "dataModel":{"note":"","notify":true},
     "components":[
      {"id":"root","component":"Column","children":["title","svc1","svc2","div","form"]},
      {"id":"title","component":"Text","text":"Needs attention","variant":"caption"},
      {"id":"svc1","component":"Card","child":"svc1col"},
      {"id":"svc1col","component":"Column","children":["svc1name","svc1why","svc1btns"]},
      {"id":"svc1name","component":"Text","text":"**nginx.service**"},
      {"id":"svc1why","component":"Text","text":"Failed 12 min ago: port 443 is already in use.","variant":"caption"},
      {"id":"svc1btns","component":"Row","children":["svc1restart","svc1logs"]},
      {"id":"svc1restart","component":"Button","variant":"primary","child":"svc1restartT","action":{"event":{"name":"restart","userMessage":"Restart nginx","context":{"unit":"nginx"}}}},
      {"id":"svc1restartT","component":"Text","text":"Restart"},
      {"id":"svc1logs","component":"Button","variant":"borderless","child":"svc1logsT","action":{"event":{"name":"logs","userMessage":"Show the nginx log","context":{"unit":"nginx"}}}},
      {"id":"svc1logsT","component":"Text","text":"Show log"},
      {"id":"svc2","component":"Card","child":"svc2col"},
      {"id":"svc2col","component":"Column","children":["svc2name","svc2why","svc2btns"]},
      {"id":"svc2name","component":"Text","text":"**Disk /var**"},
      {"id":"svc2why","component":"Text","text":"91 % full, mostly old Docker images (6.2 GB).","variant":"caption"},
      {"id":"svc2btns","component":"Row","children":["svc2prune"]},
      {"id":"svc2prune","component":"Button","child":"svc2pruneT","action":{"event":{"name":"prune","userMessage":"Remove unused Docker images","context":{"target":"docker-images"}}}},
      {"id":"svc2pruneT","component":"Text","text":"Clean up images"},
      {"id":"div","component":"Divider"},
      {"id":"form","component":"Column","children":["note","notify"]},
      {"id":"note","component":"TextField","label":"Note for the change log","value":{"@path":"/note"},"placeholder":"optional"},
      {"id":"notify","component":"CheckBox","label":"Tell me when it's fixed","value":{"@path":"/notify"}}
     ]}}]}
    """#

    /// DECKHAND_SEED_A2UI=deckhand: a status overview with Deckhand's own components.
    static let a2uiDeckhandDemo = #"""
    {"messages":[{"version":"1.0","createSurface":{"surfaceId":"status-1","components":[
      {"id":"root","component":"Column","children":["tiles","svc","log","ports"]},
      {"id":"tiles","component":"Row","children":["cpu","mem","disk"]},
      {"id":"cpu","component":"MetricTile","label":"CPU","value":"38","unit":"%","trend":"flat","status":"ok","weight":1},
      {"id":"mem","component":"MetricTile","label":"Memory","value":"71","unit":"%","trend":"up","status":"ok","weight":1},
      {"id":"disk","component":"MetricTile","label":"Disk /var","value":"91","unit":"%","trend":"up","status":"warning","detail":"6.2 GB old images","weight":1},
      {"id":"svc","component":"Card","child":"svccol"},
      {"id":"svccol","component":"Column","children":["s1","s2","s3"]},
      {"id":"s1","component":"ServiceRow","name":"nginx","state":"failed","detail":"since 12 min"},
      {"id":"s2","component":"ServiceRow","name":"postgresql","state":"running","detail":"up 18 days"},
      {"id":"s3","component":"ServiceRow","name":"app-worker","state":"running","detail":"up 2 h"},
      {"id":"log","component":"LogExcerpt","title":"journalctl -u nginx","text":"Nov 28 18:02:11 web-1 nginx[812]: [emerg] bind() to 0.0.0.0:443 failed (98: Address already in use)\nNov 28 18:02:11 web-1 systemd[1]: nginx.service: Failed with result 'exit-code'.\nNov 28 18:02:11 web-1 systemd[1]: Failed to start A high performance web server."},
      {"id":"ports","component":"PortList","ports":[{"port":"443","process":"caddy","address":"0.0.0.0"},{"port":"5432","process":"postgres","address":"127.0.0.1"},{"port":"22","process":"sshd","address":"0.0.0.0"}]}
    ]}}]}
    """#

    /// The plain chat DECKHAND_SEED_PLANCHAT made, opened on the home screen.
    @MainActor static var planChatID: UUID?

    /// When this launch started seeding: servers created after it are this launch's, not leftovers being deleted.
    @MainActor static var seededAt = Date.distantPast

    @MainActor
    static func apply(_ context: ModelContext) {
        seededAt = Date().addingTimeInterval(-1)
        let env = ProcessInfo.processInfo.environment
        // DECKHAND_RESET=1: start from an empty app (UI tests run one after another in the same simulator).
        if env["DECKHAND_RESET"] == "1" {
            UserDefaults.standard.removeObject(forKey: KeyProtection.defaultsKey)
            UserDefaults.standard.removeObject(forKey: "provider.custom.baseURL")
            UserDefaults.standard.removeObject(forKey: "provider.custom.model")
            if AppSettings.shared.providerKind != .anthropic { AppSettings.shared.providerKind = .anthropic }
            AppSettings.shared.terminalTheme = TerminalTheme.default.id
            AppSettings.shared.terminalFontSize = TerminalFont.default
            SnippetStore.shared.snippets.removeAll { $0.kind == .task }
            AppSettings.shared.taskLimitUSD = 0
            AppSettings.shared.dayLimitUSD = 0
            KeyProtection.shared.lockNow()
            ServerSnapshots.save([])
            // Tasks and plain chats first, then servers: deleting a task twice (once by the server's cascade) made
            // the save fail, and then nothing was reset.
            for thread in (try? context.fetch(FetchDescriptor<ChatThread>())) ?? [] { context.delete(thread) }
            for server in (try? context.fetch(FetchDescriptor<Server>())) ?? [] {
                Keychain.set(nil, for: server.secretAccount)
                context.delete(server)
            }
            for c in (try? context.fetch(FetchDescriptor<ConnectionRecord>())) ?? [] { context.delete(c) }
            do { try context.save() } catch { NSLog("DECKHAND_RESET: save failed: \(error)") }
            // The Keychain survives reinstalls: forget model keys and the home card choice too.
            if env["DECKHAND_SEED_APIKEY"] == nil { AppSettings.shared.apiKey = "" }
            UserDefaults.standard.removeObject(forKey: "home.agentCardDismissed")
            // Hands-free is a switch the user flips, so a test that flipped it must not hand it on to the next one.
            if HandsFree.shared.enabled { HandsFree.shared.enabled = false }
            // Tests start past the onboarding, whatever an earlier test left in the simulator. A test that wants it
            // sets DECKHAND_SEED_ONBOARDING=1 or passes `-onboarding.done NO` (launch arguments win).
            if env["DECKHAND_SEED_ONBOARDING"] == "1" { UserDefaults.standard.removeObject(forKey: "onboarding.done") }
            else { UserDefaults.standard.set(true, forKey: "onboarding.done") }
            UserDefaults.standard.removeObject(forKey: "sync.servers.last")   // like a new device for iCloud sync
            for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix("cost.") {
                UserDefaults.standard.removeObject(forKey: key)   // cloud budgets and sent budget alerts
            }
        }
        // DECKHAND_SEED_NOCARD=1: the home card about setting up the agent is already dismissed (store screenshots).
        if env["DECKHAND_SEED_NOCARD"] == "1" { UserDefaults.standard.set(true, forKey: "home.agentCardDismissed") }
        if let apiKey = env["DECKHAND_SEED_APIKEY"], !apiKey.isEmpty { AppSettings.shared.apiKey = apiKey }
        // DECKHAND_SEED_DIAGNOSTIC=1: one MetricKit payload with a crash and a hang (replaces stored reports).
        if env["DECKHAND_SEED_DIAGNOSTIC"] == "1" {
            CrashReporter.shared.deleteAll()
            CrashReporter.shared.save([Data(Self.sampleDiagnostic.utf8)])
            CrashReporter.shared.load()
        }
        // DECKHAND_SEED_HTTP=1: one demo collection for the HTTP client (replaces what's there).
        if env["DECKHAND_SEED_HTTP"] == "1" {
            typealias H = HTTPClient
            let token = H.Variable(name: "token", value: "", secret: true)
            var c = H.Collection(name: "Example API", requests: [
                H.Request(name: "Home page", url: "{{base}}/"),
                H.Request(name: "Create item", method: .POST, url: "{{base}}/items",
                          headers: [.init(name: "Accept", value: "application/json")],
                          body: "{\n  \"name\": \"Deck chair\",\n  \"stock\": 12\n}", auth: .bearer("{{token}}")),
                H.Request(name: "Delete item", method: .DELETE, url: "{{base}}/items/42", auth: .bearer("{{token}}")),
            ], environments: [
                H.Environment(name: "Production", variables: [.init(name: "base", value: "https://example.com"), token]),
                H.Environment(name: "Local on the server", variables: [.init(name: "base", value: "http://localhost:8080")]),
            ])
            c.activeEnvironment = c.environments[0].id
            HTTPStore.shared.collections = [c]
            HTTPStore.shared.setSecret("demo-token", for: token)
        }
        // DECKHAND_SEED_CONNECTION="Name|https://url" adds an HTTP MCP connection once.
        if let raw = env["DECKHAND_SEED_CONNECTION"], let bar = raw.firstIndex(of: "|") {
            let name = String(raw[..<bar]), url = String(raw[raw.index(after: bar)...])
            let have = (try? context.fetch(FetchDescriptor<ConnectionRecord>())) ?? []
            if !have.contains(where: { $0.url == url }) { context.insert(ConnectionRecord(name: name, kind: "http", url: url)) }
        }
        // DECKHAND_SEED_EXTRA="Name|host|user;Name2|host2|user2|mac" adds display-only servers (for screenshots),
        // after the real seeded server so that one stays first in the list.
        defer { seedExtras(env, context) }
        func seedExtras(_ env: [String: String], _ context: ModelContext) {
        for entry in (env["DECKHAND_SEED_EXTRA"] ?? "").split(separator: ";") {
            let p = entry.split(separator: "|").map(String.init)
            guard p.count == 3 || p.count == 4 else { continue }
            let have = (try? context.fetch(FetchDescriptor<Server>())) ?? []
            if !have.contains(where: { $0.name == p[0] }) {
                let server = Server(name: p[0], host: p[1], username: p[2], authKind: .key)
                server.isMac = p.count == 4 && p[3] == "mac"   // "Name|host|user|mac": shown as a Mac
                context.insert(server)
            }
        }
        try? context.save()
        }
        guard let host = env["DECKHAND_SEED_HOST"], let user = env["DECKHAND_SEED_USER"],
              let key = env["DECKHAND_SEED_KEY"] ?? env["DECKHAND_SEED_PASSWORD"] else { return }
        let existing = (try? context.fetch(FetchDescriptor<Server>())) ?? []
        // A server that's already there (re-added without its login, say) gets the login put back.
        if let s = existing.first(where: { $0.host == host && $0.username == user }) {
            s.authKind = env["DECKHAND_SEED_PASSWORD"] != nil ? .password : .key
            Keychain.set(key, for: s.secretAccount)
            try? context.save()
            return
        }
        let server = Server(
            name: env["DECKHAND_SEED_NAME"] ?? host, host: host,
            port: Int(env["DECKHAND_SEED_PORT"] ?? "22") ?? 22, username: user,
            authKind: env["DECKHAND_SEED_PASSWORD"] != nil ? .password : .key)
        context.insert(server)
        Keychain.set(key, for: server.secretAccount)
        try? context.save()
        // DECKHAND_SEED_PLANCHAT="question|answer": a plain chat answered by Claude Code on the seeded server (your plan).
        if let raw = env["DECKHAND_SEED_PLANCHAT"] {
            let p = raw.split(separator: "|", maxSplits: 1).map(String.init)
            if p.count == 2 {
                let chat = ChatThread(chatWith: nil)
                chat.chatProviderRaw = PlainChatModel.planPrefix + ServerCLI.claudeCode.rawValue
                chat.chatHostRaw = server.id.uuidString
                chat.title = String(p[0].prefix(60))
                var answer = Message(role: .assistant, blocks: [.text(p[1].replacingOccurrences(of: "\\n", with: "\n"))])
                answer.model = "Claude Code · \(server.displayName)"
                chat.messages = [.user(p[0]), answer]
                context.insert(chat)
                try? context.save()
                planChatID = chat.id
            }
        }
        // DECKHAND_SEED_TASKS="title|question|answer;…": finished tasks on the seeded server (for search and export).
        if let raw = env["DECKHAND_SEED_TASKS"] {
            for (i, entry) in raw.split(separator: ";").enumerated() {
                let p = entry.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                guard p.count == 3 else { continue }
                let thread = ChatThread(server: server, workingDirectory: "~")
                thread.title = p[0]
                thread.messages = [.user(p[1]), Message(role: .assistant, blocks: [.text(p[2])])]
                thread.updatedAt = Date().addingTimeInterval(TimeInterval(-60 * (i + 1)))
                context.insert(thread)
            }
            try? context.save()
        }
        // DECKHAND_SEED_BROWSERCHAT=<path to a JPEG/PNG>: a finished task where the agent opened a page in the server's
        // browser and took a screenshot (opened at launch).
        if let path = env["DECKHAND_SEED_BROWSERCHAT"], let picture = FileManager.default.contents(atPath: path) {
            let thread = ChatThread(server: server, workingDirectory: "~")
            thread.id = UUID(uuidString: "00000000-0000-0000-0000-00000000b005")!
            thread.title = "Check the landing page"
            let open = ToolCall(id: "seed-nav", name: "browser__browser_navigate", input: ["url": "https://example.com"])
            let shot = ToolCall(id: "seed-shot", name: "browser__browser_take_screenshot", input: [:])
            let mediaType = picture.starts(with: [0x89, 0x50]) ? "image/png" : "image/jpeg"
            thread.messages = [
                .user("Does the landing page load? Show me."),
                Message(role: .assistant, blocks: [.text("I'll open it in the browser on the server."), .toolUse(open)]),
                Message(role: .user, blocks: [.toolResult(ToolResult(toolUseID: "seed-nav", content: "Page URL: https://example.com/\nPage Title: Example Domain"))]),
                Message(role: .assistant, blocks: [.toolUse(shot)]),
                Message(role: .user, blocks: [.toolResult(ToolResult(toolUseID: "seed-shot", content: "Took a screenshot\n[image 1 attached]",
                                                                     images: [ToolImage(mediaType: mediaType, data: picture)]))]),
                Message(role: .assistant, blocks: [.text("The landing page loads in about a second: the heading, the text and the link are all there, and the console shows no errors.")]),
            ]
            context.insert(thread)
            try? context.save()
            AppRouter.shared.pendingThread = thread.id
        }
        // DECKHAND_SEED_A2UI=1 (or a path to show_ui JSON): a finished task where the agent answered with a native
        // view (A2UI), opened at launch.
        if let seedUI = env["DECKHAND_SEED_A2UI"] {
            let thread = ChatThread(server: server, workingDirectory: "~")
            thread.id = UUID(uuidString: "00000000-0000-0000-0000-00000000a2a1")!
            thread.title = "What needs attention?"
            let source = seedUI == "1" ? DebugSeed.a2uiDemo : seedUI == "deckhand" ? DebugSeed.a2uiDeckhandDemo : (try? String(contentsOfFile: seedUI, encoding: .utf8)) ?? ""
            let view = (try? JSONValue.parse(source)) ?? .object([:])
            let call = ToolCall(id: "seed-ui", name: A2UI.toolName, input: view)
            thread.messages = [
                .user("What needs attention on this server?"),
                Message(role: .assistant, blocks: [.text("Two things need you; everything else is fine."), .toolUse(call)]),
                Message(role: .user, blocks: [.toolResult(ToolResult(toolUseID: "seed-ui", content: "Shown in the chat."))]),
            ]
            context.insert(thread)
            try? context.save()
            AppRouter.shared.pendingThread = thread.id
        }
        // DECKHAND_SEED_DEPLOYLINK=<app>: opens that app as a tapped site-check push would.
        if let app = env["DECKHAND_SEED_DEPLOYLINK"] { AppRouter.shared.pendingDeploy = AppRouter.DeployLink(server: server.id, app: app) }
        // DECKHAND_SEED_WEBREPLY=1: a finished own-key task whose reply searched the web (sources shown).
        if env["DECKHAND_SEED_WEBREPLY"] == "1" {
            let thread = ChatThread(server: server, workingDirectory: "~")
            thread.id = UUID(uuidString: "00000000-0000-0000-0000-00000000e3b1")!
            thread.title = "What changed in nginx 1.29?"
            let use: JSONValue = ["type": "server_tool_use", "id": "srvtoolu_1", "name": "web_search", "input": ["query": "nginx 1.29 changes"]]
            let result: JSONValue = ["type": "web_search_tool_result", "tool_use_id": "srvtoolu_1", "content": [
                ["type": "web_search_result", "title": "Changes with nginx 1.29", "url": "https://nginx.org/en/CHANGES", "encrypted_content": "x"],
                ["type": "web_search_result", "title": "nginx news", "url": "https://nginx.org/", "encrypted_content": "y"],
            ]]
            thread.messages = [
                .user(thread.title),
                Message(role: .assistant, blocks: [.opaque(provider: "anthropic", value: use), .opaque(provider: "anthropic", value: result),
                                                    .text("1.29 adds HTTP/3 fixes and a new `ssl_certificate_cache` directive. Your server runs 1.24, so none of it applies yet.")]),
            ]
            context.insert(thread)
            try? context.save()
            AppRouter.shared.pendingThread = thread.id
        }
        // DECKHAND_SEED_SHARE=<text>: something shared to the seeded server, as the share extension leaves it (with a picture).
        if let text = env["DECKHAND_SEED_SHARE"] {
            let size = CGSize(width: 120, height: 80)
            let picture = UIGraphicsImageRenderer(size: size).image { ctx in UIColor.systemOrange.setFill(); ctx.fill(CGRect(origin: .zero, size: size)) }.jpegData(compressionQuality: 0.8) ?? Data()
            try? ShareInbox.put(ShareInbox.Item(server: server.id, serverName: server.displayName, engine: "ownKey", text: text), images: [picture])
        }
        // DECKHAND_SEED_EMPTYTASK=1: a new, empty own-key task on the seeded server, opened at launch.
        if env["DECKHAND_SEED_EMPTYTASK"] == "1" {
            let thread = ChatThread(server: server, workingDirectory: "~")
            thread.id = UUID(uuidString: "00000000-0000-0000-0000-00000000e321")!
            thread.title = "New task"
            context.insert(thread)
            try? context.save()
            AppRouter.shared.pendingThread = thread.id
        }
        // DECKHAND_SEED_A2UI_REPLY=<reply>: a finished Codex task whose reply holds ```a2ui view blocks
        // (DECKHAND_SEED_A2UI_ENGINE=<engine raw value> picks another engine, e.g. claudeCode).
        if let reply = env["DECKHAND_SEED_A2UI_REPLY"] {
            let thread = ChatThread(server: server, workingDirectory: "~")
            thread.id = UUID(uuidString: "00000000-0000-0000-0000-00000000a2a2")!
            thread.engineRaw = (env["DECKHAND_SEED_A2UI_ENGINE"].flatMap(Engine.init(rawValue:)) ?? .codex).rawValue
            thread.title = env["DECKHAND_SEED_A2UI_PROMPT"] ?? "Clean up /tmp"
            thread.messages = [.user(thread.title), Message(role: .assistant, blocks: [.text(reply)])]
            context.insert(thread)
            try? context.save()
            AppRouter.shared.pendingThread = thread.id
        }
        // DECKHAND_SEED_JUMP_TARGET="name|host|port": a second server with the same login, reached through the seeded one.
        if let raw = env["DECKHAND_SEED_JUMP_TARGET"] {
            let p = raw.split(separator: "|").map(String.init)
            if p.count == 3 {
                let target = Server(name: p[0], host: p[1], port: Int(p[2]) ?? 22, username: user,
                                    authKind: env["DECKHAND_SEED_PASSWORD"] != nil ? .password : .key)
                target.jumpHostID = server.id
                context.insert(target)
                Keychain.set(key, for: target.secretAccount)
                try? context.save()
            }
        }
        // DECKHAND_SEED_SUDO_PASSWORD=<password>: the seeded server's sudo password for this session (no prompt in recordings).
        if let sudo = env["DECKHAND_SEED_SUDO_PASSWORD"] { RootAccess.shared.setPassword(sudo, for: server) }
        // DECKHAND_SEED_LOCAL_MODEL=<model>: the OpenAI-compatible provider points at that model on the seeded server.
        if let local = env["DECKHAND_SEED_LOCAL_MODEL"] {
            UserDefaults.standard.set(ServerModelURL.make(serverID: server.id).absoluteString, forKey: "provider.custom.baseURL")
            UserDefaults.standard.set(local, forKey: "provider.custom.model")
        }
    }

    static let sampleDiagnostic = #"""
    {"timeStampBegin":"2026-11-12 22:00:00","timeStampEnd":"2026-11-12 22:59:00",
     "crashDiagnostics":[{"diagnosticMetaData":{"appVersion":"1.2","appBuildVersion":"4","exceptionType":6,"signal":5,
       "osVersion":"iPhone OS 26.1 (23B85)","deviceType":"iPhone17,1","terminationReason":"Namespace SIGNAL, Code 5 Trace/BPT trap: 5"},
       "callStackTree":{"callStackPerThread":true,"callStacks":[{"threadAttributed":true,"callStackRootFrames":[
         {"binaryName":"Deckhand","offsetIntoBinaryTextSegment":123456,"subFrames":[{"binaryName":"Deckhand","offsetIntoBinaryTextSegment":120000,
           "subFrames":[{"binaryName":"SwiftUI","offsetIntoBinaryTextSegment":99}]}]}]}]}}],
     "hangDiagnostics":[{"diagnosticMetaData":{"appVersion":"1.2","appBuildVersion":"4","osVersion":"iPhone OS 26.1 (23B85)",
       "deviceType":"iPhone17,1","hangDuration":"3.4 sec"}}]}
    """#

    @MainActor
    static func runIntent(_ spec: String) async {
        let out = FileManager.default.temporaryDirectory.appending(path: "intent-result.txt")
        do {
            guard let entity = try ServerQuery().allEntities().first else { throw IntentError.serverGone }
            var text = ""
            if spec == "status" {
                var intent = ServerStatusIntent(); intent.server = entity
                let r = try await intent.perform()
                text = r.value ?? ""
            } else if spec.hasPrefix("run:") {
                var intent = RunCommandIntent(); intent.server = entity; intent.command = String(spec.dropFirst(4))
                let r = try await intent.perform()
                text = r.value ?? ""
            }
            try ("OK " + text).write(to: out, atomically: true, encoding: .utf8)
        } catch {
            try? ("ERROR \(error)").write(to: out, atomically: true, encoding: .utf8)
        }
    }
}

extension DebugSeed {
    /// Draws the app's windows into a PNG (DECKHAND_SNAPSHOT; Mac screenshots without screen-recording permission).
    @MainActor static func snapshot(to url: URL) {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).filter { !$0.isHidden }
        guard let main = windows.max(by: { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }) else { return }
        let renderer = UIGraphicsImageRenderer(bounds: main.bounds)
        let image = renderer.image { _ in for w in windows where w.windowScene == main.windowScene { w.drawHierarchy(in: w.frame, afterScreenUpdates: false) } }
        try? image.pngData()?.write(to: url, options: .atomic)
    }
}
#endif
