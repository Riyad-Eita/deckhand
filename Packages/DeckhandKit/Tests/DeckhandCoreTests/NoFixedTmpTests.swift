import Foundation
import Testing
@testable import DeckhandCore

/// Server scripts never use fixed names in /tmp: another account could create them first or plant a symlink there.
struct NoFixedTmpTests {
    @Test func scriptsUseTheirOwnTempFiles() {
        let db = DatabaseDumps.Database(engine: .postgres, location: "local", name: "shop")
        let scripts = [
            ("ollama", OllamaSetup.installScript),
            ("tailscale", PrivateSSH.loginScript),
            ("browser", BrowserSetup.installScript),
            ("restore check", DatabaseDumps.testRestoreCommand(db, dump: "/srv/dumps/a.sql.gz")),
            ("restore", DatabaseDumps.restoreCommand(db, dump: "/srv/dumps/a.sql.gz")),
            ("twin", Twin.createCommand(container: "web", id: "abc123") ?? ""),
        ]
        for (name, script) in scripts {
            #expect(!script.contains("/tmp/"), "\(name) writes to a fixed name in /tmp")
            #expect(script.contains("mktemp"), "\(name)")
        }
    }

    #if os(macOS)
    @Test func scriptsStillParse() async throws {
        for script in [OllamaSetup.installScript, PrivateSSH.loginScript, BrowserSetup.installScript] {
            let r = try await LocalShell().run("sh -n -c \(ShellQuote.quote(script))", timeout: .seconds(10))
            #expect(r.exitCode == 0, "\(r.stderr)")
        }
    }
    #endif

    /// The restore check's error file is its own and gone afterwards.
    @Test func restoreErrorFileIsRemoved() {
        let db = DatabaseDumps.Database(engine: .mysql, location: "local", name: "shop")
        let c = DatabaseDumps.restoreCommand(db, dump: "/srv/a.sql.gz")
        #expect(c.hasPrefix("E=$(mktemp); ") && c.hasSuffix("rm -f \"$E\""))
    }
}
