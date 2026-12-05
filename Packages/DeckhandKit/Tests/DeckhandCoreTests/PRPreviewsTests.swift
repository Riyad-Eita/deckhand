import Foundation
import Testing
@testable import DeckhandCore

struct PRPreviewsTests {
    @Test func slugAndValidation() {
        #expect(PRPreviews.slug("Acme/My.Shop_2") == "acme-my-shop-2")
        #expect(PRPreviews.Config(repo: "acme/shop", port: 3000).problem == nil)
        #expect(PRPreviews.Config(repo: "acme", port: 3000).problem != nil)
        #expect(PRPreviews.Config(repo: "acme/../x", port: 3000).problem != nil)
        #expect(PRPreviews.Config(repo: "acme/shop", port: 0).problem != nil)
        #expect(PRPreviews.Config(repo: "acme/shop", port: 80, service: "web; rm").problem != nil)
        #expect(PRPreviews.Config(repo: "acme/shop", port: 80, memory: "lots").problem != nil)
        #expect(PRPreviews.Config(repo: "acme/shop", port: 80, cpus: "0").problem != nil)
        #expect(PRPreviews.Config(repo: "acme/shop", port: 80, cpus: "0.5").problem == nil)
        #expect(PRPreviews.Config(repo: "acme/shop", port: 80, max: 11).problem != nil)
        #expect(PRPreviews.Config(repo: "acme/shop", port: 80, domain: "preview.example.com").problem == nil)
        #expect(PRPreviews.Config(repo: "acme/shop", port: 80, domain: "not a domain").problem != nil)
        #expect(PRPreviews.Config(repo: "acme/shop", port: 80, remote: "--upload-pack=x").problem != nil)
        #expect(PRPreviews.installCommand(PRPreviews.Config(repo: "acme", port: 80)) == nil)
        #expect(PRPreviews.rebuildCommand(slug: "Bad Slug", number: 1) == nil)
        #expect(PRPreviews.logCommand(slug: "acme-shop", number: 0) == nil)
        #expect(PRPreviews.dropCommand(slug: "acme-shop;x") == nil)
        #expect(PRPreviews.httpsSetupChange(user: "me; rm -rf /") == nil)
        let https = PRPreviews.httpsSetupChange(user: "me")!
        #expect(https.apply.contains("chown me /etc/caddy/deckhand-previews") && https.apply.contains("import /etc/caddy/deckhand-previews/*.caddy"))
    }

    @Test func parseStatus() {
        let out = """
        @@installed
        @@https
        @@repo {"comment":true,"cpus":"1","domain":"preview.example.com","max":3,"memory":"512m","port":3000,"repo":"acme/shop"}
        @@state {"checked":1764500000,"previews":{"12":{"number":12,"title":"New checkout","status":"ready","port":42000,"link":"https://pr-12.preview.example.com","sha":"abc1234def","http":200,"mode":"docker"},"14":{"number":14,"title":"Dark mode","status":"building","port":42001},"9":{"number":9,"title":"Old","status":"waiting"}}}
        @@repo {"comment":false,"cpus":"0.5","max":1,"memory":"256m","port":80,"repo":"acme/docs"}
        @@state {}
        """
        let s = PRPreviews.parseStatus(out)
        #expect(s.installed && s.https && s.docker)
        #expect(s.repos.count == 2)
        #expect(s.repos[0].previews.map(\.number) == [14, 12, 9])
        #expect(s.repos[0].previews[1].status == .ready && s.repos[0].previews[1].link == "https://pr-12.preview.example.com")
        #expect(s.repos[0].checked == Date(timeIntervalSince1970: 1_764_500_000))
        #expect(s.repos[1].config.slug == "acme-docs" && s.repos[1].previews.isEmpty)
    }

