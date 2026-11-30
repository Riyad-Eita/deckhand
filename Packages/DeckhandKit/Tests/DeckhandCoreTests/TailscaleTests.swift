import Foundation
import Testing
@testable import DeckhandCore

private actor FakeTailscale {
    var sent: [URLRequest] = []
    let routes: [String: (Int, String)]
    init(_ routes: [String: (Int, String)]) { self.routes = routes }

    func answer(_ r: URLRequest) -> (Data, Int) {
        sent.append(r)
        let key = "\(r.httpMethod ?? "GET") \(r.url!.path)"
        guard let (status, body) = routes[key] else { return (Data("{\"message\":\"no route\"}".utf8), 404) }
        return (Data(body.utf8), status)
    }
}

private let devicesJSON = """
{"devices":[
 {"nodeId":"n1","name":"web-1.tail1234.ts.net","hostname":"web-1","os":"linux","addresses":["100.101.102.103","fd7a:115c:a1e0::1"],
  "lastSeen":"2026-11-30T09:00:00Z","connectedToControl":true,"authorized":true,"tags":["tag:server"]},
 {"nodeId":"n2","name":"phone.tail1234.ts.net.","hostname":"Phone","os":"iOS","addresses":["100.64.0.2"],"connectedToControl":true,"authorized":true},
 {"nodeId":"n3","name":"build-mac.tail1234.ts.net","hostname":"build-mac","os":"macOS","addresses":["100.64.0.3"],"connectedToControl":false,"authorized":true},
 {"nodeId":"n4","name":"db.tail1234.ts.net","hostname":"db","os":"linux","addresses":["100.64.0.4"],"connectedToControl":true,"authorized":true},
 {"nodeId":"n5","name":"pending.tail1234.ts.net","hostname":"pending","os":"linux","addresses":["100.64.0.5"],"authorized":false},
 {"hostname":"no-id"}
]}
"""

@Suite struct TailscaleTests {
    @Test func listsDevicesServersAndOnlineFirst() async throws {
        let fake = FakeTailscale(["GET /api/v2/tailnet/-/devices": (200, devicesJSON)])
        let devices = try await Tailscale.Client(.token("tskey-api-abcdefghijklmnop")) { await fake.answer($0) }.devices()
        #expect(devices.map(\.suggestedName) == ["db", "web-1", "build-mac", "phone"])
        let web = try #require(devices.first { $0.id == "n1" })
        #expect(web.host == "web-1.tail1234.ts.net")
        #expect(web.online == true && web.tags == ["tag:server"] && web.lastSeen != nil)
        #expect(devices.last?.host == "phone.tail1234.ts.net")   // trailing dot dropped
        #expect(devices.last?.isServerLike == false)

        let sent = await fake.sent
        #expect(sent.count == 1)
        #expect(sent[0].value(forHTTPHeaderField: "Authorization") == "Bearer tskey-api-abcdefghijklmnop")
        #expect(sent[0].url?.query == "fields=all")
    }

    @Test func oauthTradesTheSecretForAToken() async throws {
        let fake = FakeTailscale(["POST /api/v2/oauth/token": (200, #"{"access_token":"short-lived","expires_in":3600}"#),
                                  "GET /api/v2/tailnet/-/devices": (200, devicesJSON)])
        let devices = try await Tailscale.Client(.oauth(clientID: "kAbC123", secret: "tskey-client-kAbC123-s3cr+t/=")) { await fake.answer($0) }.devices()
        #expect(devices.count == 4)
        let sent = await fake.sent
        #expect(sent.count == 2)
        let form = String(decoding: sent[0].httpBody ?? Data(), as: UTF8.self)
        #expect(form == "client_id=kAbC123&client_secret=tskey-client-kAbC123-s3cr%2Bt%2F%3D&grant_type=client_credentials")
        #expect(sent[1].value(forHTTPHeaderField: "Authorization") == "Bearer short-lived")
    }

    @Test func errorsSayWhatToDo() async throws {
        for (status, needle) in [(401, "didn't accept"), (403, "devices:core:read"), (429, "rate limiting"), (500, "status 500")] {
            let fake = FakeTailscale(["GET /api/v2/tailnet/-/devices": (status, "{}")])
            do {
                _ = try await Tailscale.Client(.token("tskey-api-abcdefghijklmnop")) { await fake.answer($0) }.devices()
                Issue.record("expected an error for \(status)")
            } catch {
                #expect(error.localizedDescription.contains(needle), "\(status): \(error.localizedDescription)")
            }
        }
        let broken = FakeTailscale(["GET /api/v2/tailnet/-/devices": (200, "<html>")])
        await #expect(throws: Tailscale.Failure.self) {
            _ = try await Tailscale.Client(.token("tskey-api-abcdefghijklmnop")) { await broken.answer($0) }.devices()
        }
    }

    @Test func hostFallsBackToTheIPv4WithoutMagicDNS() {
        let d = Tailscale.Device(id: "x", dnsName: "", hostname: "box", os: "linux", addresses: ["fd7a::9", "100.64.0.9"])
        #expect(d.host == "100.64.0.9")
        #expect(d.suggestedName == "box")
    }

    @Test func matchesExistingServers() {
        let d = Tailscale.parseDevices(try! JSONValue.parse(Data(devicesJSON.utf8))).first { $0.id == "n1" }!
        #expect(d.matches(host: "web-1.tail1234.ts.net"))
        #expect(d.matches(host: "WEB-1.tail1234.ts.net."))
        #expect(d.matches(host: "web-1"))
        #expect(d.matches(host: "100.101.102.103"))
        #expect(!d.matches(host: "web-2"))
        #expect(!d.matches(host: ""))
    }

    @Test func credentialShapeCheck() throws {
        #expect(Tailscale.Credential.token("tskey-api-abcdefghijklmnop").looksValid)
        #expect(!Tailscale.Credential.token("short").looksValid)
        #expect(!Tailscale.Credential.token("tskey-api-abc defghijklmnop").looksValid)
        #expect(Tailscale.Credential.oauth(clientID: "kAbC123", secret: "tskey-client-kAbC123-secret").looksValid)
        #expect(!Tailscale.Credential.oauth(clientID: "", secret: "tskey-client-kAbC123-secret").looksValid)
        let c = Tailscale.Credential.oauth(clientID: "id1234", secret: "tskey-client-id1234-secret")
        #expect(try JSONDecoder().decode(Tailscale.Credential.self, from: JSONEncoder().encode(c)) == c)
    }
}
