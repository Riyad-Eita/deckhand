import Foundation

/// What the connected cloud accounts cost this month, and what is paid for but not used. DigitalOcean reports the
/// real month-to-date usage; Hetzner and Lightsail have no billing API, so their numbers are estimates from the
/// list prices of what runs in the account.
public enum CloudCost {
    public struct Item: Sendable, Hashable, Identifiable {
        public var id: String { name }
        public var name: String
        /// Per month at the list price.
        public var monthly: Double
    }

    public struct Unused: Sendable, Hashable, Identifiable {
        public enum Kind: String, Sendable { case stoppedServer, detachedVolume, unassignedIP }
        public var id: String { kind.rawValue + ":" + name }
        public var kind: Kind
        public var name: String
        /// What it costs per month, when known.
        public var monthly: Double?
    }

    public struct Report: Sendable, Hashable {
        public var provider: CloudProvider
        public var currency: String
        /// The month's run rate: everything that exists now, for a whole month.
        public var monthly: Double
        /// So far this month (DigitalOcean: billed usage; others: estimated from the run rate).
        public var soFar: Double
        /// True when `soFar` is the provider's own number.
        public var actual: Bool
        public var items: [Item]
        public var unused: [Unused]
        public var unusedMonthly: Double { unused.compactMap(\.monthly).reduce(0, +) }
    }

    /// The share of the month that has passed (for estimates).
    public static func monthShare(_ now: Date = Date(), calendar: Calendar = .init(identifier: .gregorian)) -> Double {
        var cal = calendar
        cal.timeZone = TimeZone(identifier: "UTC")!
        guard let interval = cal.dateInterval(of: .month, for: now) else { return 0 }
        return min(1, max(0, now.timeIntervalSince(interval.start) / interval.duration))
    }

    /// Budget check: `.over` when the month so far is above the budget, `.heading` when the run rate will pass it.
    public enum BudgetState: Sendable, Equatable { case fine, heading, over }

    public static func budget(_ r: Report, limit: Double) -> BudgetState {
        guard limit > 0 else { return .fine }
        if r.soFar >= limit { return .over }
        if r.monthly >= limit { return .heading }
        return .fine
    }

    static func money(_ v: JSONValue?) -> Double {
        if let d = v?.doubleValue { return d }
        return Double(v?.stringValue ?? "") ?? 0
    }

    // MARK: Hetzner

    static func hetzner(servers: JSONValue, volumes: JSONValue, pricing: JSONValue, floatingIPs: JSONValue, primaryIPs: JSONValue, share: Double) -> Report {
        let p = pricing["pricing"]
        var items: [Item] = [], unused: [Unused] = []
        for s in servers["servers"]?.arrayValue ?? [] {
            let name = s["name"]?.stringValue ?? "server"
            let loc = s["datacenter"]?["location"]?["name"]?.stringValue
            let prices = s["server_type"]?["prices"]?.arrayValue ?? []
            let price = prices.first { $0["location"]?.stringValue == loc } ?? prices.first
            let monthly = money(price?["price_monthly"]?["gross"])
            items.append(Item(name: name, monthly: monthly))
            if s["status"]?.stringValue == "off" { unused.append(Unused(kind: .stoppedServer, name: name, monthly: monthly)) }
        }
        let perGB = money(p?["volume"]?["price_per_gb_month"]?["gross"])
        for v in volumes["volumes"]?.arrayValue ?? [] {
            let name = v["name"]?.stringValue ?? "volume"
            let monthly = Double(v["size"]?.intValue ?? 0) * perGB
            items.append(Item(name: name, monthly: monthly))
            if v["server"] == nil || v["server"] == .null { unused.append(Unused(kind: .detachedVolume, name: name, monthly: monthly)) }
        }
        for ip in floatingIPs["floating_ips"]?.arrayValue ?? [] where ip["server"] == nil || ip["server"] == .null {
            unused.append(Unused(kind: .unassignedIP, name: ip["ip"]?.stringValue ?? ip["name"]?.stringValue ?? "IP", monthly: nil))
        }
        for ip in primaryIPs["primary_ips"]?.arrayValue ?? [] where ip["assignee_id"] == nil || ip["assignee_id"] == .null {
            unused.append(Unused(kind: .unassignedIP, name: ip["ip"]?.stringValue ?? ip["name"]?.stringValue ?? "IP", monthly: nil))
        }
        let monthly = items.map(\.monthly).reduce(0, +)
        return Report(provider: .hetzner, currency: p?["currency"]?.stringValue ?? "EUR", monthly: monthly, soFar: monthly * share,
                      actual: false, items: items.sorted { $0.monthly > $1.monthly }, unused: unused)
    }

