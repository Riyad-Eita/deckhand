import SwiftUI
import WidgetKit

@main
struct DeckhandComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "DeckhandStatus", provider: StatusProvider()) { entry in
            ComplicationView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Deckhand")
        .description("Running tasks and approvals waiting for you.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline, .accessoryCorner])
    }
}
