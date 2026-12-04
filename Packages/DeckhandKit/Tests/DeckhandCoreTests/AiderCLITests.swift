import Foundation
import Testing
@testable import DeckhandCore

/// Aider's plain output (aider/coders/base_coder.py, aider/repo.py).
struct AiderCLITests {
    static let run = [
        "Aider v0.86.1",
        "Main model: anthropic/claude-sonnet-5-5 with diff edit format",
        "Git repo: .git with 42 files",
        "Repo-map: using 4096 tokens, auto refresh",
        "The timeout is too short; I'll raise it to 30 seconds.",
        "",
        "Applied edit to app/config.py",
        "Commit 3f2a9c1 fix: raise the request timeout to 30 seconds",
        "You can use /undo to undo and discard each aider commit.",
        "Tokens: 2.1k sent, 230 received. Cost: $0.01 message, $0.01 session.",
    ]

    @Test func decodesARun() throws {
        var d = AiderEventDecoder()
        var events: [AgentEvent] = []
        for l in Self.run { events += try d.consume(line: l) }
        events += try d.finish()
        #expect(events.first == .sessionStarted("chat-history"))
        let texts = events.compactMap { if case .message(let m) = $0, m.role == .assistant, !m.text.isEmpty { m.text } else { nil } }
        #expect(texts == ["The timeout is too short; I'll raise it to 30 seconds."])
        let cards = events.compactMap { if case .toolFinished(let c, let r) = $0 { "\(c.name):\(r.content)" } else { nil } }
        #expect(cards == ["file_change:update app/config.py", "git_commit:commit 3f2a9c1"])
        #expect(events.contains(.usage(Usage(inputTokens: 2100, outputTokens: 230, cacheReadTokens: 0))))
        #expect(events.last == .finished(.endTurn))
    }

    @Test func dryRunAndFailures() throws {
        var d = AiderEventDecoder()
        _ = try d.consume(line: "Did not apply edit to app/config.py (--dry-run)")
        #expect(try d.finish().last == .finished(.endTurn))
        var bad = AiderEventDecoder()
        _ = try bad.consume(line: "litellm.AuthenticationError: AnthropicException - invalid x-api-key")
        #expect(throws: CLIError.self) { _ = try bad.finish() }
        #expect(bad.failure?.message.contains("model key") == true)
        var silent = AiderEventDecoder()
        _ = try silent.consume(line: "Aider v0.86.1")
        #expect(throws: CLIError.self) { _ = try silent.finish() }
    }

    /// #450: an answer about API keys is an answer, and answer lines that look like the banner stay.
    @Test func answersAreNotMistakenForErrorsOrBanner() throws {
        var d = AiderEventDecoder()
        var events: [AgentEvent] = []
        for l in ["Aider v0.86.1", "Added app/.env to the chat.", "The API key is missing in app/.env.", "Added a fallback key:",
                  "Model: use the default.", "Applied edit to app/.env"] { events += try d.consume(line: l) }
        events += try d.finish()
        let texts = events.compactMap { if case .message(let m) = $0, m.role == .assistant, !m.text.isEmpty { m.text } else { nil } }
        #expect(texts == ["The API key is missing in app/.env.\nAdded a fallback key:\nModel: use the default."])
        #expect(events.last == .finished(.endTurn))
        var missing = AiderEventDecoder()
        _ = try missing.consume(line: "Model anthropic/claude-sonnet-5-5: Missing these environment variables:")
        _ = try missing.consume(line: "- ANTHROPIC_API_KEY")
        #expect(throws: CLIError.self) { _ = try missing.finish() }
    }

    @Test func commandsAndAuth() async throws {
        let ro = ServerCLIRun.command(.aider, prompt: "check it", workingDirectory: "~/app", sessionID: nil, access: .readOnly, options: CLIOptions(model: "sonnet"))
        #expect(ro.contains("aider --message 'check it' --yes-always") && ro.contains("--no-suggest-shell-commands --no-detect-urls --dry-run --model 'sonnet'"))
        #expect(!ro.contains("--restore-chat-history"))
        let next = ServerCLIRun.command(.aider, prompt: "go on", workingDirectory: "~", sessionID: "chat-history", access: .edit)
        #expect(next.contains("--restore-chat-history") && !next.contains("--dry-run"))
        #expect(AiderAuth.parse("env ANTHROPIC_API_KEY\n") == "Anthropic" && AiderAuth.parse("conf") == ".aider.conf.yml" && AiderAuth.parse("") == nil)
        // The real status check in a throwaway HOME.
        let home = FileManager.default.temporaryDirectory.appending(path: "aider-\(UUID().uuidString.prefix(6))").path
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: home) }
        let shell = LocalShell()
        func status() async throws -> String { try await shell.run("env -i HOME='\(home)' PATH=/usr/bin:/bin sh -c \(ShellQuote.quote(AiderAuth.statusCommand))", timeout: .seconds(10)).stdout }
        #expect(try await status().isEmpty)
        try "# anthropic-api-key: <your key>\n".write(toFile: home + "/.aider.conf.yml", atomically: true, encoding: .utf8)
        #expect(try await status().isEmpty, "a commented template doesn't count")
        try "anthropic-api-key: test-value\n".write(toFile: home + "/.aider.conf.yml", atomically: true, encoding: .utf8)
        #expect(try await status() == "conf\n")
        #expect(AiderEventDecoder.count("1.5k") == 1500 && AiderEventDecoder.count("230") == 230)
    }
}
