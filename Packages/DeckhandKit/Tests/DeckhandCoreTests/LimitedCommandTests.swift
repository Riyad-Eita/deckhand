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
        #expect(Date().timeIntervalSince(start) < 25)   // well before `sleep 30` ends; busy CI runners are slow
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

/// The dashboard's numbers on a Mac as a server (no /proc there).
struct MacServerStatsTests {
    @Test func parsesAPercentageForCPU() throws {
        let s = try #require(ServerStats.parse("""
        @@darwin
        @@cpupct
        12.5
        @@mem
        MemTotal: 16777216 kB
        MemAvailable: 8388608 kB
        SwapTotal: 2097152 kB
        SwapFree: 1048576 kB
        @@load
         1.50 1.25 1.00
        @@uptime
        3600
        @@cores
        8
        @@df
        Filesystem 1024-blocks Used Available Capacity Mounted on
        /dev/disk3s1s1 482797652 300000000 182797652 3% /
        /dev/disk5s1 1000000 400000 600000 40% /Volumes/Backup Disk
        """))
        #expect(s.cpu == 0.125 && s.cores == 8 && s.load.0 == 1.5 && s.uptime == 3600)
        #expect(s.memUsedFraction == 0.5)
        #expect(s.disks.map(\.mount) == ["/", "/Volumes/Backup Disk"])
        #expect(s.isMac)
    }

    #if os(macOS)
    @Test func probesThisMac() async throws {
        let r = try await LocalShell().run(ServerStats.probeCommand, timeout: .seconds(30))
        let s = try #require(ServerStats.parse(r.stdout), "\(r.stdout)\n\(r.stderr)")
        #expect(s.cores > 0 && s.memTotalKB > 1_000_000 && s.memAvailableKB > 0 && s.memAvailableKB < s.memTotalKB)
        #expect(s.uptime > 0 && s.load.0 >= 0 && (0...1).contains(s.cpu))
        let root = try #require(s.disks.first { $0.mount == "/" })
        #expect(root.usedFraction > 0.05, "the start volume counts the whole container")
        #expect(s.isMac)
    }
    #endif
}

#if os(macOS)
/// Processes on a Mac as a server: `ps` samples written as /proc stat lines.
struct MacProcessesTests {
    @Test func listsThisMacsProcesses() async throws {
        let busy = Process()
        busy.executableURL = URL(fileURLWithPath: "/usr/bin/yes")
        busy.standardOutput = FileHandle.nullDevice
        try busy.run()
        defer { busy.terminate() }
        let r = try await LocalShell().run(Processes.command, timeout: .seconds(30))
        let snap = try #require(Processes.parse(r.stdout), "\(r.stderr)")
        #expect(snap.cores > 0 && snap.memTotalKB > 1_000_000 && !snap.me.isEmpty)
        let yes = try #require(snap.processes.first { $0.pid == Int(busy.processIdentifier) })
        #expect(yes.name == "yes" && yes.user == snap.me && yes.cpu > 0, "\(yes)")   // busy CI runners give it little time
        #expect(yes.rssKB > 0 && (yes.elapsed ?? -1) >= 0)
        let launchd = try #require(snap.processes.first { $0.pid == 1 })
        #expect(launchd.name == "launchd" && launchd.user == "root" && (launchd.elapsed ?? 0) > 60)
        #expect(!snap.processes.contains { $0.command.hasPrefix("ps -A") }, "the probe lists itself")
    }
}
#endif

/// Logs on any server: following a file ends at its limit even where there's no `timeout` (a Mac).
struct PortableLogsTests {
    @Test func followEndsAtItsLimit() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "follow-\(UUID().uuidString.prefix(6)).log").path
        try "old\n".write(toFile: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: file) }
        let start = Date()
        let r = try await LocalShell().run("(sleep 1; echo new >> '\(file)') & " + Logs.followCommand(.file(path: file, size: 4), seconds: 3),
                                           timeout: .seconds(30))
        #expect(r.stdout == "new\n", "\(r)")
        #expect(r.exitCode == 0)
        #expect(Date().timeIntervalSince(start) < 15)
    }

    #if os(macOS)
    @Test func findsLogFilesOnThisMac() async throws {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appending(path: "dh-logs-\(UUID().uuidString.prefix(6))").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try "hello\n".write(toFile: dir + "/app.log", atomically: true, encoding: .utf8)
        let r = try await LocalShell().run(Logs.discoverCommand, timeout: .seconds(60))
        let sources = Logs.parseSources(r.stdout)
        #expect(sources.contains { if case .file(let p, let size) = $0 { p == dir + "/app.log" && size == 6 } else { false } }, "\(r.stdout)")
        #expect(!sources.contains { if case .journal = $0 { true } else { false } })
    }
    #endif
}
