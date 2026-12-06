import DeckhandCore
import SwiftUI
import UserNotifications

/// Monthly budgets per cloud account and the alert when one is reached (checked here and in the background checks).
@MainActor
enum CostAlerts {
    static func budget(_ p: CloudProvider) -> Double { UserDefaults.standard.double(forKey: "cost.budget.\(p.rawValue)") }
    static func setBudget(_ v: Double, for p: CloudProvider) { UserDefaults.standard.set(v, forKey: "cost.budget.\(p.rawValue)") }
    static var anyBudget: Bool { CloudProvider.allCases.contains { budget($0) > 0 && CloudAccounts.client($0) != nil } }

    /// Notifies once per month and state (heading over, over).
    static func check(_ r: CloudCost.Report, now: Date = Date()) {
        let state = CloudCost.budget(r, limit: budget(r.provider))
        guard state != .fine else { return }
        let month = now.formatted(.iso8601.year().month())
        let key = "cost.alerted.\(r.provider.rawValue).\(month).\(state == .over ? "over" : "heading")"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        let money = { (v: Double) in v.formatted(.currency(code: r.currency)) }
        let content = UNMutableNotificationContent()
        content.title = state == .over ? String(localized: "\(r.provider.displayName) is over budget")
                                       : String(localized: "\(r.provider.displayName) is heading over budget")
        content.body = state == .over
            ? String(localized: "\(money(r.soFar)) so far this month; your budget is \(money(budget(r.provider))).")
            : String(localized: "At this rate the month costs \(money(r.monthly)); your budget is \(money(budget(r.provider))).")
        content.sound = Quiet.notificationSound
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: key, content: content, trigger: nil))
    }

    /// Background check: every connected account with a budget.
    static func checkAll() async {
        for p in CloudProvider.allCases where budget(p) > 0 {
            guard let c = CloudAccounts.client(p), let r = try? await c.costs() else { continue }
            check(r)
        }
    }
}

/// Cloud servers → Costs this month.
struct CloudCostView: View {
    @State private var reports: [CloudProvider: CloudCost.Report] = [:]
    @State private var errors: [CloudProvider: String] = [:]
    @State private var loading = true

    private var providers: [CloudProvider] { CloudProvider.allCases.filter { CloudAccounts.client($0) != nil } }

    var body: some View {
        List {
            if loading && reports.isEmpty { HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear) }
            ForEach(providers) { p in
                if let r = reports[p] {
                    ProviderCost(report: r)
                } else if let e = errors[p] {
                    Section(p.displayName) { ProblemView(message: e, compact: true) }
                }
            }
        }
        .navigationTitle("Costs this month")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        await withTaskGroup(of: (CloudProvider, Result<CloudCost.Report, Error>).self) { group in
            for p in providers {
                guard let c = CloudAccounts.client(p) else { continue }
                group.addTask { do { return (p, .success(try await c.costs())) } catch { return (p, .failure(error)) } }
            }
            for await (p, result) in group {
                switch result {
                case .success(let r): reports[p] = r; errors[p] = nil; CostAlerts.check(r)
                case .failure(let e): errors[p] = e.localizedDescription
                }
            }
        }
    }
}

private struct ProviderCost: View {
    let report: CloudCost.Report
    @State private var budgetText = ""
    @State private var budget: Double = 0

    private func money(_ v: Double) -> String { v.formatted(.currency(code: report.currency)) }

    var body: some View {
        Section {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(money(report.soFar)).font(.title2.monospacedDigit().weight(.semibold))
                    Text(report.actual ? "So far this month" : "So far this month (estimate)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(money(report.monthly)).font(.body.monospacedDigit())
                    Text("per month at this rate").font(.caption).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            LabeledContent("Monthly budget") {
                TextField("None", text: $budgetText)
                    .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    .onSubmit(save).onChange(of: budgetText) { save() }
                    .accessibilityIdentifier("cost.budget.\(report.provider.rawValue)")
            }
            switch CloudCost.budget(report, limit: budget) {
            case .over: Label("Over budget", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            case .heading: Label("Heading over budget at this rate", systemImage: "exclamationmark.circle").foregroundStyle(.orange)
            case .fine: EmptyView()
            }
            ForEach(report.items.prefix(8)) { i in
                LabeledContent(i.name, value: money(i.monthly))
            }
        } header: {
            Text(report.provider.displayName)
        } footer: {
            Text(report.actual ? "Billed usage from \(report.provider.displayName). A notification comes when the month passes the budget, or is about to."
                 : "\(report.provider.displayName) has no billing API: estimated from the list prices of what's in the account. A notification comes when the month passes the budget, or is about to.")
        }
        // Alerts for a changed budget once typing is done, not for every digit on the way.
        .onDisappear { CostAlerts.check(report) }
        .onAppear {
            budget = CostAlerts.budget(report.provider)
            budgetText = budget > 0 ? budget.formatted(.number.precision(.fractionLength(0...2))) : ""
        }
        if !report.unused.isEmpty {
            Section {
                ForEach(report.unused) { u in
                    HStack {
                        Image(systemName: u.kind.symbol).foregroundStyle(.orange).frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(u.name)
                            Text(u.kind.title).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let m = u.monthly { Text("\(money(m))/mo").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary) }
                    }
                }
            } header: {
                Text("Paid for, not used · \(report.provider.displayName)")
            } footer: {
                if report.unusedMonthly > 0 { Text("Removing these would save about \(money(report.unusedMonthly)) a month.") }
            }
        }
    }

    private func save() {
        let v = Double(budgetText.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)) ?? 0
        budget = max(0, v)
        CostAlerts.setBudget(budget, for: report.provider)
    }
}

extension CloudCost.Unused.Kind {
    var title: String {
        switch self {
        case .stoppedServer: String(localized: "Stopped server — still billed")
        case .detachedVolume: String(localized: "Volume not attached to a server")
        case .unassignedIP: String(localized: "IP address not assigned")
        }
    }
    var symbol: String {
        switch self {
        case .stoppedServer: "power"
        case .detachedVolume: "externaldrive.badge.xmark"
        case .unassignedIP: "network.slash"
        }
    }
}
