import Foundation
import Testing
@testable import DeckhandCore

/// Gemini CLI's stream-json events (packages/core/src/output/types.ts in google-gemini/gemini-cli).
@Suite struct GeminiCLITests {
    static let run = [
        "Loaded cached credentials.",
        #"{"type":"init","timestamp":"2026-11-30T10:00:00.000Z","session_id":"8f9c2a40-1b2c-4d5e-8f90-123456789abc","model":"auto"}"#,
        #"{"type":"message","timestamp":"2026-11-30T10:00:00.010Z","role":"user","content":"Which kernel runs here?"}"#,
        #"{"type":"message","timestamp":"2026-11-30T10:00:01.000Z","role":"assistant","content":"I'll check ","delta":true}"#,
        #"{"type":"message","timestamp":"2026-11-30T10:00:01.100Z","role":"assistant","content":"the kernel.","delta":true}"#,
        #"{"type":"tool_use","timestamp":"2026-11-30T10:00:02.000Z","tool_name":"run_shell_command","tool_id":"run_shell_command-1","parameters":{"command":"uname -r","description":"Kernel version"}}"#,
        #"{"type":"tool_result","timestamp":"2026-11-30T10:00:02.500Z","tool_id":"run_shell_command-1","status":"success","output":"6.8.0-49-generic"}"#,
        #"{"type":"tool_use","timestamp":"2026-11-30T10:00:03.000Z","tool_name":"read_file","tool_id":"read_file-2","parameters":{"file_path":"/etc/missing"}}"#,
        #"{"type":"tool_result","timestamp":"2026-11-30T10:00:03.200Z","tool_id":"read_file-2","status":"error","error":{"type":"FILE_NOT_FOUND","message":"File not found: /etc/missing"}}"#,
        #"{"type":"message","timestamp":"2026-11-30T10:00:04.000Z","role":"assistant","content":"The kernel is 6.8.","delta":true}"#,
        #"{"type":"result","timestamp":"2026-11-30T10:00:05.000Z","status":"success","stats":{"total_tokens":1500,"input_tokens":1200,"output_tokens":300,"cached":200,"input":1000,"duration_ms":5000,"tool_calls":2,"models":{}}}"#,
    ]

    @Test func decodesARun() throws {
        var d = GeminiEventDecoder()
        var events: [AgentEvent] = []
        for line in Self.run { events += try d.consume(line: line) }
        events += try d.finish()
        #expect(events.first == .sessionStarted("8f9c2a40-1b2c-4d5e-8f90-123456789abc"))
        #expect(events.contains(.textDelta("I'll check ")))
        let shell = ToolCall(id: "run_shell_command-1", name: "run_command", input: ["command": "uname -r"])
        #expect(events.contains(.toolRunning(shell)))
        #expect(events.contains(.toolFinished(shell, ToolResult(toolUseID: "run_shell_command-1", content: "6.8.0-49-generic"))))
        let read = ToolCall(id: "read_file-2", name: "read_file", input: ["path": "/etc/missing"])
        #expect(events.contains(.toolFinished(read, ToolResult(toolUseID: "read_file-2", content: "File not found: /etc/missing", isError: true))))
        let texts = events.compactMap { if case .message(let m) = $0, m.role == .assistant, !m.text.isEmpty { m.text } else { nil } }
        #expect(texts == ["I'll check the kernel.", "The kernel is 6.8."])
        #expect(events.contains(.usage(Usage(inputTokens: 1000, outputTokens: 300, cacheReadTokens: 200))))
        #expect(events.last == .finished(.endTurn))
        // The user's own prompt isn't repeated as an assistant message.
        #expect(!texts.contains("Which kernel runs here?"))
    }