    // MARK: DigitalOcean

    static func digitalOcean(balance: JSONValue, droplets: JSONValue, volumes: JSONValue, reservedIPs: JSONValue) -> Report {
        var items: [Item] = [], unused: [Unused] = []
        for d in droplets["droplets"]?.arrayValue ?? [] {
            let name = d["name"]?.stringValue ?? "droplet"
            let monthly = money(d["size"]?["price_monthly"])
            items.append(Item(name: name, monthly: monthly))
            if d["status"]?.stringValue == "off" { unused.append(Unused(kind: .stoppedServer, name: name, monthly: monthly)) }
        }
        for v in volumes["volumes"]?.arrayValue ?? [] {
            let name = v["name"]?.stringValue ?? "volume"
            let monthly = Double(v["size_gigabytes"]?.intValue ?? 0) * 0.10   // DigitalOcean's block storage list price
            items.append(Item(name: name, monthly: monthly))
            if (v["droplet_ids"]?.arrayValue ?? []).isEmpty { unused.append(Unused(kind: .detachedVolume, name: name, monthly: monthly)) }
        }
        for ip in reservedIPs["reserved_ips"]?.arrayValue ?? [] where ip["droplet"] == nil || ip["droplet"] == .null {
            unused.append(Unused(kind: .unassignedIP, name: ip["ip"]?.stringValue ?? "IP", monthly: 5))
        }
        return Report(provider: .digitalOcean, currency: "USD", monthly: items.map(\.monthly).reduce(0, +),
                      soFar: money(balance["month_to_date_usage"]), actual: true, items: items.sorted { $0.monthly > $1.monthly }, unused: unused)
    }

    // MARK: Lightsail

    static func lightsail(instances: JSONValue, bundles: JSONValue, staticIPs: JSONValue, share: Double) -> Report {
        var prices: [String: Double] = [:]
        for b in bundles["bundles"]?.arrayValue ?? [] {
            if let id = b["bundleId"]?.stringValue { prices[id] = money(b["price"]) }
        }
        var items: [Item] = [], unused: [Unused] = []
        for i in instances["instances"]?.arrayValue ?? [] {
            let name = i["name"]?.stringValue ?? "instance"
            let monthly = prices[i["bundleId"]?.stringValue ?? ""] ?? 0
            items.append(Item(name: name, monthly: monthly))
            if i["state"]?["name"]?.stringValue == "stopped" { unused.append(Unused(kind: .stoppedServer, name: name, monthly: monthly)) }
        }
        for ip in staticIPs["staticIps"]?.arrayValue ?? [] where ip["isAttached"]?.boolValue == false {
            unused.append(Unused(kind: .unassignedIP, name: ip["name"]?.stringValue ?? "IP", monthly: 3.6))   // detached static IPs are billed
        }
        let monthly = items.map(\.monthly).reduce(0, +)
        return Report(provider: .lightsail, currency: "USD", monthly: monthly, soFar: monthly * share, actual: false,
                      items: items.sorted { $0.monthly > $1.monthly }, unused: unused)
    }
}

extension CloudClient {
    /// This month's costs for the account.
    public func costs(now: Date = Date()) async throws -> CloudCost.Report {
        let share = CloudCost.monthShare(now)
        switch provider {
        case .hetzner:
            async let s = call(rest("servers?per_page=50"))
            async let v = call(rest("volumes?per_page=50"))
            async let p = call(rest("pricing"))
            async let f = call(rest("floating_ips?per_page=50"))
            async let i = call(rest("primary_ips?per_page=50"))
            return try await CloudCost.hetzner(servers: s, volumes: v, pricing: p, floatingIPs: f, primaryIPs: i, share: share)
        case .digitalOcean:
            async let b = call(rest("customers/my/balance"))
            async let d = call(rest("droplets?per_page=100"))
            async let v = call(rest("volumes?per_page=100"))
            async let r = call(rest("reserved_ips?per_page=100"))
            return try await CloudCost.digitalOcean(balance: b, droplets: d, volumes: v, reservedIPs: r)
        case .lightsail:
            async let i = call(lightsailRequest("GetInstances"))
            async let b = call(lightsailRequest("GetBundles", ["includeInactive": true]))
            async let s = call(lightsailRequest("GetStaticIps"))
            return try await CloudCost.lightsail(instances: i, bundles: b, staticIPs: s, share: share)
        }
    }
}
