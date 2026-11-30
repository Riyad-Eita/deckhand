import DeckhandCore
import Foundation
import Testing
@testable import DeckhandSSH

/// What the Files app extension does, against a real server (DECKHAND_TEST_HOST/PORT/USER/KEY; skipped without):
/// item info, streamed upload and download of a file bigger than one chunk, move, and delete — in a temp folder.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["DECKHAND_TEST_HOST"] != nil), .serialized)
struct LiveFilesDomainTests {
    @Test func streamAndMove() async throws {
        let env = ProcessInfo.processInfo.environment
        let key = try String(contentsOfFile: (env["DECKHAND_TEST_KEY"]! as NSString).expandingTildeInPath, encoding: .utf8)
        let c = SSHConnection(endpoint: SSHEndpoint(host: env["DECKHAND_TEST_HOST"]!, port: Int(env["DECKHAND_TEST_PORT"] ?? "22")!, username: env["DECKHAND_TEST_USER"]!),
                              credential: .privateKey(key, passphrase: nil))
        try await c.connect(pinnedHostKey: nil, trustNewHostKey: { _, _ in true })
        let dir = "/tmp/deckhand-files-\(UUID().uuidString.prefix(8).lowercased())"
        _ = try await c.run("mkdir -p \(dir)", timeout: .seconds(10))

        // 1.5 MB of varied bytes: several chunks each way.
        var bytes = Data(count: 1_500_000)
        for i in 0..<bytes.count { bytes[i] = UInt8(truncatingIfNeeded: i &* 31 &+ i >> 7) }
        let local = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try bytes.write(to: local)
        defer { try? FileManager.default.removeItem(at: local) }
        try await c.uploadFile(from: local, to: "\(dir)/big file.bin")
        #expect(try await c.run("ls \(dir)", timeout: .seconds(10)).stdout == "big file.bin\n", "no part file left")

        let info = try #require(FilesDomain.parseInfo(try await c.run(FilesDomain.infoCommand("\(dir)/big file.bin")!, timeout: .seconds(10)).stdout))
        #expect(info.size == 1_500_000 && info.kind == .file)

        let back = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: back) }
        #expect(try await c.downloadFile("\(dir)/big file.bin", to: back) == 1_500_000)
        #expect(try Data(contentsOf: back) == bytes)

        #expect(try await c.run(FilesDomain.moveCommand(from: "\(dir)/big file.bin", to: "\(dir)/moved.bin")!, timeout: .seconds(10)).stdout.contains("@@ok"))
        let folder = try await RemoteFiles.list(dir, shell: c)
        #expect(folder.entries.map(\.name) == ["moved.bin"])
        try await RemoteFiles.delete("\(dir)/moved.bin", shell: c)
        #expect(FilesDomain.parseInfo(try await c.run(FilesDomain.infoCommand("\(dir)/moved.bin")!, timeout: .seconds(10)).stdout) == nil)
        _ = try await c.run("rm -rf \(dir)", timeout: .seconds(10))
        await c.disconnect()
    }
}
