import SwiftUI

@main
struct DeckhandWatchApp: App {
    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if ProcessInfo.processInfo.environment["DECKHAND_WIDGET_PREVIEW"] == "1" {
                ComplicationGallery()
            } else {
                NavigationStack { TasksView() }
            }
            #else
            NavigationStack { TasksView() }
            #endif
        }
    }
}

/// Running tasks from the iPhone: the ones waiting for you first, with Allow / Deny right there.
struct TasksView: View {
    private var store: WatchStore { .shared }

    var body: some View {
        Group {
            if store.tasks.isEmpty {
                ContentUnavailableView {
                    Label("No tasks running", systemImage: "checkmark.circle")
                } description: {
                    Text("Tasks you start in Deckhand on your iPhone show up here.")
                }
            } else {
                List {
                    if let problem = store.problem {
                        Label(problem, systemImage: "iphone.slash")
                            .font(.footnote).foregroundStyle(.orange)
                            .listRowBackground(Color.clear)
                    }
                    ForEach(store.tasks) { task in
                        TaskRow(task: task, sending: store.sending.contains(task.id))
                    }
                    if let updated = store.updated {
                        Text("Updated \(updated, format: .dateTime.hour().minute())")
                            .font(.footnote).foregroundStyle(.secondary)
                            .listRowBackground(Color.clear)
                    }
                }
            }
        }
        .navigationTitle("Deckhand")
    }
}

struct TaskRow: View {
    let task: WatchTask
    let sending: Bool
    private var store: WatchStore { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: symbol).foregroundStyle(tint).font(.footnote)
                Text(task.server).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
                Text(task.started, style: .timer).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
            }
            Text(task.title).font(.headline).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            if !task.step.isEmpty {
                Text(task.step)
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(task.phase == .approval ? .primary : .secondary)
                    .lineLimit(task.phase == .approval ? 6 : 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(task.phase == .approval ? 6 : 0)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(task.phase == .approval ? Color.white.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            if task.phase == .approval { buttons }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("watch.task.\(task.title)")
    }

    @ViewBuilder
    private var buttons: some View {
        if sending {
            HStack { ProgressView(); Text("Sending…").font(.footnote) }
        } else {
            if task.risky {
                Label("Check this one on your iPhone", systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote).foregroundStyle(.orange)
            }
            // No buttons until the watch knows which approval it shows: answers name it.
            if task.approval != nil {
                HStack(spacing: 6) {
                    Button(role: .destructive) { store.answer(.deny, task) } label: { Text("Deny").frame(maxWidth: .infinity) }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("watch.deny")
                    if task.canAllowOnWatch {
                        Button { store.answer(.allow, task) } label: { Text("Allow").frame(maxWidth: .infinity) }
                            .tint(.accentColor)
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("watch.allow")
                    }
                }
            }
        }
    }

    private var symbol: String {
        switch task.phase {
        case .approval: "hand.raised.fill"
        case .waiting: "hourglass"
        case .running: "circle.dotted"
        case .done: "checkmark.circle.fill"
        case .failed: "xmark.octagon.fill"
        }
    }

    private var tint: Color {
        switch task.phase {
        case .approval: .orange
        case .failed: .red
        case .done: .green
        default: .accentColor
        }
    }
}

#if DEBUG
import WidgetKit

/// DECKHAND_WIDGET_PREVIEW=1: the complication's faces with demo numbers, to check them without a watch face.
struct ComplicationGallery: View {
    private let busy = StatusEntry(date: Date(), summary: .init(running: 2, waiting: 1),
                                   top: WatchTask(id: UUID(), title: "Fix the 502 on the shop", server: "web-1", phase: .approval, step: "", started: Date()))
    private let calm = StatusEntry(date: Date(), summary: .init(running: 1, waiting: 0), top: nil)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    ComplicationView(entry: busy, previewFamily: .accessoryCircular).frame(width: 50, height: 50)
                    ComplicationView(entry: calm, previewFamily: .accessoryCircular).frame(width: 50, height: 50)
                }
                ComplicationView(entry: busy, previewFamily: .accessoryRectangular).frame(width: 180, height: 60)
                ComplicationView(entry: StatusEntry(date: Date(), summary: .init(running: 0, waiting: 0), top: nil), previewFamily: .accessoryRectangular)
                    .frame(width: 180, height: 60)
                ComplicationView(entry: busy, previewFamily: .accessoryInline)
            }
            .padding(.horizontal, 4)
        }
    }
}
#endif
