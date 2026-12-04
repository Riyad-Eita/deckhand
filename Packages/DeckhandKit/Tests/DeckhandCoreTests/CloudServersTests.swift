import Foundation
import Testing
@testable import DeckhandCore

/// Answers requests by method + path; records what was sent.
private actor FakeCloud {
    var routes: [String: (Int, String)] = [:]
    var sent: [URLRequest] = []
    init(_ routes: [String: (Int, String)]) { self.routes = routes }

    func answer(_ r: URLRequest) -> (Data, Int) {
        sent.append(r)
        var path = r.url!.path
        if let q = r.url!.query { path += "?" + q }
        let target = r.value(forHTTPHeaderField: "X-Amz-Target").map { " " + $0 } ?? ""
        let key = "\(r.httpMethod ?? "GET") \(path)\(target)"
        guard let (status, body) = routes[key] ?? routes.first(where: { key.hasPrefix($0.key) })?.value else { return (Data("{\"message\":\"no route \(key)\"}".utf8), 404) }
        return (Data(body.utf8), status)
    }

    func body(_ i: Int) -> JSONValue? { sent[i].httpBody.flatMap { try? JSONValue.parse($0) } }
    func paths() -> [String] { sent.map { "\($0.httpMethod ?? "GET") \($0.url!.path)" + ($0.value(forHTTPHeaderField: "X-Amz-Target").map { " " + $0 } ?? "") } }
}

private func client(_ provider: CloudProvider, _ fake: FakeCloud) -> CloudClient {
    let credential: CloudClient.Credential = provider == .lightsail
        ? .aws(.init(accessKeyID: "AKIDEXAMPLE", secretAccessKey: "secret", region: "eu-central-1")) : .token("tok")
    var c = CloudClient(provider: provider, credential: credential) { try await fake.answer($0) }
    c.pollInterval = .milliseconds(1)
    return c
}

private let pub = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIRWjAAbyJy5rrPX+eSC0juKsY9caPiWwyPhI3WCTmVu deckhand"
private let new = CloudNewServer(name: "web-1", region: "fsn1", plan: "cx22", loginPublicKey: pub,
                                 hostPrivateKey: "-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\nBBBB\n-----END OPENSSH PRIVATE KEY-----\n",
                                 hostPublicKey: "ssh-ed25519 AAAAhost host@deckhand")

