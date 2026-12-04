import Foundation
import Testing
@testable import DeckhandCore

/// Antigravity CLI's stream-json (antigravity.google/docs/cli/headless).
struct AntigravityCLITests {
    static let run = [
        #"{"event":"init","conversation_id":"055a398f-db14-4c5f-abbb-1bf03f8120a7","init":{"cwd":"/home/me/app","tools":["run_command"],"permission_mode":"request-review"}}"#,
        #"{"event":"step_update","step_update":{"conversation_id":"055a398f-db14-4c5f-abbb-1bf03f8120a7","step_index":0,"state":"DONE","step_type":"user_input"}}"#,
        #"{"event":"step_update","step_update":{"step_index":1,"state":"ACTIVE","step_type":"agent_response","text_delta":"Let me "}}"#,
        #"{"event":"step_update","step_update":{"step_index":1,"state":"DONE","step_type":"agent_response","text_delta":"check."}}"#,
        #"{"event":"step_update","step_update":{"step_index":2,"state":"ACTIVE","step_type":"tool","tool_name":"run_command","tool_info":{"name":"run_command","parameters":{"CommandLine":"uname -r"}}}}"#,
        #"{"event":"step_update","step_update":{"step_index":2,"state":"DONE","step_type":"tool","tool_name":"run_command","tool_info":{"name":"run_command","parameters":{"CommandLine":"uname -r"},"output":"6.8.0"}}}"#,
        #"{"event":"step_update","step_update":{"step_index":3,"state":"DONE","step_type":"tool","tool_name":"view_file","tool_info":{"name":"view_file","parameters":{"AbsolutePath":"/etc/missing"},"error":{"type":"not_found","message":"No such file"}}}}"#,
        #"{"event":"step_update","step_update":{"step_index":4,"state":"DONE","step_type":"agent_response","text_delta":"It is 6.8."}}"#,
        #"{"event":"result","result":{"conversation_id":"055a398f-db14-4c5f-abbb-1bf03f8120a7","status":"SUCCESS","response":"It is 6.8.","usage":{"input_tokens":1200,"output_tokens":40,"thinking_tokens":15,"cache_read_tokens":300,"total_tokens":1555}}}"#,
    ]

    @Test func decodesARun() throws {
        var d = AntigravityEventDecoder()
        var events: [AgentEvent] = []
        for l in Self.run { events += try d.consume(line: l) }
        events += try d.finish()
        #expect(events.first == .sessionStarted("055a398f-db14-4c5f-abbb-1bf03f8120a7"))
        let shell = ToolCall(id: "step-2", name: "run_command", input: ["command": "uname -r"])
        #expect(events.filter { $0 == .toolRunning(shell) }.count == 1, "one card per step, not per update")
        #expect(events.contains(.toolFinished(shell, ToolResult(toolUseID: "step-2", content: "6.8.0"))))
        let read = ToolCall(id: "step-3", name: "read_file", input: ["path": "/etc/missing"])
        #expect(events.contains(.toolFinished(read, ToolResult(toolUseID: "step-3", content: "No such file", isError: true))))
        let texts = events.compactMap { if case .message(let m) = $0, m.role == .assistant, !m.text.isEmpty { m.text } else { nil } }
        #expect(texts == ["Let me check.", "It is 6.8."])
        #expect(events.contains(.usage(Usage(inputTokens: 1200, outputTokens: 55, cacheReadTokens: 300))))
        #expect(events.last == .finished(.endTurn))
    }

    @Test func failuresAndCancel() throws {
        var d = AntigravityEventDecoder()
        _ = try d.consume(line: #"{"event":"result","result":{"status":"ERROR","response":"","error":"authentication required"}}"#)
        #expect(throws: CLIError.self) { _ = try d.finish() }
        #expect(d.failure?.message.contains("isn't signed in") == true)
        var c = AntigravityEventDecoder()
        let e = try c.consume(line: #"{"event":"result","result":{"status":"CANCELED"}}"#)
        #expect(e.last == .finished(.cancelled))
        #expect(try c.finish().isEmpty)
    }

    @Test func commands() {
        let first = ServerCLIRun.command(.antigravity, prompt: "fix it", workingDirectory: "~/app", sessionID: nil, access: .edit,
                                         options: CLIOptions(model: "gemini-3-pro", effort: "high"))
        #expect(first.contains("agy -p 'fix it' --output-format stream-json --mode accept-edits --model 'gemini-3-pro' --effort 'high'"))
        let next = ServerCLIRun.command(.antigravity, prompt: "go", workingDirectory: "~", sessionID: "055a", access: .readOnly)
        #expect(next.contains("--mode plan") && next.hasSuffix("--conversation '055a' < /dev/null"))
        #expect(ServerCLIRun.command(.antigravity, prompt: "x", workingDirectory: "~", sessionID: nil, access: .full).contains("--dangerously-skip-permissions"))
        #expect(ServerInventory.parse("@@deckhand:agy.version\t1.6.0\n").state(for: .antigravity).loggedIn)
        #expect(!ServerInventory.parse("").state(for: .antigravity).isInstalled)
        #expect(HandOff.remoteCommand(cli: .antigravity, directory: "~", sessionID: "055a") == "cd ~ && agy --conversation 055a")
    }

    /// After a usage-limit pause the CLI counts its steps from 0 again; the new tool step still gets its card.
    @Test func toolStepsAfterAResume() throws {
        var d = AntigravityEventDecoder()
        func tool(_ state: String, _ cmd: String) -> String {
            #"{"event":"step_update","step_update":{"step_index":2,"state":"\#(state)","step_type":"tool","tool_info":{"name":"run_command","parameters":{"CommandLine":"\#(cmd)"},"output":"ok"}}}"#
        }
        var events: [AgentEvent] = []
        for l in [tool("ACTIVE", "uptime"), tool("DONE", "uptime"), #"{"type":"deckhand.waiting","until":1}"#, #"{"type":"deckhand.resumed"}"#,
                  tool("ACTIVE", "df -h"), tool("DONE", "df -h")] { events += try d.consume(line: l) }
        let finished = events.compactMap { if case .toolFinished(let c, _) = $0 { c.input["command"]?.stringValue } else { nil } }
        #expect(finished == ["uptime", "df -h"])
    }
}
