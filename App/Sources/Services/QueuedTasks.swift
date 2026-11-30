import DeckhandCore
import Foundation
import Network
import Observation
import SwiftData
import UIKit
import UserNotifications

/// Tasks written while offline (on a plane, in the subway): kept on the task and started on their own once the
/// server answers — when the network comes back, when the app opens, and in the background checks.
@MainActor
@Observable
final class QueuedTasks {
    static let shared = QueuedTasks()

    /// Whether this device has a network path at all.
    private(set) var isOnline = true
    private(set) var draining = false
    private let monitor = NWPathMonitor()

    func start() {
        #if DEBUG
        // DECKHAND_SEED_OFFLINE=1: act as if there were no network (UI tests).
        if ProcessInfo.processInfo.environment["DECKHAND_SEED_OFFLINE"] == "1" { isOnline = false; return }
        #endif
        monitor.pathUpdateHandler = { path in
            let online = path.status == .satisfied
            Task { @MainActor in
                let cameBack = online && !QueuedTasks.shared.isOnline
                QueuedTasks.shared.isOnline = online
                if cameBack { _ = await QueuedTasks.shared.drain() }
            }
        }
        monitor.start(queue: DispatchQueue(label: "deckhand.network"))
    }

    /// Keeps `text` on the task until its server can be reached.
    func queue(_ thread: ChatThread, _ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        thread.queuedPrompt = t
        thread.queuedAt = Date()
        if thread.messages.isEmpty { thread.title = String(t.prefix(60)) }
        try? thread.modelContext?.save()
        TaskNotifier.shared.requestPermission()
    }

    /// Takes the task back out of the queue; returns its text (for the composer).
    func cancel(_ thread: ChatThread) -> String? {
        let text = thread.queuedPrompt
        thread.queuedPrompt = nil
        thread.queuedAt = nil
        try? thread.modelContext?.save()
        return text
    }

    var hasQueued: Bool { !queuedThreads().isEmpty }
    /// Tasks started by the last drain (a background check keeps watching them).
    private(set) var lastStarted = 0

    private func queuedThreads() -> [ChatThread] {
        let context = DeckhandApp.container.mainContext
        return ((try? context.fetch(FetchDescriptor<ChatThread>())) ?? []).filter { $0.queuedPrompt != nil && $0.server != nil }
    }

    /// Starts the queued tasks whose server answers. In the background only server runs start (an own-key task's
    /// agent runs in the app). Returns whether tasks are still waiting.
    @discardableResult
    func drain(inBackground: Bool = false) async -> Bool {
        guard isOnline, !draining else { return hasQueued }
        draining = true
        defer { draining = false }
        let threads = queuedThreads()
        lastStarted = 0
        guard !threads.isEmpty else { return false }
        let byID = Dictionary(uniqueKeysWithValues: threads.map { ($0.id, $0) })
        let servers = Dictionary(threads.compactMap { t in t.server.map { ($0.id, $0) } }, uniquingKeysWith: { a, _ in a })
        let items = threads.map {
            TaskQueue.Item(id: $0.id, server: $0.server!.id, queuedAt: $0.queuedAt ?? $0.updatedAt,
                           needsApp: $0.engine == .ownKey && $0.serverRunCLI == nil)
        }
        lastStarted = await TaskQueue.drain(items, inBackground: inBackground, reachable: { id in
            guard let server = servers[id] else { return false }
            return (try? await Connections.shared.connection(for: server)) != nil
        }, start: { item in
            guard let thread = byID[item.id], let server = thread.server, let text = thread.queuedPrompt else { return false }
            let model = ChatModel.model(for: thread, server: server)
            guard !model.isRunning else { return false }
            if thread.engine == .ownKey && !AppSettings.shared.isConfigured { return false }   // would only fail
            thread.queuedPrompt = nil
            thread.queuedAt = nil
            model.send(text)
            notifyStarted(thread, server: server)
            return true
        }).count
        return hasQueued
    }

    private func notifyStarted(_ thread: ChatThread, server: Server) {
        guard UIApplication.shared.applicationState != .active || AppRouter.shared.visibleThread != thread.id else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Queued task started")
        content.body = String(localized: "\(thread.title) on \(server.displayName)")
        content.userInfo = ["thread": thread.id.uuidString]
        content.threadIdentifier = thread.id.uuidString
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "queued-\(thread.id)", content: content, trigger: nil))
    }
}
