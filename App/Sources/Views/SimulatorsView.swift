import DeckhandCore
import SwiftData
import SwiftUI

/// Xcode → Simulators: the Mac's iOS simulators; screenshots of the running ones to look at, share or hand to the
/// agent.
struct SimulatorsView: View {
    let server: Server
    private var connections: Connections { .shared }
    @Environment(\.modelContext) private var context
    @State private var devices: [Simulators.Device]?
    @State private var shots: [Shot] = []
    @State private var busy: String?
    @State private var error: String?
    @State private var showing: Shot?
    @State private var openTask: ChatThread?
    @State private var makingStoreAssets = false

    struct Shot: Identifiable, Hashable {
        let id = UUID()
        let device: Simulators.Device
        let png: Data
        let date = Date()
    }

    var body: some View {
        List {
            if let error { ProblemView(message: error, compact: true) }
            if let busy { HStack { ProgressView(); Text(busy).foregroundStyle(.secondary) } }
            if !shots.isEmpty {
                Section("Screenshots") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(shots) { s in
                                Button { showing = s } label: {
                                    VStack(spacing: 4) {
                                        if let ui = UIImage(data: s.png) {
                                            Image(uiImage: ui).resizable().scaledToFit().frame(height: 220)
                                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.hairline))
                                        }
                                        Text(s.device.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("sim.shot.\(s.device.name)")
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            if let devices {
                let booted = devices.filter(\.booted)
                Section {
                    if booted.isEmpty { Text("No simulator is running. Start one below.").foregroundStyle(.secondary) }
                    ForEach(booted) { d in
                        Button { Task { await screenshot([d]) } } label: { row(d, symbol: "camera") }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("sim.booted.\(d.name)")
                            .swipeActions { Button("Shut Down") { Task { await run(Simulators.shutdownCommand(d.udid), String(localized: "Shutting down…")) } } }
                    }
                    if booted.count > 1 {
                        Button { Task { await screenshot(booted) } } label: { Label("Screenshot all running", systemImage: "camera.on.rectangle") }
                    }
                } header: { Text("Running") } footer: { Text("Tap a simulator to take a screenshot.") }
                Section("Start a simulator") {
                    ForEach(devices.filter { !$0.booted }.prefix(25)) { d in
                        Button { Task { await run(Simulators.bootCommand(d.udid), String(localized: "Starting \(d.name)…")) } } label: { row(d, symbol: "play") }
                            .buttonStyle(.plain)
                    }
                }
            } else if error == nil {
                HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
            }
        }
        .navigationTitle("Simulators")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !shots.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button { makingStoreAssets = true } label: { Label("Store images", systemImage: "photo.on.rectangle.angled") }
                        .accessibilityIdentifier("sim.store")
                }
            }
        }
        .navigationDestination(isPresented: $makingStoreAssets) {
            StoreAssetsView(sources: shots.reversed().map { StoreAssetsView.Source(device: $0.device.name, png: $0.png) })
        }
        .task { await load() }
        .refreshable { await load() }
        .sheet(item: $showing) { s in ShotSheet(shot: s, ask: { ask(about: s) }) }
        .navigationDestination(item: $openTask) { AgentChatView(thread: $0, server: server) }
    }

