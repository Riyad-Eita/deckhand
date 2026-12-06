import Foundation
import Testing
@testable import DeckhandCore

@Suite struct ConnectionSyncTests {
    @Test func slugs() {
        #expect(MCPConnection.slug("My GitHub!") == "my-github")
        #expect(MCPConnection.slug("  ") == "mcp")
        #expect(MCPConnection(name: "Deep Wiki", transport: .http(url: "x")).tokenEnvVar == "DECKHAND_MCP_DEEP_WIKI_TOKEN")
    }

    @Test func scriptMentionsBothCLIs() {
        let gh = MCPConnection(name: "GitHub", transport: .http(url: "https://api.githubcopilot.com/mcp/"))
        let fs = MCPConnection(name: "files", transport: .stdio(command: "npx -y @modelcontextprotocol/server-filesystem ~"))
        let s = ConnectionSync.script([(gh, "tok'en"), (fs, nil)])
        #expect(s.contains("claude mcp add -s user --transport http 'github' 'https://api.githubcopilot.com/mcp/' -H 'Authorization: Bearer ${DECKHAND_MCP_GITHUB_TOKEN}'"), "the token's name only: Claude Code expands it")
        #expect(s.contains("codex mcp add 'github' --url 'https://api.githubcopilot.com/mcp/' --bearer-token-env-var DECKHAND_MCP_GITHUB_TOKEN"))
        #expect(s.contains("codex mcp add 'files' -- bash -lc 'npx -y @modelcontextprotocol/server-filesystem ~'"))
    }

    /// The tokens travel on stdin only: the script (a command line on the server) never holds them.
    @Test func tokensStayOutOfTheCommandLine() {
        let gh = MCPConnection(name: "GitHub", transport: .http(url: "https://example.com/mcp"))
        let s = ConnectionSync.script([(gh, "ghp_supersecret")])
        #expect(!s.contains("supersecret"))
        #expect(ConnectionSync.tokenLines([(gh, "ghp_supersecret")]) == ["export DECKHAND_MCP_GITHUB_TOKEN='ghp_supersecret'", "@@end"])
        // A token with a line break can't be written safely; it is left out (the connection syncs without it).
        #expect(ConnectionSync.tokenLines([(gh, "a\nexport X=1")]) == ["@@end"])
        #expect(!ConnectionSync.script([(gh, "a\nb")]).contains("Bearer"))
    }

    /// Runs the script in a fake HOME with stub `claude`/`codex` that log their arguments.
    @Test func scriptRunsAndIsIdempotent() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "dh-home-\(UUID().uuidString.prefix(6))").path
        let bin = home + "/bin"
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        for name in ["claude", "codex"] {
            let stub = "#!/bin/sh\necho \"$*\" >> \"$HOME/\(name).log\"\n"
            FileManager.default.createFile(atPath: "\(bin)/\(name)", contents: Data(stub.utf8), attributes: [.posixPermissions: 0o755])
        }
        let gh = MCPConnection(name: "GitHub", transport: .http(url: "https://example.com/mcp"))
        let wiki = MCPConnection(name: "wiki", transport: .http(url: "https://w.example/mcp"))
        func run(_ conns: [(MCPConnection, String?)]) async throws -> [String: [ServerCLI: Bool]] {
            let channel = try LocalProcessChannel(command: "HOME='\(home)' PATH='\(bin):/usr/bin:/bin' bash -c \(ShellQuote.quote(ConnectionSync.script(conns)))")
            return try await ConnectionSync.run(conns, through: channel)
        }
        let first = try await run([(gh, "secret"), (wiki, nil)])
        #expect(first == ["github": [.claudeCode: true, .codex: true], "wiki": [.claudeCode: true, .codex: true]])
        // Claude Code got only the variable's name (it expands it when it runs): the token is never in its arguments
        // or its config. The stubs don't read stdin, so nothing hung.
        let claudeLog = try String(contentsOfFile: home + "/claude.log", encoding: .utf8)
        #expect(claudeLog.contains("-H Authorization: Bearer ${DECKHAND_MCP_GITHUB_TOKEN}"))
        #expect(!claudeLog.contains("secret"))
        let env = try String(contentsOfFile: home + "/.config/deckhand/env", encoding: .utf8)
        #expect(env == "export DECKHAND_MCP_GITHUB_TOKEN='secret'\n")
        let attrs = try FileManager.default.attributesOfItem(atPath: home + "/.config/deckhand/env")
        #expect((attrs[.posixPermissions] as? Int) == 0o600)

        // Second run without "wiki": it gets removed, profile line is not duplicated.
        _ = try await run([(gh, "secret")])
        let codexLog = try String(contentsOfFile: home + "/codex.log", encoding: .utf8)
        #expect(codexLog.contains("mcp remove wiki"))
        let profile = try String(contentsOfFile: home + "/.profile", encoding: .utf8)
        #expect(profile.components(separatedBy: "# deckhand").count == 2)
        let manifest = try String(contentsOfFile: home + "/.config/deckhand/mcp-managed", encoding: .utf8)
        #expect(manifest == "github\n")
    }
}
