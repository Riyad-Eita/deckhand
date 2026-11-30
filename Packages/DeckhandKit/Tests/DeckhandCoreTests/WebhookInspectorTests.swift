import Foundation
import Testing
@testable import DeckhandCore

@Suite struct WebhookInspectorTests {
    @Test func tokens() {
        let t = WebhookInspector.makeToken()
        #expect(WebhookInspector.valid(token: t))
        #expect(!WebhookInspector.valid(token: "../../etc"))
        #expect(WebhookInspector.startCommand(port: 80, token: t) == nil)   // no privileged ports
        #expect(WebhookInspector.startCommand(port: 8787, token: "x; rm -rf ~") == nil)
    }

    /// The whole flow with the real Python program, in a throwaway HOME: start, a webhook arrives, a wrong path is
    /// refused and not logged, the request reads back, replays to another local service, and the endpoint stops.
    @Test func endToEnd() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "wh-\(UUID().uuidString.prefix(6))").path
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: home) }
        let shell = LocalShell()
        func sh(_ cmd: String) async throws -> String { try await shell.run("HOME='\(home)' bash -c \(ShellQuote.quote(cmd))", timeout: .seconds(120)).stdout }
        let token = WebhookInspector.makeToken(), port = freePort()
        let started = try await sh(WebhookInspector.startCommand(port: port, token: token)!)
        #expect(started.contains("@@started"), "\(started)")
        defer { Task { _ = try? await sh(WebhookInspector.stopCommand(token: token)!) } }

        let code = try await sh("curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' -H 'X-Hub-Signature: sha256=abc' --data '{\"action\":\"opened\",\"n\":1}' 'http://127.0.0.1:\(port)/\(token)/hooks/github?x=1'")
        #expect(code == "200")
        let refused = try await sh("curl -s -o /dev/null -w '%{http_code}' -X POST --data 'x' http://127.0.0.1:\(port)/wrong")
        #expect(refused == "404")
        #expect(try await sh(WebhookInspector.startCommand(port: port, token: WebhookInspector.makeToken())!).contains("@@busy"))

        let read = WebhookInspector.parse(try await sh(WebhookInspector.readCommand(token: token, skip: 0)!), firstID: 0)
        #expect(read.running)
        let r = try #require(read.requests.first)
        #expect(read.requests.count == 1)
        #expect(r.method == "POST" && r.path == "/hooks/github" && r.query == "x=1")
        #expect(r.header("x-hub-signature") == "sha256=abc")
        #expect(WebhookInspector.pretty(r.body ?? "").contains("\"action\" : \"opened\""))
        #expect(WebhookInspector.parse(try await sh(WebhookInspector.readCommand(token: token, skip: 1)!), firstID: 1).requests.isEmpty)

        // replay to a local service that writes what it gets
        let target = freePort()
        let capture = "import http.server,sys\nclass H(http.server.BaseHTTPRequestHandler):\n    def do_POST(self):\n        n=int(self.headers.get('Content-Length',0)); open(sys.argv[2],'w').write(self.headers.get('X-Hub-Signature','')+'|'+self.rfile.read(n).decode()); self.send_response(202); self.end_headers()\n    def log_message(self,*a): pass\nhttp.server.HTTPServer(('127.0.0.1',int(sys.argv[1])),H).serve_forever()\n"
        try capture.write(toFile: home + "/cap.py", atomically: true, encoding: .utf8)
        _ = try await sh("(python3 '\(home)/cap.py' \(target) '\(home)/got' >/dev/null 2>&1 &) ; for i in $(seq 1 40); do python3 -c \"import socket,sys; s=socket.socket(); s.settimeout(0.5); sys.exit(s.connect_ex(('127.0.0.1',\(target))))\" && break; sleep 0.1; done")
        let replay = try await sh(WebhookInspector.replayCommand(r, to: "http://127.0.0.1:\(target)/hooks")!)
        #expect(WebhookInspector.replayCode(replay) == 202, "\(replay)")
        #expect(try String(contentsOfFile: home + "/got", encoding: .utf8) == "sha256=abc|{\"action\":\"opened\",\"n\":1}")
        _ = try? await sh("pkill -f 'cap.py \(target)'")

        #expect(try await sh(WebhookInspector.stopCommand(token: token)!).contains("@@stopped"))
        #expect(!WebhookInspector.parse(try await sh(WebhookInspector.readCommand(token: token, skip: 0)!), firstID: 0).running)
    }

    @Test func prettyKeepsSlashes() {
        #expect(WebhookInspector.pretty(#"{"ref":"refs/heads/main"}"#).contains(#""ref" : "refs/heads/main""#))
        #expect(WebhookInspector.pretty("not json") == "not json")
    }

    @Test func replayRefusesOddInput() {
        let r = WebhookInspector.Request(id: 0, time: Date(), method: "POST", path: "/", query: "", headers: [], body: "", bodyBase64: "", size: 0)
        #expect(WebhookInspector.replayCommand(r, to: "file:///etc/passwd") == nil)
        var bad = r; bad.method = "POST; reboot"
        #expect(WebhookInspector.replayCommand(bad, to: "http://127.0.0.1:3000") == nil)
    }
}
