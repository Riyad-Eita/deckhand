import DeckhandCore
import DeckhandSSH
import Foundation
import Testing

/// A Mac with Remote Login as a server, over real SSH — the path the app takes. Runs only when DECKHAND_MAC_HOST is set:
/// DECKHAND_MAC_HOST=my-mac.local DECKHAND_MAC_PORT=22 DECKHAND_MAC_USER=me DECKHAND_MAC_KEY=~/.ssh/id_ed25519 swift test
/// Needs Xcode and XcodeGen on that Mac. Everything it creates goes into one temporary folder and the run's own files,
/// and both are removed at the end.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["DECKHAND_MAC_HOST"] != nil), .serialized)
struct LiveMacServerTests {
    func connection() async throws -> SSHConnection {
        let env = ProcessInfo.processInfo.environment
        let key = try String(contentsOfFile: (env["DECKHAND_MAC_KEY"]! as NSString).expandingTildeInPath, encoding: .utf8)
        let conn = SSHConnection(
            endpoint: SSHEndpoint(host: env["DECKHAND_MAC_HOST"]!, port: Int(env["DECKHAND_MAC_PORT"] ?? "22")!, username: env["DECKHAND_MAC_USER"]!),
            credential: .privateKey(key, passphrase: nil))
        try await conn.connect(pinnedHostKey: nil, trustNewHostKey: { _, _ in true })
        return conn
    }

    @Test func detectsTheMacAndItsXcode() async throws {
        let conn = try await connection()
        let info = XcodeServer.parseDetect(try await conn.run(XcodeServer.detectCommand, timeout: .seconds(30)).stdout)
        #expect(info.isMac)
        #expect(info.macOS != nil)
        #expect(info.xcode != nil, "xcodebuild is not on the SSH PATH")
    }

    /// Finds a generated project, lists its schemes, then builds and tests it as detached jobs, read back the way the
    /// app follows them (the run's .out and .exit files).
    @Test func buildsAndTestsAsDetachedJobs() async throws {
        let conn = try await connection()
        let root = try await conn.run("mktemp -d \"${TMPDIR:-/tmp}/dh-xc.XXXXXX\"", timeout: .seconds(10)).stdout
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try #require(root.hasPrefix("/"))
        var runs: [DetachedRun] = []
        do { try await buildAndTest(conn, root: root, runs: &runs) } catch {
            await cleanUp(conn, root: root, runs: runs)
            throw error
        }
        await cleanUp(conn, root: root, runs: runs)
        let left = try await conn.run("ls -d \(ShellQuote.quote(root))" + runs.map { " \($0.base).*" }.joined() + " 2>/dev/null | wc -l",
                                      timeout: .seconds(10)).stdout
        #expect(left.trimmingCharacters(in: .whitespacesAndNewlines) == "0", "left behind: \(left)")
    }

    func cleanUp(_ conn: SSHConnection, root: String, runs: [DetachedRun]) async {
        _ = try? await conn.run("rm -rf \(ShellQuote.quote(root))" + runs.map { "; rm -f \($0.base).*" }.joined(), timeout: .seconds(30))
    }

    func buildAndTest(_ conn: SSHConnection, root: String, runs: inout [DetachedRun]) async throws {
        let dir = root + "/Tiny"
        let setup = """
        set -e
        mkdir -p \(ShellQuote.quote(dir))/App \(ShellQuote.quote(dir))/Tests && cd \(ShellQuote.quote(dir))
        cat > project.yml <<'YML'
        name: Tiny
        options: { bundleIdPrefix: com.example }
        targets:
          Tiny:
            type: application
            platform: iOS
            deploymentTarget: "17.0"
            sources: [App]
            settings: { GENERATE_INFOPLIST_FILE: YES, CODE_SIGNING_ALLOWED: NO }
          TinyTests:
            type: bundle.unit-test
            platform: iOS
            deploymentTarget: "17.0"
            sources: [Tests]
            dependencies: [{ target: Tiny }]
            settings: { GENERATE_INFOPLIST_FILE: YES, CODE_SIGNING_ALLOWED: NO }
        schemes:
          Tiny:
            build: { targets: { Tiny: all } }
            test: { targets: [TinyTests] }
        YML
        printf '%s\\n' 'import SwiftUI' 'func sum(_ a: Int, _ b: Int) -> Int { a + b }' \\
          '@main struct TinyApp: App { var body: some Scene { WindowGroup { Text("Tiny") } } }' > App/App.swift
        printf '%s\\n' 'import XCTest' '@testable import Tiny' \\
          'final class TinyTests: XCTestCase { func testAdd() { XCTAssertEqual(sum(2, 3), 5) } }' > Tests/TinyTests.swift
        PATH="$PATH:/opt/homebrew/bin:/usr/local/bin" xcodegen generate -q
        """
        let made = try await conn.run(setup, timeout: .seconds(120))
        try #require(made.exitCode == 0, "setup failed: \(made.stderr)")

        let projects = XcodeServer.parseProjects(try await conn.run(XcodeServer.projectsCommand(root: root), timeout: .seconds(60)).stdout)
        let project = try #require(projects.first { $0.name == "Tiny" }, "\(projects)")
        #expect(XcodeServer.parseSchemes(try await conn.run(XcodeServer.schemesCommand(project), timeout: .seconds(120)).stdout).contains("Tiny"))

        var started: [DetachedRun] = []
        defer { runs += started }
        func job(_ j: XcodeServer.Job) async throws -> (Int, String) {
            let r = DetachedRun()
            started.append(r)
            _ = try await conn.run(r.startCommand(XcodeServer.jobCommand(j, project: project, scheme: "Tiny"),
                                                  meta: .init(title: "Tiny", engine: "Xcode", directory: project.folder)),
                                   timeout: .seconds(30))
            for _ in 0..<450 {
                let out = try await conn.run("cat \(r.base).exit 2>/dev/null", timeout: .seconds(30)).stdout
                if let code = Int(out.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    return (code, try await conn.run("cat \(r.base).out", timeout: .seconds(30)).stdout)
                }
                try await Task.sleep(for: .seconds(2))
            }
            Issue.record("\(j) did not finish in 15 minutes")
            return (-1, "")
        }

        let (buildExit, buildLog) = try await job(.build)
        let build = XcodeServer.summarize(buildLog)
        #expect(buildExit == 0 && build.ok == true, "\(build.errors)")

        let (testExit, testLog) = try await job(.test)
        let test = XcodeServer.summarize(testLog)
        #expect(testExit == 0 && test.ok == true && test.testsRun == 1 && test.testsFailed == 0, "\(test)")
    }
}
