import Foundation
import Testing
@testable import DeckhandCore

private actor Fake {
    var sent: [URLRequest] = []
    let routes: [String: (Int, String)]
    init(_ routes: [String: (Int, String)]) { self.routes = routes }
    func answer(_ r: URLRequest) -> (Data, Int) {
        sent.append(r)
        let key = "\(r.httpMethod ?? "GET") \(r.url!.path)"
        guard let (s, b) = routes[key] else { return (Data(#"{"message":"no route \#(key)"}"#.utf8), 404) }
        return (Data(b.utf8), s)
    }
}

struct HostedDeploysTests {
    @Test func vercel() async throws {
        let fake = Fake([
            "GET /v2/user": (200, #"{"user":{"id":"u1","username":"me"}}"#),
            "GET /v10/projects": (200, #"{"projects":[{"id":"prj_1","name":"shop","targets":{"production":{"alias":["shop.example.com"]}}}]}"#),
            "GET /v7/deployments": (200, #"{"deployments":[{"uid":"dpl_2","url":"shop-abc.vercel.app","readyState":"BUILDING","target":null,"created":1764500000000,"meta":{"githubCommitRef":"feature/cart","githubCommitMessage":"Faster cart\n\nDetails"},"inspectorUrl":"https://vercel.com/me/shop/dpl_2"},{"uid":"dpl_1","url":"shop-xyz.vercel.app","readyState":"READY","target":"production","created":1764400000000,"meta":{}}],"pagination":{}}"#),
            "POST /v13/deployments": (200, #"{"id":"dpl_3","readyState":"QUEUED"}"#),
            "GET /v3/deployments/dpl_2/events": (200, #"[{"type":"command","created":1,"payload":{"text":"npm run build"}},{"type":"stdout","created":2,"text":"Compiled"},{"type":"deployment-state","created":3}]"#),
        ])
        let c = try await HostedDeploys.Client(platform: .vercel, token: "tok", scope: "team_9") { await fake.answer($0) }.connect()
        let p = try #require(try await c.projects().first)
        #expect(p.name == "shop" && p.url?.absoluteString == "https://shop.example.com")
        let d = try await c.deployments(p)
        #expect(d.map(\.state) == [.building, .ready])
        #expect(d[0].branch == "feature/cart" && d[0].message == "Faster cart" && !d[0].production && d[0].isRunning)
        #expect(d[0].url?.absoluteString == "https://shop-abc.vercel.app")
        #expect(d[1].production && d[1].created == Date(timeIntervalSince1970: 1_764_400_000))
        try await c.deploy(p, from: d[1])
        #expect(try await c.log(p, d[0]) == ["npm run build", "Compiled"])
        let sent = await fake.sent
        #expect(sent.allSatisfy { $0.url!.query?.contains("teamId=team_9") == true && $0.value(forHTTPHeaderField: "Authorization") == "Bearer tok" })
        let body = try JSONValue.parse(sent.first { $0.httpMethod == "POST" }!.httpBody!)
        #expect(body["deploymentId"]?.stringValue == "dpl_1" && body["target"]?.stringValue == "production" && body["name"]?.stringValue == "shop")
        await #expect(throws: HostedDeploys.Failure.self) { try await c.deploy(p, from: nil) }
    }

    @Test func netlify() async throws {
        let fake = Fake([
            "GET /api/v1/user": (200, #"{"id":"u"}"#),
            "GET /api/v1/sites": (200, #"[{"id":"site-1","name":"blog","ssl_url":"https://blog.example.com"}]"#),
            "GET /api/v1/sites/site-1/deploys": (200, #"[{"id":"d2","state":"error","error_message":"Build script returned non-zero exit code: 2","context":"deploy-preview","branch":"fix","title":"Fix links","created_at":"2026-11-30T10:00:00.000Z","deploy_ssl_url":"https://d2--blog.netlify.app","admin_url":"https://app.netlify.com/sites/blog"},{"id":"d1","state":"ready","context":"production","created_at":"2026-11-29T10:00:00Z"},{"id":"d0","state":"enqueued"}]"#),
            "POST /api/v1/sites/site-1/builds": (200, #"{"id":"b1","deploy_id":"d3"}"#),
        ])
        let c = try await HostedDeploys.Client(platform: .netlify, token: "tok") { await fake.answer($0) }.connect()
        let p = try #require(try await c.projects().first)
        let d = try await c.deployments(p)
        #expect(d.map(\.state) == [.failed, .ready, .queued])
        #expect(d[0].error?.contains("exit code: 2") == true && d[0].dashboard?.absoluteString == "https://app.netlify.com/sites/blog/deploys/d2")
        #expect(d[1].production && d[1].created != nil && d[0].created != nil)
        try await c.deploy(p, from: nil)
        #expect(try await c.log(p, d[0]) == nil)
    }

    @Test func cloudflare() async throws {
        let fake = Fake([
            "GET /client/v4/accounts": (200, #"{"success":true,"result":[{"id":"acc1","name":"Me"}]}"#),
            "GET /client/v4/accounts/acc1/pages/projects": (200, #"{"result":[{"id":"p1","name":"docs","subdomain":"docs.pages.dev","domains":["docs.example.com"],"production_branch":"main"}]}"#),
            "GET /client/v4/accounts/acc1/pages/projects/docs/deployments": (200, #"{"result":[{"id":"cf2","url":"https://cf2.docs.pages.dev","environment":"preview","created_on":"2026-11-30T09:00:00.000000Z","latest_stage":{"name":"build","status":"active"},"deployment_trigger":{"metadata":{"branch":"draft","commit_message":"New page"}}},{"id":"cf1","environment":"production","latest_stage":{"name":"deploy","status":"success"}},{"id":"cf0","latest_stage":{"name":"build","status":"failure"}}]}"#),
            "POST /client/v4/accounts/acc1/pages/projects/docs/deployments": (200, #"{"success":true,"result":{"id":"cf3"}}"#),
            "GET /client/v4/accounts/acc1/pages/projects/docs/deployments/cf2/history/logs": (200, #"{"success":true,"result":{"data":[{"line":"Cloning repository...","ts":"x"},{"line":"Building","ts":"y"}],"total":2}}"#),
        ])
        let c = try await HostedDeploys.Client(platform: .cloudflare, token: "tok") { await fake.answer($0) }.connect()
        #expect(c.scope == "acc1")
        let p = try #require(try await c.projects().first)
        #expect(p.productionBranch == "main" && p.url?.absoluteString == "https://docs.example.com")
        let d = try await c.deployments(p)
        #expect(d.map(\.state) == [.building, .ready, .failed])
        #expect(d[0].branch == "draft" && d[0].message == "New page" && d[0].created != nil && d[1].production)
        try await c.deploy(p, from: nil)
        #expect(try await c.log(p, d[0]) == ["Cloning repository...", "Building"])
        let post = try #require(await fake.sent.first { $0.httpMethod == "POST" })
        #expect(String(decoding: post.httpBody ?? Data(), as: UTF8.self).contains("name=\"branch\"\r\n\r\nmain\r\n"))
    }

    @Test func errors() async throws {
        let fake = Fake(["GET /v2/user": (403, #"{"error":{"code":"forbidden","message":"Not authorized"}}"#)])
        do {
            _ = try await HostedDeploys.Client(platform: .vercel, token: "bad") { await fake.answer($0) }.connect()
            Issue.record("expected failure")
        } catch {
            #expect(error.localizedDescription.contains("didn't accept the token") && error.localizedDescription.contains("Not authorized"))
        }
        let none = Fake(["GET /client/v4/accounts": (200, #"{"result":[]}"#)])
        await #expect(throws: HostedDeploys.Failure.self) {
            _ = try await HostedDeploys.Client(platform: .cloudflare, token: "t") { await none.answer($0) }.connect()
        }
    }
}
