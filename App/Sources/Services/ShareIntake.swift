import DeckhandCore
import Foundation
import SwiftData

/// Picks up what was shared to Deckhand (share extension): each item becomes a task on its server that starts with
/// the shared text and pictures; the newest one opens.
@MainActor
enum ShareIntake {
    static func process(_ context: ModelContext) {
        let items = ShareInbox.takeAll()
        guard !items.isEmpty else { return }
        let servers = (try? context.fetch(FetchDescriptor<Server>())) ?? []
        var last: UUID?
        for (item, images) in items {
            guard let server = servers.first(where: { $0.id == item.server }) else { continue }
            let engine = Engine(rawValue: item.engine) ?? .ownKey
            let thread = ChatThread(server: server, workingDirectory: "~", engine: engine)
            thread.title = String((item.text.isEmpty ? String(localized: "Shared pictures") : item.text).prefix(60))
            context.insert(thread)
            let text = item.text.isEmpty ? String(localized: "What do you see here?") : item.text
            PendingPrompt.set(text, for: thread.id, images: images)
            last = thread.id
        }
        try? context.save()
        if let last { AppRouter.shared.pendingThread = last }
    }
}
