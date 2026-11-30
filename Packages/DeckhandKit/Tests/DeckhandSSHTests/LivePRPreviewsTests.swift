import Foundation
import Testing
@testable import DeckhandCore
@testable import DeckhandSSH

/// Pull request previews on a real Docker host (DECKHAND_PREVIEW_HOST/PORT/USER/KEY; skipped without). Runs with a
/// throwaway HOME (no cron line), a stand-in `gh` and a bare git remote on the server: one pull request with a
/// Dockerfile, one with a compose file. Both are built and answer with their own content, limits apply, other
/// compose services publish nothing, and closing the pull requests removes containers, images, volumes and folders.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["DECKHAND_PREVIEW_HOST"] != nil), .serialized)
struct LivePRPreviewsTests {
    func connection() async throws -> SSHConnection {
        let env = ProcessInfo.processInfo.environment
        let key = try String(contentsOfFile: (env["DECKHAND_PREVIEW_KEY"]! as NSString).expandingTildeInPath, encoding: .utf8)
        let c = SSHConnection(endpoint: SSHEndpoint(host: env["DECKHAND_PREVIEW_HOST"]!, port: Int(env["DECKHAND_PREVIEW_PORT"] ?? "22")!, username: env["DECKHAND_PREVIEW_USER"]!),
                              credential: .privateKey(key, passphrase: nil))
        try await c.connect(pinnedHostKey: nil, trustNewHostKey: { _, _ in true })
        return c
    }

    @Test func dockerfileAndComposePreviews() async throws {
        let c = try await connection()
        let id = String(UUID().uuidString.lowercased().filter(\.isHexDigit).prefix(8))
        let home = "/tmp/dhprev-\(id)", repo = "dhtest/p\(id)", slug = PRPreviews.slug(repo)
        let env = "export HOME=\(home) PATH=\(home)/.local/bin:$PATH; "
        func sh(_ cmd: String, timeout: Int = 120) async throws -> String { try await c.run(env + cmd, timeout: .seconds(timeout)).stdout }
        defer { Task { [c] in
            _ = try? await c.run("for x in $(docker ps -aq --filter name=deckhand-pr-\(slug)); do docker rm -f -v $x; done >/dev/null 2>&1; docker images -q 'deckhand-pr-\(slug)*' | xargs -r docker rmi -f >/dev/null 2>&1; rm -rf \(home)", timeout: .seconds(120))
            await c.disconnect()
        } }

        _ = try await sh("""
            set -e; mkdir -p \(home)/.local/bin; cd \(home)
            printf '#!/bin/sh\\n[ "$1 $2" = "pr list" ] && cat %s/prs.json\\nexit 0\\n' \(home) > .local/bin/gh; chmod +x .local/bin/gh
            git init -q --bare remote.git; git init -q work; cd work; git config user.email t@example.com; git config user.name t
            printf 'FROM nginx:1.29-alpine\\nCOPY index.html /usr/share/nginx/html/index.html\\n' > Dockerfile
            echo from-dockerfile > index.html; git add -A; git commit -qm one; git push -q ../remote.git HEAD:refs/pull/1/head
            echo from-compose > index.html
            printf 'services:\\n  web:\\n    build: .\\n    container_name: fixed-web-\(id)\\n    ports: ["18080:80"]\\n  side:\\n    image: busybox\\n    command: sleep 3600\\n    ports: ["18081:80"]\\n' > compose.yaml
            git add -A; git commit -qm two; git push -q ../remote.git HEAD:refs/pull/2/head
            echo '[{"number":2,"headRefOid":"b","title":"Compose","url":"u","headRefName":"two"},{"number":1,"headRefOid":"a","title":"Dockerfile","url":"u","headRefName":"one"}]' > \(home)/prs.json
            """)
        let config = PRPreviews.Config(repo: repo, port: 80, service: "web", memory: "128m", cpus: "0.5", max: 2, remote: "\(home)/remote.git")
        _ = try await sh("""
            D=\(PRPreviews.directory); mkdir -p $D/\(slug)
            printf '%s\\n' \(ShellQuote.quote(PRPreviews.script)) > $D/prev.py
            printf '%s\\n' \(ShellQuote.quote(config.json)) > $D/\(slug)/config.json
            python3 $D/prev.py tick
            """, timeout: 900)

        let repoStatus = try #require(PRPreviews.parseStatus(try await sh(PRPreviews.statusCommand)).repos.first)
        let p1 = try #require(repoStatus.previews.first { $0.number == 1 }), p2 = try #require(repoStatus.previews.first { $0.number == 2 })
        let log1 = try await sh(PRPreviews.logCommand(slug: slug, number: 1)!), log2 = try await sh(PRPreviews.logCommand(slug: slug, number: 2)!)
        #expect(p1.status == .ready && p1.mode == "docker", "\(p1) \(log1)")
        #expect(p2.status == .ready && p2.mode == "compose", "\(p2) \(log2)")
        #expect(try await sh("curl -s 127.0.0.1:\(p1.port ?? 0)") == "from-dockerfile\n")
        #expect(try await sh("curl -s 127.0.0.1:\(p2.port ?? 0)") == "from-compose\n")
        #expect(try await sh("docker inspect -f '{{.HostConfig.Memory}} {{.HostConfig.NanoCpus}}' deckhand-pr-\(slug)-1") == "134217728 500000000\n")
        let composeContainers = try await sh("docker ps --filter label=com.docker.compose.project=deckhand-pr-\(slug)-2 --format '{{.Names}} {{.Ports}}'")
        #expect(!composeContainers.contains("fixed-web-\(id)"), "fixed container names are dropped: \(composeContainers)")
        #expect(!composeContainers.contains("18080") && !composeContainers.contains("18081"), "only the preview port is published: \(composeContainers)")
        #expect(composeContainers.contains("127.0.0.1:\(p2.port ?? 0)->80/tcp"))
        #expect(try await sh("docker inspect -f '{{.HostConfig.Memory}}' $(docker ps -q --filter label=com.docker.compose.project=deckhand-pr-\(slug)-2 --filter label=com.docker.compose.service=side)") == "134217728\n")

        // Both pull requests close.
        _ = try await sh("echo '[]' > \(home)/prs.json; python3 \(PRPreviews.directory)/prev.py tick", timeout: 300)
        #expect(PRPreviews.parseStatus(try await sh(PRPreviews.statusCommand)).repos.first?.previews.isEmpty == true)
        let left = try await sh("""
            docker ps -aq --filter name=deckhand-pr-\(slug); docker ps -aq --filter label=com.docker.compose.project=deckhand-pr-\(slug)-2
            docker images -q 'deckhand-pr-\(slug)*'; docker volume ls -q --filter label=com.docker.compose.project=deckhand-pr-\(slug)-2
            ls -d \(home)/.deckhand/previews/\(slug)/pr-* 2>/dev/null; true
            """)
        #expect(left.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "left behind: \(left)")
        _ = try await c.run("rm -rf \(home)", timeout: .seconds(60))
    }
}
