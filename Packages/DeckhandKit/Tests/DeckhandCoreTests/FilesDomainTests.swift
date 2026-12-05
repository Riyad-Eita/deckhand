import Foundation
import Testing
@testable import DeckhandCore

struct FilesDomainTests {
    @Test func paths() {
        #expect(FilesDomain.isValidPath("/home/me/a b.txt"))
        #expect(!FilesDomain.isValidPath("home/me"))
        #expect(!FilesDomain.isValidPath("/home/me/../root"))
        #expect(!FilesDomain.isValidPath("/home/./me"))
        #expect(!FilesDomain.isValidPath("/a\nb"))
        #expect(FilesDomain.join("/", "etc") == "/etc" && FilesDomain.join("/home/me", "x") == "/home/me/x")
        #expect(FilesDomain.parent("/home/me/x") == "/home/me" && FilesDomain.parent("/etc") == "/" && FilesDomain.parent("/") == "/")
        #expect(FilesDomain.name("/home/me/x.txt") == "x.txt")
        #expect(FilesDomain.isInside("/home/me/x", root: "/home/me") && FilesDomain.isInside("/home/me", root: "/home/me"))
        #expect(!FilesDomain.isInside("/home/meow", root: "/home/me") && FilesDomain.isInside("/etc", root: "/"))
        #expect(FilesDomain.moveCommand(from: "/home/me/a", to: "/home/me/../b") == nil)
        #expect(FilesDomain.moveCommand(from: "/", to: "/x") == nil)
        #expect(FilesDomain.infoCommand("relative") == nil)
    }

    @Test func sharedServersRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(FilesDomain.load(from: dir).isEmpty)
        let s = FilesDomain.SharedServer(id: "A", name: "shop", host: "example.com", port: 22, user: "me", password: false, hostKey: "ssh-ed25519 AAAA", root: "/home/me")
        try FilesDomain.save([s], to: dir)
        #expect(FilesDomain.load(from: dir) == [s])
        let raw = try String(contentsOf: FilesDomain.storeURL(in: dir), encoding: .utf8)
        #expect(!raw.contains("password\":\"") && raw.contains("\"password\":false"), "no secrets in the file")
    }

    /// Info, move and the listing on this machine (same commands as on a server).
    @Test func infoAndMoveHere() async throws {
        let dir = (NSTemporaryDirectory() as NSString).resolvingSymlinksInPath + "/files-" + UUID().uuidString.prefix(8)
        try FileManager.default.createDirectory(atPath: dir + "/sub", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try "hello".write(toFile: dir + "/a b.txt", atomically: true, encoding: .utf8)
        let shell = LocalShell()
        func sh(_ c: String?) async throws -> String { try await shell.run(c!, timeout: .seconds(20)).stdout }
        // BSD find has no -printf: on macOS the info falls back to nothing, which the extension treats as missing.
        let hasGNUFind = try await sh("find . -maxdepth 0 -printf '' 2>/dev/null && echo yes") == "yes\n"
        if hasGNUFind {
            let f = try #require(FilesDomain.parseInfo(try await sh(FilesDomain.infoCommand(dir + "/a b.txt"))))
            #expect(f.name == "a b.txt" && f.size == 5 && f.kind == .file)
        }
        #expect(try await sh(FilesDomain.moveCommand(from: dir + "/a b.txt", to: dir + "/sub/c.txt")).contains("@@ok"))
        try "x".write(toFile: dir + "/d.txt", atomically: true, encoding: .utf8)
        #expect(try await sh(FilesDomain.moveCommand(from: dir + "/d.txt", to: dir + "/sub/c.txt")).contains("@@exists"))
        #expect(try String(contentsOfFile: dir + "/sub/c.txt", encoding: .utf8) == "hello", "never over an existing item")
    }

    @Test func conflictCopyNames() {
        #expect(FilesDomain.conflictName("notes.txt") == "notes (conflict).txt")
        #expect(FilesDomain.conflictName("notes.txt", attempt: 3) == "notes (conflict 3).txt")
        #expect(FilesDomain.conflictName("site.tar.gz") == "site.tar (conflict).gz")
        #expect(FilesDomain.conflictName(".env") == ".env (conflict)", "a hidden file keeps its whole name")
        #expect(FilesDomain.conflictName("Makefile") == "Makefile (conflict)")
    }
}
