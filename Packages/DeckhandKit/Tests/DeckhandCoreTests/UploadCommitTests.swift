import Foundation
import Testing
@testable import DeckhandCore

#if os(macOS)
/// Saving over an existing file (the Files app uploads to a part file first) keeps what the old one was.
struct UploadCommitTests {
    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "upload-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func commit(_ part: URL, _ target: URL) async throws -> Int32 {
        try await LocalShell().run(RemoteFiles.commitUploadCommand(part: part.path, to: target.path), timeout: .seconds(10)).exitCode
    }

    private func mode(_ url: URL) throws -> Int {
        try #require(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
    }

    @Test func keepsThePermissions() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appending(path: "deploy.sh"), part = dir.appending(path: "deploy.sh.deckhand-part")
        try Data("old".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o750], ofItemAtPath: script.path)
        try Data("new".utf8).write(to: part)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: part.path)

        #expect(try await commit(part, script) == 0)
        #expect(try String(contentsOf: script, encoding: .utf8) == "new")
        #expect(try mode(script) == 0o750)
        #expect(!FileManager.default.fileExists(atPath: part.path))
    }

    @Test func writesThroughASymlink() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let real = dir.appending(path: "shop.conf"), link = dir.appending(path: "enabled.conf")
        let part = dir.appending(path: "enabled.conf.deckhand-part")
        try Data("old".utf8).write(to: real)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "shop.conf")
        try Data("new".utf8).write(to: part)

        #expect(try await commit(part, link) == 0)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == "shop.conf")
        #expect(try String(contentsOf: real, encoding: .utf8) == "new")
        #expect(!FileManager.default.fileExists(atPath: part.path))
    }

    @Test func movesANewFileIn() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let target = dir.appending(path: "it's new.txt"), part = dir.appending(path: "it's new.txt.deckhand-part")
        try Data("hi".utf8).write(to: part)

        #expect(try await commit(part, target) == 0)
        #expect(try String(contentsOf: target, encoding: .utf8) == "hi")
        #expect(!FileManager.default.fileExists(atPath: part.path))
    }
}
#endif
