import DeckhandCore
import SwiftUI

/// A temporary webhook URL on this server: see every request live and replay it to a local service.
struct WebhookInspectorView: View {
    let server: Server
    @State private var port = "8787"
    @State private var token: String?
    @State private var running = false
    @State private var requests: [WebhookInspector.Request] = []
    @State private var error: String?
    @State private var busy = false
    @State private var copied = false

    private var key: String { "webhooks.\(server.id.uuidString)" }
    private var url: String? { token.map { "http://\(server.host):\(port)/\($0)/" } }

    var body: some View {
        List {
            if let error { ProblemView(message: error, compact: true) }
            if let token, running, let url {
                Section {
                    Text(url).font(Theme.monoSmall).textSelection(.enabled).accessibilityIdentifier("webhook.url")
                    HStack {
                        Button(copied ? "Copied" : "Copy URL") { UIPasteboard.general.string = url; copied = true }
                        Spacer()
                        ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
                    }
                    .buttonStyle(.borderless)
                } header: { Text("Send webhooks to") } footer: {
                    Text("Only this secret path answers; everything else gets 404. It stops by itself after an hour. If a firewall is on, allow port \(port) (Security → Firewall).")
                }
                Section {
                    if requests.isEmpty {
                        HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Waiting for the first request…").foregroundStyle(.secondary) }
                    }
                    ForEach(requests.reversed()) { r in
                        NavigationLink { WebhookRequestView(server: server, request: r) } label: { row(r) }
                            .accessibilityIdentifier("webhook.request.\(r.id)")
                    }
                } header: { Text("Requests") }
                Section {
                    Button("Stop", role: .destructive) { Task { await stop(token) } }.disabled(busy)
                }
            } else {
                Section {
                    TextField("Port", text: $port).keyboardType(.numberPad).font(.body.monospacedDigit())
                    Button { Task { await start() } } label: {
                        HStack { Text("Start a webhook URL"); if busy { Spacer(); ProgressView() } }
                    }
                    .disabled(busy || Int(port).map { !(1024...65535).contains($0) } ?? true)
                    .accessibilityIdentifier("webhook.start")
                } footer: {
                    Text("Deckhand starts a small receiver on this server (python3, no root). Point GitHub, Stripe or any service at the URL and watch what arrives.")
                }
            }
        }
        .navigationTitle("Webhook inspector")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            #if DEBUG
            // DECKHAND_SEED_WEBHOOK=<log lines>: a running receiver with these requests (no server, no polling).
            if let seed = ProcessInfo.processInfo.environment["DECKHAND_SEED_WEBHOOK"] {
                token = "0123456789abcdef01234567"; running = true
                requests = WebhookInspector.parse("@@running\n" + seed, firstID: 0).requests
                return
            }
            #endif
            if let saved = UserDefaults.standard.dictionary(forKey: key), let t = saved["token"] as? String, let p = saved["port"] as? String {
                token = t; port = p; running = true
            }
            while !Task.isCancelled {
                if let token, running { await poll(token) }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func row(_ r: WebhookInspector.Request) -> some View {
        HStack(spacing: 10) {
            Text(r.method).font(Theme.monoSmall.weight(.semibold)).foregroundStyle(Theme.accent).frame(width: 58, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(r.path + (r.query.isEmpty ? "" : "?" + r.query)).font(Theme.monoSmall).lineLimit(1)
                Text("\(r.time, format: .dateTime.hour().minute().second()) · \(r.size.formatted(.byteCount(style: .file)))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func run(_ cmd: String) async throws -> String {
        try await Connections.shared.connection(for: server).run(cmd, timeout: .seconds(20)).stdout
    }

    private func start() async {
        guard let p = Int(port) else { return }
        busy = true; error = nil
        defer { busy = false }
        let t = WebhookInspector.makeToken()
        do {
            let out = try await run(WebhookInspector.startCommand(port: p, token: t) ?? "")
            if out.contains("@@busy") { error = String(localized: "Port \(port) is already in use on this server. Pick another one."); return }
            guard out.contains("@@started") else { error = String(localized: "The receiver didn't start (it needs python3)."); return }
            token = t; running = true; requests = []
            UserDefaults.standard.set(["token": t, "port": port], forKey: key)
        } catch { self.error = error.localizedDescription }
    }

    private func poll(_ t: String) async {
        guard let cmd = WebhookInspector.readCommand(token: t, skip: requests.count), let out = try? await run(cmd) else { return }
        let read = WebhookInspector.parse(out, firstID: requests.count)
        if !read.requests.isEmpty { withAnimation(.snappy) { requests += read.requests } }
        if !read.running { running = false; token = nil; UserDefaults.standard.removeObject(forKey: key) }
    }

    private func stop(_ t: String) async {
        busy = true; defer { busy = false }
        _ = try? await run(WebhookInspector.stopCommand(token: t) ?? "")
        running = false; token = nil; requests = []
        UserDefaults.standard.removeObject(forKey: key)
    }
}

/// One request: headers, body (pretty JSON when it is JSON) and replay to a local service.
private struct WebhookRequestView: View {
    let server: Server
    let request: WebhookInspector.Request
    @State private var target = ""
    @State private var result: String?
    @State private var replaying = false

    var body: some View {
        List {
            Section {
                LabeledContent("Method", value: request.method)
                LabeledContent("Path") { Text(request.path + (request.query.isEmpty ? "" : "?" + request.query)).font(Theme.monoSmall) }
                LabeledContent("Received") { Text(request.time, format: .dateTime.hour().minute().second()) }
            }
            Section("Headers") {
                ForEach(Array(request.headers.enumerated()), id: \.offset) { _, h in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(h.0).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Text(h.1).font(Theme.monoSmall).textSelection(.enabled)
                    }
                }
            }
            Section("Body") {
                if let b = request.body, !b.isEmpty {
                    ScrollView(.horizontal) { Text(WebhookInspector.pretty(b)).font(Theme.monoSmall).textSelection(.enabled) }
                } else if request.size > 0 {
                    Text("\(request.size.formatted(.byteCount(style: .file))) of binary data").foregroundStyle(.secondary)
                } else { Text("Empty").foregroundStyle(.secondary) }
            }
            Section {
                TextField("http://127.0.0.1:3000/hooks", text: $target).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .font(Theme.monoSmall).accessibilityIdentifier("webhook.target")
                Button { Task { await replay() } } label: { HStack { Text("Replay"); if replaying { Spacer(); ProgressView() } } }
                    .disabled(replaying || WebhookInspector.replayCommand(request, to: target) == nil)
                if let result { Text(result).font(.footnote).foregroundStyle(.secondary) }
            } header: { Text("Replay on this server") } footer: {
                Text("Sends the same method, headers and body to a service on this server, e.g. the app you are building.")
            }
        }
        .navigationTitle("\(request.method) \(request.path)")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if target.isEmpty { target = "http://127.0.0.1:3000" + request.path } }
    }

    private func replay() async {
        guard let cmd = WebhookInspector.replayCommand(request, to: target) else { return }
        replaying = true; defer { replaying = false }
        do {
            let out = try await Connections.shared.connection(for: server).run(cmd, timeout: .seconds(30))
            if let code = WebhookInspector.replayCode(out.stdout), code > 0 { result = String(localized: "Answered with HTTP \(code).") }
            else { result = String(localized: "No answer: \(out.stderr.trimmingCharacters(in: .whitespacesAndNewlines))") }
        } catch { result = error.localizedDescription }
    }
}
