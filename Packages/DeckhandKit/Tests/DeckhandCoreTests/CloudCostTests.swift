import Foundation
import Testing
@testable import DeckhandCore

struct CloudCostTests {
    func j(_ s: String) -> JSONValue { try! JSONValue.parse(Data(s.utf8)) }

    @Test func hetznerEstimatesFromListPrices() {
        let r = CloudCost.hetzner(
            servers: j(#"{"servers":[{"name":"web-1","status":"running","datacenter":{"location":{"name":"nbg1"}},"server_type":{"prices":[{"location":"fsn1","price_monthly":{"gross":"5.0000"}},{"location":"nbg1","price_monthly":{"gross":"4.5100"}}]}},{"name":"old","status":"off","datacenter":{"location":{"name":"fsn1"}},"server_type":{"prices":[{"location":"fsn1","price_monthly":{"gross":"8.0000"}}]}}]}"#),
            volumes: j(#"{"volumes":[{"name":"data","size":100,"server":7},{"name":"orphan","size":10,"server":null}]}"#),
            pricing: j(#"{"pricing":{"currency":"EUR","volume":{"price_per_gb_month":{"gross":"0.0440"}}}}"#),
            floatingIPs: j(#"{"floating_ips":[{"ip":"203.0.113.9","server":null},{"ip":"203.0.113.10","server":3}]}"#),
            primaryIPs: j(#"{"primary_ips":[{"ip":"203.0.113.11","assignee_id":null}]}"#), share: 0.5)
        #expect(r.currency == "EUR" && !r.actual)
        #expect(abs(r.monthly - (4.51 + 8 + 4.4 + 0.44)) < 0.0001)
        #expect(abs(r.soFar - r.monthly / 2) < 0.0001)
        #expect(r.items.first?.name == "old")
        #expect(r.unused.map(\.kind) == [.stoppedServer, .detachedVolume, .unassignedIP, .unassignedIP])
        #expect(abs(r.unusedMonthly - 8.44) < 0.0001)
    }

    @Test func digitalOceanUsesTheBilledUsage() {
        let r = CloudCost.digitalOcean(
            balance: j(#"{"month_to_date_balance":"23.44","account_balance":"0.00","month_to_date_usage":"12.40"}"#),
            droplets: j(#"{"droplets":[{"name":"api","status":"active","size":{"price_monthly":12}},{"name":"test","status":"off","size":{"price_monthly":6}}]}"#),
            volumes: j(#"{"volumes":[{"name":"db","size_gigabytes":50,"droplet_ids":[1]},{"name":"spare","size_gigabytes":20,"droplet_ids":[]}]}"#),
            reservedIPs: j(#"{"reserved_ips":[{"ip":"198.51.100.4","droplet":null}]}"#))
        #expect(r.actual && r.soFar == 12.40 && r.currency == "USD")
        #expect(abs(r.monthly - (12 + 6 + 5 + 2)) < 0.0001)
        #expect(r.unused.map(\.name) == ["test", "spare", "198.51.100.4"])
    }

    @Test func lightsailFromBundles() {
        let r = CloudCost.lightsail(
            instances: j(#"{"instances":[{"name":"shop","bundleId":"small_3_0","state":{"name":"running"}},{"name":"idle","bundleId":"nano_3_0","state":{"name":"stopped"}}]}"#),
            bundles: j(#"{"bundles":[{"bundleId":"small_3_0","price":10.0},{"bundleId":"nano_3_0","price":5.0}]}"#),
            staticIPs: j(#"{"staticIps":[{"name":"ip-1","isAttached":false},{"name":"ip-2","isAttached":true}]}"#), share: 0.25)
        #expect(r.monthly == 15 && r.soFar == 3.75)
        #expect(r.unused.map(\.name) == ["idle", "ip-1"])
    }

    @Test func budgets() {
        let r = CloudCost.Report(provider: .hetzner, currency: "EUR", monthly: 40, soFar: 15, actual: false, items: [], unused: [])
        #expect(CloudCost.budget(r, limit: 0) == .fine)
        #expect(CloudCost.budget(r, limit: 50) == .fine)
        #expect(CloudCost.budget(r, limit: 30) == .heading)
        #expect(CloudCost.budget(r, limit: 10) == .over)
    }

    @Test func monthShare() {
        var c = DateComponents(); c.year = 2026; c.month = 11; c.day = 16; c.timeZone = TimeZone(identifier: "UTC")
        let mid = Calendar(identifier: .gregorian).date(from: c)!
        #expect(abs(CloudCost.monthShare(mid) - 0.5) < 0.001)
    }

    /// The whole call path through a fake transport.
    @Test func clientCallsTheRightEndpoints() async throws {
        let client = CloudClient(provider: .digitalOcean, credential: .token("t")) { r in
            let p = r.url!.path
            let body = p.hasSuffix("balance") ? #"{"month_to_date_usage":"3.10"}"# : p.hasSuffix("droplets") ? #"{"droplets":[]}"# : "{}"
            return (Data(body.utf8), 200)
        }
        let r = try await client.costs()
        #expect(r.soFar == 3.10 && r.monthly == 0)
    }
}
