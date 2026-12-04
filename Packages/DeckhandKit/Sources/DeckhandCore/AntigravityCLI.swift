import Foundation

// MARK: - Antigravity CLI (`agy -p … --output-format stream-json`)

/// Google's Antigravity CLI (individual Gemini access since June 2026). NDJSON with a top-level `event`:
/// `init` (conversation_id, init.cwd/tools/permission_mode), `step_update` (step_index, state ACTIVE/DONE,
/// step_type agent_response/tool/…, text_delta, tool_name, tool_info.name/parameters/output/error) and `result`
/// (status SUCCESS/ERROR/CANCELED…, error, usage.input_tokens/output_tokens/thinking_tokens/cache_read_tokens).
struct AntigravityEventDecoder: CLIEventDecoder {
    private var text = ""
    private var calls: [Int: ToolCall] = [:]
    private var finishedSteps: Set<Int> = []
    private var finished = false
    private(set) var failure: CLIError?

    mutating func consume(line: String) throws -> [AgentEvent] {
        guard let json = try? JSONValue.parse(line) else { return [] }
        switch WrapperLine.parse(json) {
        case .waiting(let until): failure = nil; return flush() + [.waitingForLimit(until: until)]
        // The CLI starts again after a usage limit and counts its steps from 0 again: forget the old ones, or new
        // tool steps would be taken for finished ones and never show.
        case .resumed: failure = nil; finished = false; calls = [:]; finishedSteps = []; return []
        case nil: break
        }
        switch json["event"]?.stringValue {
        case "init":
            return json["conversation_id"]?.stringValue.map { [.sessionStarted($0)] } ?? []
        case "step_update":
            guard let s = json["step_update"], let index = s["step_index"]?.intValue else { return [] }
            let done = s["state"]?.stringValue == "DONE"
            switch s["step_type"]?.stringValue {
            case "agent_response":
                var events: [AgentEvent] = []
                if let chunk = s["text_delta"]?.stringValue, !chunk.isEmpty { text += chunk; events.append(.textDelta(chunk)) }
                if done { events += flush() }
                return events
            case "tool":
                let info = s["tool_info"]
                let name = info?["name"]?.stringValue ?? s["tool_name"]?.stringValue ?? "tool"
                var events: [AgentEvent] = []
                let call: ToolCall
                if let known = calls[index] { call = known } else {
                    call = Self.normalize(id: "step-\(index)", name: name, input: info?["parameters"]?.objectValue.map(JSONValue.object) ?? .object([:]))
                    calls[index] = call
                    events += flush()
                    events += [.message(Message(role: .assistant, blocks: [.toolUse(call)])), .toolRunning(call)]
                }
                if done, finishedSteps.insert(index).inserted {
                    let error = info?["error"]?["message"]?.stringValue
                    let output = info?["output"]?.stringValue ?? (info?["output"].map { $0.jsonString() } ?? "")
                    let result = ToolResult(toolUseID: call.id, content: error ?? output, isError: error != nil)
                    events += [.toolFinished(call, result), .message(Message(role: .user, blocks: [.toolResult(result)]))]
                }
                return events
            default:
                return []
            }
        case "result":
            guard let r = json["result"] else { return [] }
            var events = flush()
            if let u = r["usage"] {
                events.append(.usage(Usage(inputTokens: u["input_tokens"]?.intValue ?? 0,
                                           outputTokens: (u["output_tokens"]?.intValue ?? 0) + (u["thinking_tokens"]?.intValue ?? 0),
                                           cacheReadTokens: u["cache_read_tokens"]?.intValue ?? 0)))
            }
            switch r["status"]?.stringValue {
            case "SUCCESS":
                finished = true; failure = nil
                events.append(.finished(.endTurn))
            case "CANCELED", "INTERRUPTED":
                finished = true
                events.append(.finished(.cancelled))
            default:
                // Reported when the stream ends: a limit-aware run may still wait and continue after this.
                failure = CLIError(Self.friendly(r["error"]?.stringValue ?? "Antigravity CLI failed."))
            }
            return events
        default:
            return []
        }
    }

    private mutating func flush() -> [AgentEvent] {
        defer { text = "" }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? [] : [.message(Message(role: .assistant, blocks: [.text(text)]))]
    }

    mutating func finish() throws -> [AgentEvent] {
        if finished { return [] }
        if let failure { throw failure }
        throw CLIError("Antigravity CLI stopped without a result. Is it installed and signed in on the server?")
    }

    static func friendly(_ message: String) -> String {
        if message.localizedCaseInsensitiveContains("authentication required") || message.localizedCaseInsensitiveContains("not signed in") {
            return "Antigravity CLI on the server isn't signed in. Sign in from the server's CLI settings."
        }
        return message
    }

    static func normalize(id: String, name: String, input: JSONValue) -> ToolCall {
        func s(_ keys: String...) -> JSONValue { keys.lazy.compactMap { input[$0] }.first ?? .string("") }
        switch name {
        case "run_command": return ToolCall(id: id, name: "run_command", input: ["command": s("CommandLine", "command")])
        case "view_file", "read_file": return ToolCall(id: id, name: "read_file", input: ["path": s("AbsolutePath", "TargetFile", "path", "file_path")])
        case "write_to_file", "write_file": return ToolCall(id: id, name: "write_file", input: ["path": s("TargetFile", "AbsolutePath", "path"), "content": s("CodeContent", "content")])
        case "grep_search", "find_by_name": return ToolCall(id: id, name: "search", input: ["pattern": s("Query", "Pattern", "pattern")])
        case "list_dir": return ToolCall(id: id, name: "list_directory", input: ["path": s("DirectoryPath", "path")])
        default: return ToolCall(id: id, name: name, input: input)
        }
    }
}
