import Foundation
import Testing
@testable import DeckhandCore

/// OpenCode's `run --format json` lines (packages/cli/src/run/noninteractive.ts in anomalyco/opencode).
struct OpenCodeCLITests {
    static let run = [
        #"{"type":"step_start","timestamp":1,"sessionID":"ses_494719016ffe85dkDMj0FPRbHK","part":{"id":"p1","type":"step-start"}}"#,
        #"{"type":"text","timestamp":2,"sessionID":"ses_494719016ffe85dkDMj0FPRbHK","part":{"id":"p2","type":"text","text":"Checking the "}}"#,
        #"{"type":"text","timestamp":3,"sessionID":"ses_494719016ffe85dkDMj0FPRbHK","part":{"id":"p2","type":"text","text":"kernel."}}"#,
        #"{"type":"tool_use","timestamp":4,"sessionID":"ses_494719016ffe85dkDMj0FPRbHK","part":{"type":"tool","id":"call_1","tool":"bash","state":{"status":"completed","input":{"command":"uname -r","description":"Kernel"},"output":"6.8.0","title":"bash"}}}"#,
        #"{"type":"tool_use","timestamp":5,"sessionID":"ses_494719016ffe85dkDMj0FPRbHK","part":{"type":"tool","id":"call_2","tool":"read","state":{"status":"error","input":{"filePath":"/etc/missing"},"error":"File not found"}}}"#,
        #"{"type":"step_finish","timestamp":6,"sessionID":"ses_494719016ffe85dkDMj0FPRbHK","part":{"type":"step-finish","reason":"tool-calls","cost":0.001,"tokens":{"input":900,"output":40,"reasoning":10,"cache":{"read":300,"write":0}}}}"#,
        #"{"type":"text","timestamp":7,"sessionID":"ses_494719016ffe85dkDMj0FPRbHK","part":{"id":"p3","type":"text","text":"It is 6.8."}}"#,
        #"{"type":"step_finish","timestamp":8,"sessionID":"ses_494719016ffe85dkDMj0FPRbHK","part":{"type":"step-finish","reason":"stop","tokens":{"input":100,"output":5,"reasoning":0,"cache":{"read":0,"write":0}}}}"#,
    ]

    @Test func decodesARun() throws {
        var d = OpenCodeEventDecoder()
        var events: [AgentEvent] = []
        for l in Self.run { events += try d.consume(line: l) }
        events += try d.finish()
        #expect(events.first == .sessionStarted("ses_494719016ffe85dkDMj0FPRbHK"))
        #expect(events.filter { if case .sessionStarted = $0 { true } else { false } }.count == 1)
        let shell = ToolCall(id: "call_1", name: "run_command", input: ["command": "uname -r"])
        #expect(events.contains(.toolFinished(shell, ToolResult(toolUseID: "call_1", content: "6.8.0"))))
        let read = ToolCall(id: "call_2", name: "read_file", input: ["path": "/etc/missing"])
        #expect(events.contains(.toolFinished(read, ToolResult(toolUseID: "call_2", content: "File not found", isError: true))))
        let texts = events.compactMap { if case .message(let m) = $0, m.role == .assistant, !m.text.isEmpty { m.text } else { nil } }
        #expect(texts == ["Checking the kernel.", "It is 6.8."])
        #expect(events.contains(.usage(Usage(inputTokens: 1000, outputTokens: 55, cacheReadTokens: 300))))
        #expect(events.last == .finished(.endTurn))
    }

    @Test func failures() throws {
        var d = OpenCodeEventDecoder()
        _ = try d.consume(line: #"{"type":"error","timestamp":1,"sessionID":"s","error":{"type":"unknown","message":"No provider configured"}}"#)
        #expect(throws: CLIError.self) { _ = try d.finish() }
        #expect(d.failure?.message.contains("no provider signed in") == true)
        var empty = OpenCodeEventDecoder()
        #expect(throws: CLIError.self) { _ = try empty.finish() }
        var aborted = OpenCodeEventDecoder()
        _ = try aborted.consume(line: #"{"type":"error","error":{"type":"aborted","message":"Aborted"}}"#)
        #expect(aborted.failure == nil)
    }

    @Test func commandsAndAuth() {
        let first = ServerCLIRun.command(.opencode, prompt: "fix it's bug", workingDirectory: "~/app", sessionID: nil, access: .full,
                                         options: CLIOptions(model: "anthropic/claude-sonnet-5-5"))
        #expect(first == "cd ~/'app' && opencode run --format json --auto -m 'anthropic/claude-sonnet-5-5' 'fix it'\\''s bug' < /dev/null")
        let next = ServerCLIRun.command(.opencode, prompt: "go on", workingDirectory: "~", sessionID: "ses_1", access: .readOnly)
        #expect(next.contains("--agent plan") && next.contains("--session 'ses_1'") && !next.contains("--auto"))
        #expect(!ServerCLIRun.command(.opencode, prompt: "x", workingDirectory: "~", sessionID: nil, access: .edit).contains("--auto"))
        #expect(OpenCodeAuth.parse("No authenticated integrations\n") == nil)
        #expect(OpenCodeAuth.parse("Anthropic  work                        stored\n") == "Anthropic")
        let inv = ServerInventory.parse("@@deckhand:opencode.version\t1.4.2\n@@deckhand:opencode.auth\tAnthropic  ANTHROPIC_API_KEY  environment\n")
        #expect(inv.state(for: .opencode).loggedIn && inv.state(for: .opencode).version == "1.4.2")
    }
}
