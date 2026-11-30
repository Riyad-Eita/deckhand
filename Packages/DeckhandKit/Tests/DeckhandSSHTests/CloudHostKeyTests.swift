import DeckhandCore
import Foundation
import Testing
@testable import DeckhandSSH

/// A new cloud server gets a host key made on the device (cloud-init `ssh_keys`), so OpenSSH must accept it.
@Suite struct CloudHostKeyTests {
    @Test func openSSHReadsTheHostKeyMadeOnTheDevice() async throws {
        let pair = SSHKeys.generateEd25519(comment: "host")
        let dir = FileManager.default.temporaryDirectory.appending(path: "hk-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "ssh_host_ed25519_key").path
        FileManager.default.createFile(atPath: file, contents: Data(pair.privateKey.utf8), attributes: [.posixPermissions: 0o600])
        // ssh-keygen derives the public key from the private file exactly like sshd loads it.
        let r = try await LocalShell().run("ssh-keygen -y -f '\(file)'", timeout: .seconds(10))
        #expect(r.exitCode == 0, "\(r.stderr)")
        #expect(CloudNewServer.keyOnly(r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) == CloudNewServer.keyOnly(pair.publicKey))
        // And the cloud-init block carries it unchanged.
        let user = CloudNewServer(name: "x", region: "r", plan: "p", loginPublicKey: "", hostPrivateKey: pair.privateKey, hostPublicKey: pair.publicKey).userData
        let block = user.components(separatedBy: "ed25519_private: |\n")[1].components(separatedBy: "\n  ed25519_public")[0]
        let restored = block.split(separator: "\n").map { $0.dropFirst(4) }.joined(separator: "\n")
        #expect(restored == pair.privateKey.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The whole idea end to end: a real (unprivileged, local) sshd uses the host key made on the device, and Deckhand
    /// connects with it pinned from the start — the "trust this server?" question is never asked.
    @Test func firstConnectIsAlreadyPinned() async throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd") else { return }
        let host = SSHKeys.generateEd25519(comment: "host"), login = SSHKeys.generateEd25519(comment: "deckhand")
        let dir = FileManager.default.temporaryDirectory.appending(path: "hk-\(UUID().uuidString.prefix(6))").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: dir + "/hk", contents: Data(host.privateKey.utf8), attributes: [.posixPermissions: 0o600])
        FileManager.default.createFile(atPath: dir + "/ak", contents: Data((login.publicKey + "\n").utf8), attributes: [.posixPermissions: 0o600])
        let port: Int = {   // a free port from the system (random ranges collide with other suites)
            let fd = socket(AF_INET, SOCK_STREAM, 0); defer { close(fd) }
            var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_addr.s_addr = inet_addr("127.0.0.1")
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) } }
            _ = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
            return Int(UInt16(bigEndian: a.sin_port))
        }()
        let config = "Port \(port)\nListenAddress 127.0.0.1\nHostKey \(dir)/hk\nAuthorizedKeysFile \(dir)/ak\nPidFile \(dir)/pid\nUsePAM no\nStrictModes no\nPasswordAuthentication no\n"
        try config.write(toFile: dir + "/cfg", atomically: true, encoding: .utf8)
        let shell = LocalShell()
        _ = try await shell.run("(/usr/sbin/sshd -D -f '\(dir)/cfg' >/dev/null 2>&1 &); for i in $(seq 50); do nc -z 127.0.0.1 \(port) && break; sleep 0.1; done", timeout: .seconds(15))
        defer { Task { _ = try? await shell.run("kill $(cat '\(dir)/pid') 2>/dev/null; rm -rf '\(dir)'", timeout: .seconds(5)) } }

        let user = ProcessInfo.processInfo.environment["USER"] ?? NSUserName()
        let conn = SSHConnection(endpoint: SSHEndpoint(host: "127.0.0.1", port: port, username: user), credential: .privateKey(login.privateKey, passphrase: nil))
        try await conn.connect(pinnedHostKey: CloudNewServer.keyOnly(host.publicKey)) { _, _ in
            Issue.record("Deckhand asked to trust a server whose key it made itself")
            return false
        }
        let r = try await conn.runVerbatim("echo pinned")   // run() wraps in GNU timeout, which macOS lacks
        #expect(r.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "pinned")
        await conn.disconnect()

        // A different pinned key is refused.
        let other = SSHKeys.generateEd25519(comment: "x")
        let wrong = SSHConnection(endpoint: SSHEndpoint(host: "127.0.0.1", port: port, username: user), credential: .privateKey(login.privateKey, passphrase: nil))
        await #expect(throws: (any Error).self) { try await wrong.connect(pinnedHostKey: CloudNewServer.keyOnly(other.publicKey)) { _, _ in true } }
    }
}
