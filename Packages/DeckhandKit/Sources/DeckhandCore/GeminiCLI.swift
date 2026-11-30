import Foundation

/// Whether Gemini CLI on the server can run headless: an API key (environment or `~/.gemini/.env`) or a Google
/// sign-in cached in `~/.gemini/oauth_creds.json`.
public enum GeminiAuth {
    /// Prints `api-key`, `google` or nothing.
    public static let statusCommand =
        #"if [ -n "$GEMINI_API_KEY" ] || grep -qs '^ *\(export \)\{0,1\}GEMINI_API_KEY=.' ~/.gemini/.env; then echo api-key; "#
        + #"elif [ -s ~/.gemini/oauth_creds.json ]; then echo google; fi"#

    /// The account description shown in Server Tools, or nil when not signed in.
    public static func parse(_ output: String) -> String? {
        let t = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("api-key") { return String(localized: "API key") }
        if t.hasPrefix("google") { return String(localized: "Google account") }
        return nil
    }
}

// MARK: - Gemini CLI (`gemini -p … --output-format stream-json`)

/// Events: `init` (session_id, model), `message` (role, content, delta), `tool_use` (tool_name, tool_id, parameters),
/// `tool_result` (tool_id, status, output, error), `error` (severity, message), `result` (status, error, stats).
struct GeminiEventDecoder: CLIEventDecoder {
    private var calls: [String: ToolCall] = [:]
    /// Assistant text streamed in pieces; becomes one message before the next tool call or at the end.
    private var text = ""
    private var finished = false
    private(set) var failure: CLIError?

    mutating func consume(line: String) throws -> [AgentEvent] {
        guard let json = try? JSONValue.parse(line), let type = json["type"]?.stringValue else { return [] }   // banners, warnings
        switch WrapperLine.parse(json) {
        case .waiting(let until): failure = nil; return flush() + [.waitingForLimit(until: until)]
        case .resumed: failure = nil; finished = false; return []
        case nil: break
        }
        switch type {
        case "init":
            return json["session_id"]?.stringValue.map { [.sessionStarted($0)] } ?? []
        case "message":
            guard json["role"]?.stringValue == "assistant", let chunk = json["content"]?.stringValue, !chunk.isEmpty else { return [] }
            if json["delta"]?.boolValue == false {   // a whole message
                text = ""
                return [.message(Message(role: .assistant, blocks: [.text(chunk)]))]
            }
            text += chunk
            return [.textDelta(chunk)]
        case "tool_use":
            let call = Self.normalize(id: json["tool_id"]?.stringValue ?? UUID().uuidString,
                                      name: json["tool_name"]?.stringValue ?? "tool",
                                      input: json["parameters"]?.objectValue.map(JSONValue.object) ?? .object([:]))
            calls[call.id] = call
            return flush() + [.message(Message(role: .assistant, blocks: [.toolUse(call)])), .toolRunning(call)]
        case "tool_result":
            let id = json["tool_id"]?.stringValue ?? ""
            let failed = json["status"]?.stringValue == "error"
            let content = json["output"]?.stringValue ?? json["error"]?["message"]?.stringValue ?? (failed ? "Failed." : "")
            let result = ToolResult(toolUseID: id, content: content, isError: failed)
            var events: [AgentEvent] = []
            if let call = calls.removeValue(forKey: id) { events.append(.toolFinished(call, result)) }
            events.append(.message(Message(role: .user, blocks: [.toolResult(result)])))
            return events
        case "error":
            let message = json["message"]?.stringValue ?? ""
            if json["severity"]?.stringValue != "warning", !message.isEmpty { failure = CLIError(Self.friendly(message)) }
        case "result":
            var events = flush()
            let stats = json["stats"]
            if let stats {
                events.append(.usage(Usage(inputTokens: stats["input"]?.intValue ?? max(0, (stats["input_tokens"]?.intValue ?? 0) - (stats["cached"]?.intValue ?? 0)),
                                           outputTokens: stats["output_tokens"]?.intValue ?? 0,
                                           cacheReadTokens: stats["cached"]?.intValue ?? 0)))
            }
            if json["status"]?.stringValue == "error" {
                // Reported when the stream ends: a limit-aware run may still wait and continue after this.
                let message = json["error"]?["message"]?.stringValue ?? failure?.message ?? "Gemini CLI failed."
                failure = CLIError(Self.friendly(message))
                return events
            }
            finished = true
            failure = nil
            events.append(.finished(.endTurn))
            return events
        default:
            break
        }
        return []
    }

    private mutating func flush() -> [AgentEvent] {
        defer { text = "" }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? [] : [.message(Message(role: .assistant, blocks: [.text(text)]))]
    }

    mutating func finish() throws -> [AgentEvent] {
        if finished { return [] }
        if let failure { throw failure }
        let rest = flush()
        if !rest.isEmpty { return rest + [.finished(.other)] }
        throw CLIError("Gemini CLI stopped without a result. Is it installed and signed in on the server?")
    }

    static func friendly(_ message: String) -> String {
        let lower = message.lowercased()
        if lower.contains("manual authorization is required") || lower.contains("please set an auth method")
            || lower.contains("gemini_api_key") && lower.contains("environment variable") {
            return "Gemini CLI on the server is not signed in. Sign in from the server's CLI settings, or use a Gemini API key."
        }
        if lower.contains("api key not valid") || lower.contains("api_key_invalid") {
            return "Your API key was refused. Check it in Settings → Model."
        }
        return message
    }

    /// Maps Gemini CLI's tool names onto the app's tool vocabulary so the cards look the same.
    static func normalize(id: String, name: String, input: JSONValue) -> ToolCall {
        func s(_ keys: String...) -> JSONValue { keys.lazy.compactMap { input[$0] }.first ?? .string("") }
        switch name {
        case "run_shell_command": return ToolCall(id: id, name: "run_command", input: ["command": s("command")])
        case "read_file": return ToolCall(id: id, name: "read_file", input: ["path": s("file_path", "absolute_path", "path")])
        case "write_file": return ToolCall(id: id, name: "write_file", input: ["path": s("file_path", "path"), "content": s("content")])
        case "replace", "edit":
            return ToolCall(id: id, name: "edit_file", input: [
                "path": s("file_path", "path"), "old_string": s("old_string"), "new_string": s("new_string"),
            ])
        case "search_file_content", "grep_search", "grep", "glob":
            return ToolCall(id: id, name: "search", input: ["pattern": s("pattern")])
        case "list_directory", "ls": return ToolCall(id: id, name: "list_directory", input: ["path": s("dir_path", "path")])
        default: return ToolCall(id: id, name: name, input: input)
        }
    }
}
