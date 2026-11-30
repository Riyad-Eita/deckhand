import DeckhandCore
import Foundation
import Testing
@testable import DeckhandSSH

/// A real twin on a Docker host (DECKHAND_TWIN_HOST/PORT/USER/KEY; skipped without): a test nginx with a named
/// volume is cloned, the change runs on the twin only, checks pass, the change is applied to the real one, and
/// everything is removed again.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["DECKHAND_TWIN_HOST"] != nil), .serialized)
struct LiveTwinTests {
    func connection() async throws -> SSHConnection {
        let env = ProcessInfo.processInfo.environment
        let key = try String(contentsOfFile: (env["DECKHAND_TWIN_KEY"]! as NSString).expandingTildeInPath, encoding: .utf8)
        let c = SSHConnection(endpoint: SSHEndpoint(host: env["DECKHAND_TWIN_HOST"]!, port: Int(env["DECKHAND_TWIN_PORT"] ?? "22")!, username: env["DECKHAND_TWIN_USER"]!),
                              credential: .privateKey(key, passphrase: nil))
        try await c.connect(pinnedHostKey: nil, trustNewHostKey: { _, _ in true })
        return c
    }

    @Test func rehearseThenApply() async throws {
        let c = try await connection()
        let tag = Twin.makeID(), real = "deckhand-twintest-\(tag)", vol = "deckhand-twintest-\(tag)-html"
        func sh(_ cmd: String) async throws -> String { try await c.run(cmd, timeout: .seconds(180)).stdout }
        _ = try await sh("docker volume create \(vol) >/dev/null && docker run --rm -v \(vol):/h busybox sh -c 'echo v1 > /h/index.html' && docker run -d --name \(real) -v \(vol):/usr/share/nginx/html nginx:1.29-alpine >/dev/null; echo ok")

        #expect(Twin.parseList(try await sh(Twin.listCommand)).contains { $0.name == real })
        let id = Twin.makeID()
        var r = Twin.Result()
        Twin.merge(try await sh(Twin.createCommand(container: real, id: id)!), into: &r)
        #expect(r.created && r.error == nil, "\(r.error ?? "")")
        #expect(r.copiedVolumes == [vol])

        let change = "echo v2 > /usr/share/nginx/html/index.html && nginx -t"
        let exec = try await sh(Twin.execCommand(in: Twin.twinName(id), commands: change)!)
        Twin.merge(exec, into: &r)
        #expect(r.changeExit == 0, "\(exec)")
        Twin.merge(try await sh(Twin.checkCommand(container: real, id: id, check: .init(port: 80, path: "/"))!), into: &r)
        #expect(r.running && r.http == 200 && r.passed, "\(r)")
        #expect(try await sh("docker exec \(Twin.twinName(id)) cat /usr/share/nginx/html/index.html") == "v2\n")
        #expect(try await sh("docker exec \(real) cat /usr/share/nginx/html/index.html") == "v1\n", "the real service is untouched")
        // The twin can't reach the outside world.
        #expect(try await sh("docker exec \(Twin.twinName(id)) sh -c 'wget -q -T 3 -O /dev/null http://1.1.1.1 && echo out || echo isolated'") == "isolated\n")

        _ = try await sh(Twin.execCommand(in: real, commands: change)!)
        #expect(try await sh("docker exec \(real) cat /usr/share/nginx/html/index.html") == "v2\n")

        _ = try await sh(Twin.removeCommand(container: real, id: id)!)
        let left = try await sh("docker ps -a --filter label=deckhand.twin=\(id) -q; docker volume ls -q --filter label=deckhand.twin=\(id); docker network ls -q --filter label=deckhand.twin=\(id)")
        #expect(left.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "left behind: \(left)")
        await cleanup(c, real: real, vol: vol)
    }

    func cleanup(_ c: SSHConnection, real: String, vol: String) async {
        _ = try? await c.run("docker rm -f \(real) >/dev/null 2>&1; docker volume rm -f \(vol) >/dev/null 2>&1", timeout: .seconds(60))
        await c.disconnect()
    }
}