    private func row(_ d: Simulators.Device, symbol: String) -> some View {
        HStack {
            Image(systemName: d.name.hasPrefix("iPad") ? "ipad" : "iphone").foregroundStyle(.secondary).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(d.name).foregroundStyle(.primary)
                Text(d.runtime).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: symbol).foregroundStyle(Theme.accent)
        }
        .contentShape(Rectangle())
    }

    private func load() async {
        #if DEBUG
        if SimulatorDemo.enabled { devices = SimulatorDemo.devices; return }
        #endif
        do {
            let conn = try await connections.connection(for: server)
            devices = Simulators.parse(try await conn.run(Simulators.listCommand, timeout: .seconds(60)).stdout)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func screenshot(_ list: [Simulators.Device]) async {
        busy = String(localized: "Taking screenshots…")
        defer { busy = nil }
        for d in list {
            #if DEBUG
            if SimulatorDemo.enabled { shots.insert(Shot(device: d, png: SimulatorDemo.png(d)), at: 0); continue }
            #endif
            do {
                let conn = try await connections.connection(for: server)
                let out = try await conn.run(Simulators.screenshotCommand(d.udid) ?? "false", timeout: .seconds(90)).stdout
                if let png = Simulators.parseScreenshot(out) {
                    shots.insert(Shot(device: d, png: png), at: 0)
                } else {
                    error = String(localized: "The Mac couldn't take a screenshot of \(d.name).")
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
        if list.count == 1, let first = shots.first { showing = first }
    }

    private func run(_ command: String?, _ label: String) async {
        guard let command else { return }
        busy = label
        defer { busy = nil }
        do {
            let conn = try await connections.connection(for: server)
            _ = try await conn.run(command, timeout: .seconds(180))
        } catch {
            self.error = error.localizedDescription
        }
        await load()
    }

    /// A new task with your own key that sees the screenshot (the model looks at the picture itself).
    private func ask(about s: Shot) {
        showing = nil
        let thread = ChatThread(server: server, workingDirectory: server.recentDirectories.first ?? server.workingDirectory, engine: .ownKey)
        thread.title = String(localized: "\(s.device.name) screenshot")
        context.insert(thread)
        PendingPrompt.setDraft(String(localized: "This is my app in the \(s.device.name) simulator (\(s.device.runtime)). "), for: thread.id)
        if let jpeg = ImagePrep.jpeg(s.png) { PendingPrompt.setDraftImages([jpeg], for: thread.id) }
        openTask = thread
    }
}

private struct ShotSheet: View {
    let shot: SimulatorsView.Shot
    let ask: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                if let ui = UIImage(data: shot.png) {
                    Image(uiImage: ui).resizable().scaledToFit().padding()
                        .accessibilityLabel(Text("Screenshot of \(shot.device.name)"))
                }
            }
            .navigationTitle(shot.device.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    if let ui = UIImage(data: shot.png) {
                        ShareLink(item: Image(uiImage: ui), preview: SharePreview(shot.device.name, image: Image(uiImage: ui)))
                    }
                }
                ToolbarItem(placement: .bottomBar) {
                    Button { ask() } label: { Label("Ask the agent about it", systemImage: "sparkles") }
                        .disabled(!AppSettings.shared.isConfigured)
                        .accessibilityIdentifier("sim.ask")
                }
            }
        }
    }
}

#if DEBUG
/// DECKHAND_SEED_SIMULATORS=1: a Mac with two running simulators and a drawn stand-in screenshot (no Mac needed).
enum SimulatorDemo {
    static var enabled: Bool { ProcessInfo.processInfo.environment["DECKHAND_SEED_SIMULATORS"] == "1" }
    static let devices = [
        Simulators.Device(udid: "44444444-4444-4444-4444-444444444444", name: "iPhone 18 Pro", runtime: "iOS 27.2", booted: true),
        Simulators.Device(udid: "22222222-2222-2222-2222-222222222222", name: "iPad Pro 13-inch (M5)", runtime: "iOS 27.2", booted: true),
        Simulators.Device(udid: "33333333-3333-3333-3333-333333333333", name: "iPhone 18", runtime: "iOS 27.2", booted: false),
    ]
    @MainActor static func png(_ d: Simulators.Device) -> Data {
        let size = d.name.hasPrefix("iPad") ? CGSize(width: 600, height: 800) : CGSize(width: 393, height: 852)
        return UIGraphicsImageRenderer(size: size).pngData { ctx in
            UIColor.systemBackground.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
            UIColor.systemBlue.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: size.width, height: 140))
            let text = NSAttributedString(string: "Weather Lab", attributes: [.font: UIFont.boldSystemFont(ofSize: 34), .foregroundColor: UIColor.white])
            text.draw(at: CGPoint(x: 24, y: 70))
        }
    }
}
#endif