    /// The checker end to end with stand-ins for `gh`, `docker` (its "container" is a small HTTP server on the
    /// preview port) and `crontab`, and a real git remote with pull request refs: the newest pull request is built
    /// and answers; the older one waits (limit 1); closing the newest removes its preview and builds the other.
    @Test func checkerLifecycle() async throws {
        let h = NSTemporaryDirectory() + "prev-" + UUID().uuidString.prefix(8)
        let bin = h + "/bin"
        let fm = FileManager.default
        try fm.createDirectory(atPath: bin, withIntermediateDirectories: true)
        defer {
            for f in (try? fm.contentsOfDirectory(atPath: h)) ?? [] where f.hasPrefix("pid-") {
                if let pid = Int32((try? String(contentsOfFile: h + "/" + f, encoding: .utf8)) ?? "") { kill(pid, SIGTERM) }
            }
            try? fm.removeItem(atPath: h)
        }
        func tool(_ name: String, _ body: String) throws {
            try ("#!/usr/bin/env python3\nimport json, os, signal, subprocess, sys\nH = \(String(reflecting: h))\na = sys.argv[1:]\n" + body)
                .write(toFile: bin + "/" + name, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin + "/" + name)
        }
        try tool("gh", """
            open(H + "/gh-calls", "a").write(json.dumps(a) + "\\n")
            if a[:2] == ["pr", "list"]: print(open(H + "/prs.json").read())
            """)
        try tool("docker", """
            open(H + "/docker-calls", "a").write(json.dumps(a) + "\\n")
            if a[0] == "run":
                name = a[a.index("--name") + 1]; port = a[a.index("-p") + 1].split(":")[1]
                p = subprocess.Popen([sys.executable, "-m", "http.server", port, "--bind", "127.0.0.1"], cwd=H, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
                open(H + "/pid-" + name, "w").write(str(p.pid)); print("container")
            elif a[0] == "rm":
                f = H + "/pid-" + a[-1]
                if os.path.exists(f): os.kill(int(open(f).read()), signal.SIGTERM); os.remove(f)
            """)
        try tool("crontab", """
            f = H + "/crontab"
            if a == ["-l"]:
                if not os.path.exists(f): sys.exit(1)
                print(open(f).read(), end="")
            elif a == ["-"]: open(f, "w").write(sys.stdin.read())
            elif a == ["-r"] and os.path.exists(f): os.remove(f)
            """)
        let shell = LocalShell()
        let env = "HOME='\(h)' PATH='\(bin)':/usr/bin:/bin"
        func sh(_ c: String) async throws -> String { try await shell.run("\(env) /bin/sh -c \(ShellQuote.quote(c))", timeout: .seconds(120)).stdout }

        // A remote with two pull requests.
        _ = try await sh("""
            set -e; cd \(h); git init -q --bare remote.git; git init -q work; cd work
            git config user.email t@example.com; git config user.name t
            echo 'FROM nginx:1.29-alpine' > Dockerfile; echo one > index.html; git add -A; git commit -qm one
            git push -q ../remote.git HEAD:refs/pull/7/head
            echo two > index.html; git commit -qam two; git push -q ../remote.git HEAD:refs/pull/8/head
            """)
        func prs(_ list: [(Int, String)], forks: Set<Int> = []) async throws {
            let sha = { (n: Int) in "sha-\(n)" }
            let json = "[" + list.map { #"{"number":\#($0.0),"headRefOid":"\#(sha($0.0))","title":"\#($0.1)","url":"https://github.com/acme/shop/pull/\#($0.0)","headRefName":"b\#($0.0)","isCrossRepository":\#(forks.contains($0.0))}"# }.joined(separator: ",") + "]"
            try json.write(toFile: h + "/prs.json", atomically: true, encoding: .utf8)
        }
        try await prs([(8, "Dark mode"), (7, "New checkout")])

        let config = PRPreviews.Config(repo: "acme/shop", port: 80, max: 1, domain: "preview.example.com", comment: true, remote: h + "/remote.git")
        #expect(try await sh(PRPreviews.installCommand(config)!).contains("@@ok"))
        #expect(try String(contentsOfFile: h + "/crontab", encoding: .utf8).contains("prev.py tick >/dev/null 2>&1 # deckhand-previews"))

        func status(until done: (PRPreviews.Repo) -> Bool) async throws -> PRPreviews.Repo? {
            for _ in 0..<60 {
                if let r = PRPreviews.parseStatus(try await sh(PRPreviews.statusCommand)).repos.first, done(r) { return r }
                try await Task.sleep(for: .seconds(1))
            }
            return PRPreviews.parseStatus(try await sh(PRPreviews.statusCommand)).repos.first
        }
        let first = try #require(try await status { $0.previews.first { $0.number == 8 }?.status == .ready })
        let p8 = try #require(first.previews.first { $0.number == 8 })
        #expect(p8.status == .ready && p8.http == 200 && p8.mode == "docker", "\(p8)")
        #expect(p8.httpsError == "HTTPS isn't set up on this server" && p8.link == nil)
        #expect(first.previews.first { $0.number == 7 }?.status == .waiting)
        #expect(try await sh("cat \(PRPreviews.directory)/acme-shop/pr-8/index.html") == "two\n", "the pull request's own commit")
        let calls = try String(contentsOfFile: h + "/docker-calls", encoding: .utf8)
        #expect(calls.contains(#"["build", "-q", "-t", "deckhand-pr-acme-shop:8""#))
        #expect(calls.contains(#""--memory", "512m", "--cpus", "1", "--pids-limit", "512""#))
        #expect(calls.contains(#""-p", "127.0.0.1:\#(p8.port!):80""#), "only on localhost")
        #expect(!((try? String(contentsOfFile: h + "/gh-calls", encoding: .utf8)) ?? "").contains("comment"), "no link, no comment")
        #expect(try await sh(PRPreviews.logCommand(slug: "acme-shop", number: 8)!).contains("Preview of #8"))

        // #8 is closed: its preview goes, #7 gets one.
        try await prs([(7, "New checkout")])
        _ = try await sh("python3 \(PRPreviews.directory)/prev.py tick")
        let second = try #require(try await status { $0.previews.first?.status == .ready })
        #expect(second.previews.map(\.number) == [7])
        #expect(try await sh("[ -d \(PRPreviews.directory)/acme-shop/pr-8 ] && echo left || echo gone") == "gone\n")
        #expect(!fm.fileExists(atPath: h + "/pid-deckhand-pr-acme-shop-8"), "container removed")
        #expect(try String(contentsOfFile: h + "/docker-calls", encoding: .utf8).contains(#"["rmi", "-f", "deckhand-pr-acme-shop:8"]"#))

        // A rebuild request is picked up even with the same commit.
        _ = try await sh(PRPreviews.rebuildCommand(slug: "acme-shop", number: 7)!)
        let rebuilt = try await status { r in r.previews.first.map { ($0.started ?? 0) > (second.previews[0].started ?? 0) && $0.status == .ready } ?? false }
        #expect(rebuilt?.previews.first?.status == .ready)

        // Pull requests from forks are never built, not even on request; a running preview of one is removed.
        try await prs([(9, "Totally harmless"), (7, "New checkout")], forks: [9])
        _ = try await sh("python3 \(PRPreviews.directory)/prev.py tick")
        _ = try await sh(PRPreviews.rebuildCommand(slug: "acme-shop", number: 9)!)
        let withFork = try #require(try await status { $0.previews.first { $0.number == 9 }?.status == .failed })
        #expect(withFork.previews.first { $0.number == 9 }?.error?.contains("fork") == true)
        #expect(withFork.previews.first { $0.number == 7 }?.status == .ready, "the repository's own one stays")
        try await prs([(7, "New checkout")], forks: [7])
        _ = try await sh("python3 \(PRPreviews.directory)/prev.py tick")
        let forked = try #require(try await status { $0.previews.first?.status == .failed })
        #expect(forked.previews.first?.error?.contains("fork") == true)
        #expect(!fm.fileExists(atPath: h + "/pid-deckhand-pr-acme-shop-7"), "its container is gone")
        let dockerCalls = try String(contentsOfFile: h + "/docker-calls", encoding: .utf8)
        #expect(!dockerCalls.contains("acme-shop:9") && !dockerCalls.contains("pr-9"), "nothing of the fork ran")

        // An older checker on the server is replaced when the app reads the status.
        _ = try await sh("echo '# old' >> \(PRPreviews.directory)/prev.py")
        #expect(try await sh(PRPreviews.statusCommand).contains("@@updated"))
        #expect(!(try await sh(PRPreviews.statusCommand)).contains("@@updated"), "only when it differs")
        #expect(try await sh("cat \(PRPreviews.directory)/prev.py") == PRPreviews.script + "\n")

        // Turning it off removes everything, the cron line last.
        #expect(try await sh(PRPreviews.dropCommand(slug: "acme-shop")!).contains("@@dropping"))
        for _ in 0..<30 where fm.fileExists(atPath: h + "/.deckhand/previews/acme-shop") || fm.fileExists(atPath: h + "/crontab") {
            try await Task.sleep(for: .seconds(1))
        }
        #expect(!fm.fileExists(atPath: h + "/.deckhand/previews/acme-shop"))
        #expect(!fm.fileExists(atPath: h + "/pid-deckhand-pr-acme-shop-7"))
        #expect(!fm.fileExists(atPath: h + "/crontab"), "cron line removed with the last repository")
    }
}
