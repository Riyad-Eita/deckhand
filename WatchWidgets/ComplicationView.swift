import SwiftUI
import WidgetKit

/// The watch face complication: how many tasks run and how many wait for you, from the list the watch app last got.
struct StatusEntry: TimelineEntry {
    let date: Date
    let summary: WatchTasks.Summary
    /// The task waiting for you, or else the one running longest.
    let top: WatchTask?
}

struct StatusProvider: TimelineProvider {
    func placeholder(in context: Context) -> StatusEntry {
        StatusEntry(date: Date(), summary: .init(running: 1, waiting: 1), top: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (StatusEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : current())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<StatusEntry>) -> Void) {
        // The watch app reloads the timeline whenever the iPhone sends news; this is only a fallback.
        completion(Timeline(entries: [current()], policy: .after(Date().addingTimeInterval(30 * 60))))
    }

    private func current() -> StatusEntry {
        let saved = UserDefaults(suiteName: "group.de.fs223.deckhand")?.dictionary(forKey: "watch.context") ?? [:]
        let tasks = WatchTasks.ordered(WatchTasks.tasks(from: saved))
        // A list older than a day is from a session that ended without saying so.
        let fresh = WatchTasks.sent(from: saved).map { Date().timeIntervalSince($0) < 86_400 } ?? false
        let shown = fresh ? tasks : []
        return StatusEntry(date: Date(), summary: WatchTasks.summary(shown), top: shown.first)
    }
}

struct ComplicationView: View {
    @Environment(\.widgetFamily) private var environmentFamily
    let entry: StatusEntry
    /// Set only by the debug gallery in the watch app (outside a widget the family can't be set).
    var previewFamily: WidgetFamily?
    private var family: WidgetFamily { previewFamily ?? environmentFamily }

    private var waiting: Bool { entry.summary.waiting > 0 }

    var body: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Image(systemName: waiting ? "hand.raised.fill" : "terminal").font(.system(size: 13, weight: .semibold))
                    Text("\(waiting ? entry.summary.waiting : entry.summary.running)")
                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                }
            }
            .widgetAccentable()
        case .accessoryInline:
            Text(line)
        case .accessoryCorner:
            Image(systemName: waiting ? "hand.raised.fill" : "terminal")
                .font(.title3)
                .widgetLabel(line)
        default:
            VStack(alignment: .leading, spacing: 1) {
                Label("Deckhand", systemImage: waiting ? "hand.raised.fill" : "terminal")
                    .font(.headline).widgetAccentable()
                Text(line).font(.footnote)
                if let top = entry.top {
                    Text(top.title).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var line: String {
        let s = entry.summary
        if s.isEmpty { return String(localized: "No tasks running") }
        if s.waiting > 0 && s.running > 0 { return String(localized: "\(s.waiting) waiting · \(s.running) running") }
        if s.waiting > 0 { return String(localized: "\(s.waiting) waiting for you") }
        return String(localized: "\(s.running) running")
    }
}
