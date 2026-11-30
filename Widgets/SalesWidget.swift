import Charts
import SwiftUI
import WidgetKit

struct SalesEntry: TimelineEntry {
    let date: Date
    let snapshot: SalesSnapshot?
}

struct SalesProvider: TimelineProvider {
    static let sample = SalesSnapshot(updated: .now, currency: "EUR", downloads7: 214, proceeds7: 48.3,
        days: (0..<14).map { SalesSnapshot.Day(day: Calendar.current.date(byAdding: .day, value: $0 - 13, to: .now)!, downloads: [9, 14, 12, 20, 18, 11, 16, 22, 31, 27, 19, 35, 41, 38][$0]) })
    func placeholder(in context: Context) -> SalesEntry { SalesEntry(date: .now, snapshot: Self.sample) }
    func getSnapshot(in context: Context, completion: @escaping (SalesEntry) -> Void) {
        completion(SalesEntry(date: .now, snapshot: SalesSnapshot.load() ?? (context.isPreview ? Self.sample : nil)))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<SalesEntry>) -> Void) {
        completion(Timeline(entries: [SalesEntry(date: .now, snapshot: SalesSnapshot.load())], policy: .after(.now.addingTimeInterval(6 * 3600))))
    }
}

struct SalesWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: SalesSnapshot.widgetKind, provider: SalesProvider()) { entry in
            SalesWidgetView(entry: entry).containerBackground(.fill.tertiary, for: .widget)
                .widgetURL(URL(string: "deckhand://sales"))
        }
        .configurationDisplayName("Downloads")
        .description("Downloads and proceeds of your apps over the last 7 days, from App Store Connect.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct SalesWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SalesEntry

    var body: some View {
        if let s = entry.snapshot {
            HStack(alignment: .bottom, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Downloads · 7 days").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    Text(s.downloads7.formatted()).font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit()
                        .minimumScaleFactor(0.6).lineLimit(1)
                    Text(s.proceeds7.formatted(.currency(code: s.currency).precision(.fractionLength(0...2))))
                        .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Text(s.updated, format: .relative(presentation: .named)).font(.caption2).foregroundStyle(.tertiary)
                }
                if family == .systemMedium {
                    Chart(s.days, id: \.day) { d in
                        BarMark(x: .value("Day", d.day, unit: .day), y: .value("Downloads", d.downloads))
                            .foregroundStyle(Color.accentColor.gradient).cornerRadius(2)
                    }
                    .chartXAxis(.hidden).chartYAxis(.hidden)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: "chart.bar.fill").foregroundStyle(.secondary)
                Text("Open Sales in Deckhand once to see your downloads here.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