    @Test func failedRunsSayWhy() throws {
        var d = GeminiEventDecoder()
        _ = try d.consume(line: #"{"type":"error","severity":"warning","message":"Loop detected, stopping execution"}"#)
        #expect(d.failure == nil)
        _ = try d.consume(line: #"{"type":"error","severity":"error","message":"Maximum session turns exceeded"}"#)
        _ = try d.consume(line: #"{"type":"result","status":"error"}"#)
        #expect(throws: CLIError.self) { _ = try d.finish() }
        #expect(d.failure?.message == "Maximum session turns exceeded")

        var signedOut = GeminiEventDecoder()
        _ = try signedOut.consume(line: "Manual authorization is required but the current session is non-interactive.")
        #expect(throws: CLIError.self) { _ = try signedOut.finish() }
        var refused = GeminiEventDecoder()
        _ = try refused.consume(line: #"{"type":"error","severity":"error","message":"Manual authorization is required but the current session is non-interactive. Please run the Gemini CLI in an interactive terminal to log in, provide a GEMINI_API_KEY, or ensure Application Default Credentials are configured."}"#)
        #expect(throws: CLIError.self) { _ = try refused.finish() }
        #expect(refused.failure?.message.contains("not signed in") == true)
    }

    @Test func textWithoutAResultStillArrives() throws {
        var d = GeminiEventDecoder()
        _ = try d.consume(line: #"{"type":"message","role":"assistant","content":"Partial answer","delta":true}"#)
        let tail = try d.finish()
        #expect(tail.count == 2)
        #expect(tail.last == .finished(.other))
    }

    @Test func commandAccessModelAndResume() {
        let first = ServerCLIRun.command(.gemini, prompt: "fix it's bug", workingDirectory: "~/app", sessionID: nil, access: .edit,
                                         options: CLIOptions(model: "flash", effort: "high"))
        #expect(first == "cd ~/'app' && gemini -p 'fix it'\\''s bug' --output-format stream-json --approval-mode auto_edit -m 'flash' < /dev/null")
        let next = ServerCLIRun.command(.gemini, prompt: "go on", workingDirectory: "~", sessionID: "8f9c", access: .readOnly)
        #expect(next.contains("--approval-mode plan") && next.hasSuffix("--resume '8f9c' < /dev/null"))
        #expect(ServerCLIRun.command(.gemini, prompt: "x", workingDirectory: "~", sessionID: nil, access: .full).contains("--approval-mode yolo"))
        var withViews = CLIOptions()
        withViews.instructions = "Draw views."
        let instructed = ServerCLIRun.command(.gemini, prompt: "status", workingDirectory: "~", sessionID: nil, access: .edit, options: withViews)
        #expect(instructed.contains("<instructions>") && instructed.contains("Draw views.") && instructed.contains("status"))
    }

    @Test func inventoryAndHandOff() {
        let inv = ServerInventory.parse("@@deckhand:gemini.version\t0.21.0\n@@deckhand:gemini.auth\tgoogle\n")
        #expect(inv.state(for: .gemini).version == "0.21.0")
        #expect(inv.state(for: .gemini).loggedIn)
        #expect(!ServerInventory.parse("@@deckhand:gemini.version\t0.21.0\n@@deckhand:gemini.auth\t\n").gemini.loggedIn)
        #expect(!ServerInventory.parse("").gemini.isInstalled)
        #expect(HandOff.remoteCommand(cli: .gemini, directory: "~/app", sessionID: "8f9c") == "cd ~/app && gemini --resume 8f9c")
        #expect(RunKey.cli(for: .gemini) == .gemini)
        #expect(RunKey.variable(for: .gemini) == "GEMINI_API_KEY")
    }

    /// The status check, run in a throwaway home folder.
    @Test func authStatusCommand() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("gemini-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".gemini"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        func status() throws -> String {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", GeminiAuth.statusCommand]
            p.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
            let out = Pipe(); p.standardOutput = out
            try p.run(); p.waitUntilExit()
            return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        #expect(try status() == "")
        try "{\"access_token\":\"x\"}".write(to: home.appendingPathComponent(".gemini/oauth_creds.json"), atomically: true, encoding: .utf8)
        #expect(try status() == "google")
        try "export GEMINI_API_KEY=abc\n".write(to: home.appendingPathComponent(".gemini/.env"), atomically: true, encoding: .utf8)
        #expect(try status() == "api-key")
        try "GEMINI_API_KEY=\n".write(to: home.appendingPathComponent(".gemini/.env"), atomically: true, encoding: .utf8)
        #expect(try status() == "google")
        #expect(GeminiAuth.parse("api-key\n") != nil && GeminiAuth.parse("google") != nil && GeminiAuth.parse("") == nil)
    }
}
