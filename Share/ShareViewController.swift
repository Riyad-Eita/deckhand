import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications

/// The share sheet entry: text, links and pictures from any app become a task on a server.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let model = ShareModel(context: extensionContext)
        let host = UIHostingController(rootView: ShareView(model: model))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        Task { await model.load() }
    }
}

@MainActor
@Observable
final class ShareModel {
    let context: NSExtensionContext?
    var text = ""
    var images: [Data] = []
    var servers = ShareInbox.servers()
    var server: UUID?
    var engine = UserDefaults(suiteName: ServerSnapshots.appGroup)?.string(forKey: "share.engine") ?? "ownKey"
    var sent = false

    init(context: NSExtensionContext?) {
        self.context = context
        let last = UserDefaults(suiteName: ServerSnapshots.appGroup)?.string(forKey: "share.server").flatMap(UUID.init(uuidString:))
        server = servers.first { $0.id == last }?.id ?? servers.first?.id
    }

    /// Reads what was shared: plain text, a web link, pictures (made smaller).
    func load() async {
        var parts: [String] = []
        for item in (context?.inputItems as? [NSExtensionItem]) ?? [] {
            if let t = item.attributedContentText?.string, !t.isEmpty { parts.append(t) }
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                   let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL, !url.isFileURL {
                    parts.append(url.absoluteString)
                } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier), images.count < ShareInbox.maxImages,
                          let data = await Self.imageData(provider) {
                    images.append(data)
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                          let t = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
                    parts.append(t)
                }
            }
        }
        var seen = Set<String>()
        text = parts.filter { seen.insert($0).inserted }.joined(separator: "\n\n")
    }

    static func imageData(_ provider: NSItemProvider) async -> Data? {
        let raw: Data? = await withCheckedContinuation { c in
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in c.resume(returning: data) }
        }
        guard let raw, let image = UIImage(data: raw) else { return nil }
        let scale = min(1, 1568 / max(image.size.width, image.size.height))
        let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }.jpegData(compressionQuality: 0.8)
    }

    /// Hands the task to the app and lets the user know where it starts.
    func send() {
        guard let server, let entry = servers.first(where: { $0.id == server }) else { return }
        let defaults = UserDefaults(suiteName: ServerSnapshots.appGroup)
        defaults?.set(server.uuidString, forKey: "share.server")
        defaults?.set(engine, forKey: "share.engine")
        let item = ShareInbox.Item(server: server, serverName: entry.name, engine: engine, text: text.trimmingCharacters(in: .whitespacesAndNewlines))
        do { try ShareInbox.put(item, images: images) } catch { return }
        let note = UNMutableNotificationContent()
        note.title = String(localized: "Task for \(entry.name)")
        note.body = String(localized: "Tap to start it in Deckhand.")
        note.userInfo = ["link": "deckhand://share"]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: item.id.uuidString, content: note, trigger: nil))
        sent = true
        context?.completeRequest(returningItems: nil)
    }

    func cancel() { context?.cancelRequest(withError: CocoaError(.userCancelled)) }
}

struct ShareView: View {
    @Bindable var model: ShareModel

    var body: some View {
        NavigationStack {
            Form {
                if model.servers.isEmpty {
                    Section { Text("Open Deckhand once and add a server; then you can share to it.").foregroundStyle(.secondary) }
                } else {
                    Section {
                        Picker("Server", selection: $model.server) {
                            ForEach(model.servers) { Text($0.name).tag(UUID?.some($0.id)) }
                        }
                        Picker("Agent", selection: $model.engine) {
                            Text("Your key").tag("ownKey")
                            Text("Claude Code").tag("claudeCode")
                            Text("Codex").tag("codex")
                        }
                    }
                    Section("Task") {
                        TextField("What should happen with this?", text: $model.text, axis: .vertical).lineLimit(3...12)
                        if !model.images.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack {
                                    ForEach(Array(model.images.enumerated()), id: \.offset) { _, d in
                                        if let ui = UIImage(data: d) {
                                            Image(uiImage: ui).resizable().scaledToFill().frame(width: 64, height: 64).clipShape(RoundedRectangle(cornerRadius: 8))
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Deckhand")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.cancel() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Start task") { model.send() }
                        .disabled(model.server == nil || (model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && model.images.isEmpty))
                }
            }
        }
    }
}
