import Charts
import DeckhandCore
import SwiftUI
import WidgetKit

/// Downloads and proceeds of the last 30 days from App Store Connect's daily sales reports: totals, a daily or weekly
/// chart, per app and per country. Also feeds the home-screen widget.
struct AppStoreSalesView: View {
    @State private var account = AppStoreAccount.shared
    @AppStorage("asc.vendorNumber") private var vendor = ""
    @State private var draftVendor = ""
    @State private var summary: AppStoreSales.Summary?
    @State private var weekly = false
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        List {
            if let error { ProblemView(message: error, compact: true) }
            if vendor.isEmpty {
                Section {
                    TextField("Vendor number", text: $draftVendor).keyboardType(.numberPad).font(.body.monospacedDigit())
                        .accessibilityIdentifier("sales.vendor")
                    Button("Show sales") { vendor = draftVendor.trimmingCharacters(in: .whitespaces); Task { await load() } }
                        .disabled(draftVendor.isEmpty || !draftVendor.allSatisfy(\.isNumber))
                } footer: {
                    Text("Your vendor number is in App Store Connect under Payments and Financial Reports (top left). The API key needs access to Sales and Trends (Admin, Finance or Sales role).")
                }
            } else if let s = summary {
                Section {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.downloads.formatted()).font(.largeTitle.weight(.bold)).monospacedDigit().accessibilityIdentifier("sales.downloads")
                            Text("Downloads · 30 days").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(s.proceeds.formatted(.currency(code: s.currency))).font(.title3.weight(.semibold)).monospacedDigit()
                            Text("Proceeds").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Picker("Chart", selection: $weekly) { Text("Daily").tag(false); Text("Weekly").tag(true) }.pickerStyle(.segmented)
                    Chart(weekly ? AppStoreSales.weekly(s.days) : s.days) { d in
                        BarMark(x: .value("Day", d.day, unit: weekly ? .weekOfYear : .day), y: .value("Downloads", d.downloads))
                            .foregroundStyle(Theme.accent.gradient).cornerRadius(2)
                    }
                    .frame(height: 170)
                    .accessibilityLabel("Downloads per \(weekly ? String(localized: "week") : String(localized: "day"))")
                }
                Section("Apps") {
                    ForEach(s.apps) { a in row(a.name, a.downloads, a.proceeds, s.currency) }
                }
                Section("Countries") {
                    ForEach(s.countries.prefix(10)) { c in row(flag(c.id) + " " + (Locale.current.localizedString(forRegionCode: c.id) ?? c.id), c.downloads, c.proceeds, s.currency) }
                }
                Section {
                    Button("Change vendor number") { draftVendor = vendor; vendor = ""; summary = nil }
                } footer: { Text("Downloads are first-time downloads (no updates). Proceeds are in \(s.currency); sales in other currencies are left out of the total. Apple publishes each day's report the next morning.") }
            } else if loading || error == nil {
                HStack(spacing: 10) { Spacer(); ProgressView(); Text("Reading 30 daily reports…").foregroundStyle(.secondary); Spacer() }
                    .listRowBackground(Color.clear)
            }
        }
        .navigationTitle("Sales and downloads")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task {
            var seeded = false
            #if DEBUG
            seeded = ProcessInfo.processInfo.environment["DECKHAND_SEED_SALES"] != nil
            #endif
            if summary == nil && (!vendor.isEmpty || seeded) { await load() }
        }
    }

    private func row(_ name: String, _ downloads: Int, _ proceeds: Double, _ currency: String) -> some View {
        HStack {
            Text(name).lineLimit(1)
            Spacer()
            Text(downloads.formatted()).monospacedDigit()
            if proceeds > 0 { Text(proceeds.formatted(.currency(code: currency).precision(.fractionLength(0)))).foregroundStyle(.secondary).monospacedDigit() }
        }
    }

    private func flag(_ code: String) -> String {
        guard code.count == 2 else { return "🌐" }
        return String(code.uppercased().unicodeScalars.compactMap { UnicodeScalar(127_397 + $0.value) }.map(Character.init))
    }

    private func load() async {
        loading = true; defer { loading = false }
        error = nil
        var rows: [AppStoreSales.Row] = []
        #if DEBUG
        if let seed = ProcessInfo.processInfo.environment["DECKHAND_SEED_SALES"] {
            if vendor.isEmpty { vendor = "85000000" }
            rows = AppStoreSales.parse(seed)
            finish(rows); return
        }
        #endif
        guard let client = account.client else { error = String(localized: "Connect App Store Connect first."); return }
        let today = Date()
        let days = (1...30).compactMap { Calendar.current.date(byAdding: .day, value: -$0, to: today) }
        do {
            try await withThrowingTaskGroup(of: [AppStoreSales.Row].self) { g in
                var next = days.makeIterator(), running = 0
                func add() { if let d = next.next() { g.addTask { try await client.sales(vendor: vendor, day: d) }; running += 1 } }
                for _ in 0..<6 { add() }
                while running > 0, let r = try await g.next() { running -= 1; rows += r; add() }
            }
            finish(rows)
        } catch { self.error = error.localizedDescription }
    }

    private func finish(_ rows: [AppStoreSales.Row]) {
        let s = AppStoreSales.summarize(rows)
        summary = s
        let cutoff = Calendar.current.date(byAdding: .day, value: -7, to: Calendar.current.startOfDay(for: Date()))!
        let last7 = s.days.filter { $0.day >= cutoff }
        SalesSnapshot(updated: Date(), currency: s.currency, downloads7: last7.reduce(0) { $0 + $1.downloads },
                      proceeds7: last7.reduce(0) { $0 + $1.proceeds },
                      days: s.days.suffix(14).map { SalesSnapshot.Day(day: $0.day, downloads: $0.downloads) }).save()
        WidgetCenter.shared.reloadTimelines(ofKind: SalesSnapshot.widgetKind)
    }
}
