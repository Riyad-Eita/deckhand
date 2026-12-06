import Foundation
import Testing
@testable import DeckhandCore

struct TwinTests {
    @Test func listSkipsTwinsAndReadsComposeService() {
        let out = """
        {"Names":"shop-web-1","Image":"nginx:1.29-alpine","Status":"Up 2 days","Labels":"com.docker.compose.project=shop,com.docker.compose.service=web"}
        {"Names":"deckhand-twin-abc123","Image":"nginx:1.29-alpine","Status":"Up 3 seconds","Labels":"deckhand.twin=abc123"}
        {"Names":"db","Image":"postgres:17","Status":"Up 2 days","Labels":""}
        not json
        """
        let list = Twin.parseList(out)
        #expect(list.map(\.name) == ["db", "shop-web-1"])
        #expect(list[1].service == "web" && list[0].service == nil)
    }

    @Test func innerPortFromDockerPorts() {
        func c(_ ports: String) -> DockerContainer {
            DockerContainer(id: "1", name: "web", image: "nginx", state: "running", status: "Up", ports: ports)
        }
        #expect(c("0.0.0.0:8080->80/tcp, [::]:8080->80/tcp").innerPort == 80)
        #expect(c("5432/tcp").innerPort == 5432)
        #expect(c("53/udp, 127.0.0.1:3000->3000/tcp").innerPort == 3000)
        #expect(c("8000-8001/tcp").innerPort == 8000)
        #expect(c("").innerPort == nil)
    }

    @Test func mergeAndVerdict() {
        var r = Twin.Result()
        Twin.merge("@@copied [\"shop_html\"]\n@@created deckhand-twin-x", into: &r)
        Twin.merge("syntax is ok\n@@exit 0", into: &r)
        Twin.merge("@@running yes\n@@restarts 0\n@@http 200\n@@cpu 0.02%\n@@mem 4.1MiB", into: &r)
        #expect(r.created && r.copiedVolumes == ["shop_html"] && r.changeExit == 0 && r.http == 200 && r.memory == "4.1MiB")
        #expect(r.passed)
        var failing = r; failing.http = 502
        #expect(!failing.passed)
        failing = r; failing.restarts = 2
        #expect(!failing.passed)
        failing = r; failing.changeExit = 1
        #expect(!failing.passed)
        failing = r; failing.http = nil
        #expect(failing.passed, "no port: running without restarts is enough")
        #expect(Twin.execOutput("line 1\nline 2\n@@exit 0\n") == "line 1\nline 2")
    }

    @Test func refusesUnsafeInput() {
        #expect(Twin.createCommand(container: "web; rm -rf /", id: Twin.makeID()) == nil)
        #expect(Twin.createCommand(container: "web", id: "../x") == nil)
        #expect(Twin.checkCommand(container: "web", id: Twin.makeID(), check: .init(port: 80, path: "x")) == nil)
        #expect(Twin.checkCommand(container: "web", id: Twin.makeID(), check: .init(port: 80, path: "/a b")) == nil)
        #expect(Twin.execCommand(in: "web", commands: "  \n") == nil)
        #expect(Twin.validID(Twin.makeID()))
        let exec = Twin.execCommand(in: "web", commands: "echo 'hi'")!
        #expect(exec.hasPrefix("docker exec web sh -c 'echo '\\''hi'\\'''"))
    }

    /// The server-side helper against a stand-in `docker` that records its calls: the twin gets the same image,
    /// environment, user and entrypoint, copies of named volumes, bind mounts read-only, an internal network and
    /// no published ports.
    @Test func helperClonesIntoAnIsolatedNetwork() async throws {
        let home = NSTemporaryDirectory() + "twin-" + UUID().uuidString
        let bin = home + "/bin"
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: home) }
        let inspect = """
        [{"Config":{"Image":"nginx:1.29-alpine","Env":["A=1","B=two words"],"User":"101","WorkingDir":"/srv",
          "Entrypoint":["/docker-entrypoint.sh","--quiet"],"Cmd":["nginx","-g","daemon off;"]},
          "HostConfig":{"PortBindings":{"80/tcp":[{"HostPort":"8080"}]}},
          "Mounts":[{"Type":"volume","Name":"shop_html","Destination":"/usr/share/nginx/html","RW":true},
                    {"Type":"bind","Source":"/etc/shop","Destination":"/etc/nginx/conf.d","RW":true}]}]
        """
        try inspect.write(toFile: home + "/inspect.json", atomically: true, encoding: .utf8)
        let docker = """
        #!/usr/bin/env python3
        import json, os, stat, sys
        open("\(home)/calls", "a").write(json.dumps(sys.argv[1:]) + "\\n")
        if "--env-file" in sys.argv:
            f = sys.argv[sys.argv.index("--env-file") + 1]
            json.dump({"path": f, "mode": oct(stat.S_IMODE(os.stat(f).st_mode)), "text": open(f).read()}, open("\(home)/envfile", "w"))
        if sys.argv[1:3] == ["inspect", "shop-web-1"]: print(open("\(home)/inspect.json").read())
        """
        try docker.write(toFile: bin + "/docker", atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin + "/docker")

        let id = Twin.makeID()
        let out = try await LocalShell().run("PATH='\(bin)':$PATH /bin/sh -c \(ShellQuote.quote(Twin.createCommand(container: "shop-web-1", id: id)!))", timeout: .seconds(30)).stdout
        var r = Twin.Result()
        Twin.merge(out, into: &r)
        #expect(r.created && r.error == nil, "\(out)")
        #expect(r.copiedVolumes == ["shop_html"])

        let calls = try String(contentsOfFile: home + "/calls", encoding: .utf8).split(separator: "\n")
            .compactMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) }
        let twin = "deckhand-twin-\(id)"
        #expect(calls.contains(["network", "create", "--internal", "--label", "deckhand.twin=\(id)", "\(twin)-net"]))
        #expect(calls.contains { $0.first == "run" && $0.contains("-v") && $0.contains("shop_html:/from:ro") && $0.contains("\(twin)-0:/to") })
        let run = try #require(calls.first { $0.contains("--name") && $0.contains(twin) })
        #expect(Array(run.suffix(5)) == ["nginx:1.29-alpine", "--quiet", "nginx", "-g", "daemon off;"])
        #expect(run.contains("\(twin)-0:/usr/share/nginx/html"))
        #expect(run.contains("/etc/shop:/etc/nginx/conf.d:ro"), "bind mounts are the real files: read-only")
        #expect(run.contains("101") && run.contains("/docker-entrypoint.sh"))
        // The environment (passwords, tokens) never goes on the command line: a private env file, removed afterwards.
        #expect(!run.contains { $0.contains("A=1") || $0.contains("B=two words") })
        let env = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: URL(fileURLWithPath: home + "/envfile")))
        #expect(env["text"] == "A=1\nB=two words\n" && env["mode"] == "0o600")
        #expect(!FileManager.default.fileExists(atPath: env["path"] ?? "/"), "env file removed")
        #expect(!run.contains("-p") && !run.contains("--publish") && !run.contains("8080"), "no published ports")
        #expect(run[run.firstIndex(of: "--network")! + 1] == "\(twin)-net")
        let command = try #require(Twin.createCommand(container: "shop-web-1", id: id))
        #expect(command.contains("T=$(mktemp)") && command.contains("rm -f \"$T\"") && !command.contains("/tmp/"),
                "the helper goes to a file of its own and is removed")
    }
}