@Suite struct CloudServersTests {
    /// AWS's published SigV4 test vector "get-vanilla".
    @Test func sigV4MatchesAWSTestVector() throws {
        var r = URLRequest(url: URL(string: "https://example.amazonaws.com/")!)
        r.httpMethod = "GET"
        let date = try #require(ISO8601DateFormatter().date(from: "2015-08-30T12:36:00Z"))
        AWSSigV4.sign(&r, credentials: .init(accessKeyID: "AKIDEXAMPLE", secretAccessKey: "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY", region: "us-east-1"),
                      service: "service", date: date)
        #expect(r.value(forHTTPHeaderField: "X-Amz-Date") == "20150830T123600Z")
        #expect(r.value(forHTTPHeaderField: "Authorization") ==
            "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20150830/us-east-1/service/aws4_request, SignedHeaders=host;x-amz-date, Signature=5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31")
    }

    /// The region is typed by hand: only real region names go into the Lightsail host name (no crash on "eu central 1").
    @Test func awsRegionNames() {
        for ok in ["eu-central-1", "us-east-1", "ap-southeast-2", "us-gov-west-1", "il-central-1"] { #expect(CloudClient.isValidAWSRegion(ok), "\(ok)") }
        for bad in ["", "eu central 1", "eu-central-1/", "EU-CENTRAL-1", "evil.com/x", "eu-central"] { #expect(!CloudClient.isValidAWSRegion(bad), "\(bad)") }
    }

    @Test func md5Fingerprint() {
        #expect(SSHFingerprint.md5(pub) == "00:77:fc:b1:9a:09:e4:09:f8:57:cf:d2:e1:b4:e2:e6")   // ssh-keygen -l -E md5
        #expect(SSHFingerprint.md5("garbage") == "")
    }

    @Test func userDataInstallsTheHostKey() {
        let u = new.userData
        #expect(u.hasPrefix("#cloud-config\n"))
        #expect(u.contains("ssh_genkeytypes: []"))
        #expect(u.contains("  ed25519_private: |\n    -----BEGIN OPENSSH PRIVATE KEY-----\n    AAAA\n    BBBB\n    -----END OPENSSH PRIVATE KEY-----\n"))
        #expect(u.contains("  ed25519_public: ssh-ed25519 AAAAhost\n"))
        #expect(CloudNewServer.keyOnly("ssh-ed25519 AAAA c") == "ssh-ed25519 AAAA")
    }

    @Test func names() {
        #expect(CloudNewServer.isValidName("web-1"))
        #expect(!CloudNewServer.isValidName("web_1"))
        #expect(!CloudNewServer.isValidName("-web"))
        #expect(!CloudNewServer.isValidName(""))
    }

    @Test func hetznerListAndOptions() async throws {
        let fake = FakeCloud([
            "GET /v1/servers?per_page=50": (200, """
            {"servers":[{"id":42,"name":"web-1","status":"running","public_net":{"ipv4":{"ip":"192.0.2.10"},"ipv6":{"ip":"2001:db8:1::/64"}},
             "server_type":{"name":"cx22","cores":2,"memory":4.0,"disk":40},"datacenter":{"location":{"name":"fsn1"}}}]}
            """),
            "GET /v1/locations": (200, #"{"locations":[{"name":"fsn1","city":"Falkenstein","country":"DE"},{"name":"ash","city":"Ashburn, VA","country":"US"}]}"#),
            "GET /v1/server_types": (200, """
            {"server_types":[
             {"name":"cx22","cores":2,"memory":4.0,"disk":40,"deprecation":null,"prices":[{"location":"fsn1","price_monthly":{"net":"3.79","gross":"4.51"}}]},
             {"name":"cx11","cores":1,"memory":2.0,"disk":20,"deprecation":{"announced":"2024-01-01"},"prices":[{"location":"fsn1","price_monthly":{"gross":"3.00"}}]},
             {"name":"cpx11","cores":2,"memory":2.0,"disk":40,"prices":[{"location":"ash","price_monthly":{"gross":"5.00"}}]}]}
            """),
        ])
        let c = client(.hetzner, fake)
        let s = try await c.servers()
        #expect(s == [CloudServer(id: "42", name: "web-1", status: "running", ipv4: "192.0.2.10", ipv6: "2001:db8:1::1", plan: "cx22",
                                  region: "fsn1", summary: "2 vCPU · 4 GB · 40 GB")])
        let o = try await c.options()
        #expect(o.regions.map(\.name) == ["Falkenstein, DE", "Ashburn, VA, US"])
        #expect(o.plans(in: "fsn1").map(\.id) == ["cx22"])   // deprecated cx11 left out, cpx11 not in fsn1
        #expect(o.plans(in: "fsn1").first?.monthly == 4.51)
        let sent = await fake.sent
        #expect(sent.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer tok" })
    }

    @Test func hetznerCreateUploadsKeyOnceAndSendsUserData() async throws {
        let fake = FakeCloud([
            "GET /v1/ssh_keys?fingerprint=": (200, #"{"ssh_keys":[]}"#),
            "POST /v1/ssh_keys": (201, #"{"ssh_key":{"id":7}}"#),
            "POST /v1/servers": (201, #"{"server":{"id":43,"name":"web-1","status":"initializing","public_net":{"ipv4":{"ip":"192.0.2.11"}},"server_type":{"name":"cx22"}},"action":{"id":1}}"#),
        ])
        let s = try await client(.hetzner, fake).create(new)
        #expect(s.id == "43" && s.status == "initializing")
        #expect(await fake.paths() == ["GET /v1/ssh_keys", "POST /v1/ssh_keys", "POST /v1/servers"])
        let body = try #require(await fake.body(2))
        #expect(body["ssh_keys"] == .array([.number(7)]))
        #expect(body["image"]?.stringValue == "ubuntu-24.04" && body["location"]?.stringValue == "fsn1" && body["server_type"]?.stringValue == "cx22")
        #expect(body["user_data"]?.stringValue == new.userData)
    }

    @Test func hetznerResizePowersOffChangesAndStarts() async throws {
        let fake = FakeCloud([
            "POST /v1/servers/42/actions/": (201, #"{"action":{"id":9,"status":"running"}}"#),
            "GET /v1/actions/9": (200, #"{"action":{"id":9,"status":"success"}}"#),
        ])
        let server = CloudServer(id: "42", name: "web-1", status: "running", ipv4: nil, ipv6: nil, plan: "cx22", region: "fsn1", summary: "")
        try await client(.hetzner, fake).resize(server, to: "cx32")
        #expect(await fake.paths() == ["POST /v1/servers/42/actions/poweroff", "GET /v1/actions/9",
                                       "POST /v1/servers/42/actions/change_type", "GET /v1/actions/9",
                                       "POST /v1/servers/42/actions/poweron", "GET /v1/actions/9"])
        #expect(await fake.body(2)?["upgrade_disk"] == .bool(false))
    }

    @Test func hetznerActionErrorIsReported() async throws {
        let fake = FakeCloud([
            "POST /v1/servers/42/actions/create_image": (201, #"{"action":{"id":5}}"#),
            "GET /v1/actions/5": (200, #"{"action":{"status":"error","error":{"message":"image quota exceeded"}}}"#),
        ])
        let server = CloudServer(id: "42", name: "web-1", status: "running", ipv4: nil, ipv6: nil, plan: "", region: "", summary: "")
        await #expect(throws: CloudError("image quota exceeded")) { try await client(.hetzner, fake).snapshot(server, name: "before") }
    }

    @Test func rejectedTokenReadsPlainly() async throws {
        let fake = FakeCloud(["GET /v1/servers": (401, #"{"error":{"code":"unauthorized","message":"unable to authenticate"}}"#)])
        await #expect(throws: CloudError("Hetzner Cloud didn't accept the token. unable to authenticate")) { try await client(.hetzner, fake).servers() }
    }

    @Test func digitalOceanCreateReusesKnownKey() async throws {
        let fake = FakeCloud([
            "GET /v2/account/keys/": (200, #"{"ssh_key":{"id":512}}"#),
            "POST /v2/droplets": (202, #"{"droplet":{"id":99,"name":"web-1","status":"new","size_slug":"s-1vcpu-1gb","region":{"slug":"fra1"},"vcpus":1,"memory":1024,"disk":25,"networks":{"v4":[]}}}"#),
            "GET /v2/droplets": (200, #"{"droplets":[{"id":99,"name":"web-1","status":"active","size_slug":"s-1vcpu-1gb","region":{"slug":"fra1"},"vcpus":1,"memory":1024,"disk":25,"networks":{"v4":[{"ip_address":"10.0.0.2","type":"private"},{"ip_address":"198.51.100.5","type":"public"}]}}]}"#),
        ])
        let c = client(.digitalOcean, fake)
        var spec = new
        spec.region = "fra1"; spec.plan = "s-1vcpu-1gb"
        let d = try await c.create(spec)
        #expect(d.status == "new" && d.summary == "1 vCPU · 1 GB · 25 GB")
        let body = try #require(await fake.body(1))
        #expect(body["ssh_keys"] == .array([.number(512)]) && body["image"]?.stringValue == "ubuntu-24-04-x64")
        let up = try await c.waitUntilRunning(d)
        #expect(up.ipv4 == "198.51.100.5" && up.isRunning)
    }

    @Test func digitalOceanOptions() {
        let o = CloudClient.parseDigitalOceanOptions(
            regions: try! JSONValue.parse(#"{"regions":[{"slug":"fra1","name":"Frankfurt 1","available":true},{"slug":"old","name":"Old","available":false}]}"#),
            sizes: try! JSONValue.parse(#"{"sizes":[{"slug":"s-1vcpu-1gb","vcpus":1,"memory":1024,"disk":25,"price_monthly":6,"available":true,"regions":["fra1"]},{"slug":"s-2vcpu-2gb","vcpus":2,"memory":2048,"disk":60,"price_monthly":18,"available":true,"regions":["nyc1"]}]}"#))
        #expect(o.regions.map(\.id) == ["fra1"])
        #expect(o.plans(in: "fra1").map(\.id) == ["s-1vcpu-1gb"])
        #expect(o.plans(in: "fra1").first?.price?.contains("6.00") == true)
    }

    @Test func lightsailSignsAndCreates() async throws {
        let fake = FakeCloud([
            "POST / Lightsail_20161128.ImportKeyPair": (400, #"{"__type":"InvalidInputException","message":"Key pair already exists"}"#),
            "POST / Lightsail_20161128.CreateInstances": (200, #"{"operations":[]}"#),
            "POST / Lightsail_20161128.GetInstances": (200, #"{"instances":[{"name":"web-1","state":{"name":"running"},"publicIpAddress":"203.0.113.9","bundleId":"micro_3_0","location":{"availabilityZone":"eu-central-1a"},"hardware":{"cpuCount":2,"ramSizeInGb":1.0,"disks":[{"sizeInGb":40}]}}]}"#),
        ])
        let c = client(.lightsail, fake)
        var spec = new
        spec.region = "eu-central-1a"; spec.plan = "micro_3_0"
        let s = try await c.create(spec)
        #expect(s.status == "pending")
        let up = try await c.waitUntilRunning(s)
        #expect(up.ipv4 == "203.0.113.9" && up.summary == "2 vCPU · 1 GB · 40 GB")
        let sent = await fake.sent
        #expect(sent[0].url?.host == "lightsail.eu-central-1.amazonaws.com")
        #expect(sent.allSatisfy { $0.value(forHTTPHeaderField: "Authorization")?.hasPrefix("AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/") == true })
        let body = try #require(await fake.body(1))
        #expect(body["blueprintId"]?.stringValue == "ubuntu_24_04" && body["userData"]?.stringValue == spec.userData)
        await #expect(throws: CloudError.self) { try await c.resize(up, to: "small_3_0") }
        #expect(CloudProvider.lightsail.loginUser == "ubuntu" && !CloudProvider.lightsail.canResize)
    }
}
