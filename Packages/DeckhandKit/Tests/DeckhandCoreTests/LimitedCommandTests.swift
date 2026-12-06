import DeckhandCore
import Foundation
import Testing

/// `ShellQuote.limited` runs on Linux (with `timeout`) and on a Mac (without it, through perl).
struct LimitedCommandTests {
    let sh = LocalShell()

    @Test func passesOutputAndExitCode() async throws {
        let r = try await sh.run(ShellQuote.limited("echo \"it's $((2 + 3))\"; echo err >&2; exit 7", seconds: 20), timeout: .seconds(30))
        #expect(r.stdout == "it's 5\n")
        #expect(r.stderr.contains("err"))
        #expect(r.exitCode == 7)
    }

    @Test func stopsAtTheLimitWithTheWholeProcessGroup() async throws {
        let marker = FileManager.default.temporaryDirectory.appending(path: "limited-\(UUID().uuidString.prefix(6))").path
        let start = Date()
        let r = try await sh.run(ShellQuote.limited("(sleep 4; touch '\(marker)') & sleep 30", seconds: 1), timeout: .seconds(40))
        #expect(r.exitCode == 124)
        #expect(Date().timeIntervalSince(start) < 10)
        try await Task.sleep(for: .seconds(5))
        #expect(!FileManager.default.fileExists(atPath: marker), "a child of the command outlived the limit")
        try? FileManager.default.removeItem(atPath: marker)
    }

    /// Without `timeout` on the PATH (a Mac), perl keeps the limit.
    @Test func worksWithoutTheTimeoutCommand() async throws {
        let bin = FileManager.default.temporaryDirectory.appending(path: "limited-bin-\(UUID().uuidString.prefix(6))").path
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: bin) }
        for tool in ["sh", "bash", "perl", "sleep", "echo"] {
            let path = ["/bin/\(tool)", "/usr/bin/\(tool)"].first { FileManager.default.isExecutableFile(atPath: $0) }
            if let path { try FileManager.default.createSymbolicLink(atPath: "\(bin)/\(tool)", withDestinationPath: path) }
        }
        let ok = try await sh.run("PATH='\(bin)' " + ShellQuote.limited("echo hi", seconds: 5, login: false), timeout: .seconds(20))
        #expect(ok.stdout == "hi\n" && ok.exitCode == 0, "\(ok)")
        let slow = try await sh.run("PATH='\(bin)' " + ShellQuote.limited("sleep 20", seconds: 1, login: false), timeout: .seconds(30))
        #expect(slow.exitCode == 124, "\(slow)")
    }
}
