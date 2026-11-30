import Foundation

/// Whether OpenCode on the server has a provider to work with: `opencode auth list` prints one row per stored or
/// environment credential, or "No authenticated integrations".
public enum OpenCodeAuth {
    public static let statusCommand = #"PATH="$HOME/.local/bin:$HOME/.opencode/bin:$PATH"; opencode auth list 2>/dev/null | head -n 5"#

    /// The first integration's name, or nil when none is set up.
    public static func parse(_ output: String) -> String? {
        let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let first = lines.first, !first.localizedCaseInsensitiveContains("No authenticated") else { return nil }
        return first.split(separator: " ", omittingEmptySubsequences: true).first.map(String.init)
    }
}

// MARK: - OpenCode (`opencode run --format json`)

/// Events (one JSON object per line, each with `type`, `timestamp`, `sessionID`): `text` and `reasoning` (part.text
/// is the new text since the last line), `tool_use` (part.tool, part.id, part.state with status completed/error,
/// input, output, error), `step_start`, `step_finish` (part.reason, part.cost, part.tokens) and `error`
/// (error.type, error.message).
struct OpenCodeEventDecoder: CLIEventDecoder {
    private var text = ""
    private var sessionSent = false
    private var sawOutput = false
    private var tokens = Usage()
    private(set) var failure: CLIError?

    mutating func consume(line: String) throws -> [AgentEvent] {
        guard let json = try? JSONValue.parse(line), let type = json["type"]?.stringValue else { return [] }
        switch WrapperLine.parse(json) {
        case .waiting(let until): failure = nil; return flush() + [.waitingForLimit(until: until)]
        case .resumed: failure = nil; return []
        case nil: break
        }
        var events: [AgentEvent] = []
        if !sessionSent, let s = json["sessionID"]?.stringValue {
            sessionSent = true
            events.append(.sessionStarted(s))
        }
        let part = json["part"]
        switch type {
        case "text":
            if let chunk = part?["text"]?.stringValue, !chunk.isEmpty {
                text += chunk; sawOutput = true
                events.append(.textDelta(chunk))
            }
        case "reasoning":
            if let chunk = part?["text"]?.stringValue, !chunk.isEmpty { events.append(.thinkingDelta(chunk)) }
        case "tool_use":
            guard let part else { break }
            sawOutput = true
            let id = part["id"]?.stringValue ?? part["callID"]?.stringValue ?? UUID().uuidString
            let state = part["state"]
            let call = Self.normalize(id: id, name: part["tool"]?.stringValue ?? "tool", input: state?["input"]?.objectValue.map(JSONValue.object) ?? .object([:]))
            let failed = state?["status"]?.stringValue == "error"
            let content = failed ? (state?["error"]?.stringValue ?? "Failed.") : (state?["output"]?.stringValue ?? "")
            let result = ToolResult(toolUseID: id, content: content, isError: failed)
            events += flush()
            events += [.message(Message(role: .assistant, blocks: [.toolUse(call)])), .toolRunning(call),
                       .toolFinished(call, result), .message(Message(role: .user, blocks: [.toolResult(result)]))]
        case "step_finish":
            let t = part?["tokens"]
            tokens.inputTokens += t?["input"]?.intValue ?? 0
            tokens.outputTokens += (t?["output"]?.intValue ?? 0) + (t?["reasoning"]?.intValue ?? 0)
            tokens.cacheReadTokens += t?["cache"]?["read"]?.intValue ?? 0
        case "error":
            let message = json["error"]?["message"]?.stringValue ?? json["error"]?["data"]?["message"]?.stringValue ?? "OpenCode failed."
            if json["error"]?["type"]?.stringValue != "aborted" { failure = CLIError(Self.friendly(message)) }
        default:
            break
        }
        return events
    }

    private mutating func flush() -> [AgentEvent] {
        defer { text = "" }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? [] : [.message(Message(role: .assistant, blocks: [.text(text)]))]
    }

    mutating func finish() throws -> [AgentEvent] {
        if let failure { throw failure }
        guard sawOutput else { throw CLIError("OpenCode stopped without an answer. Is it installed and signed in to a provider on the server?") }
        return flush() + [.usage(tokens), .finished(.endTurn)]
    }

    static func friendly(_ message: String) -> String {
        let lower = message.lowercased()
        if lower.contains("no provider") || lower.contains("api key") || lower.contains("unauthorized") || lower.contains("not authenticated") {
            return "OpenCode on the server has no provider signed in. Sign in from the server's CLI settings."
        }
        return message
    }

    static func normalize(id: String, name: String, input: JSONValue) -> ToolCall {
        func s(_ keys: String...) -> JSONValue { keys.lazy.compactMap { input[$0] }.first ?? .string("") }
        switch name {
        case "bash": return ToolCall(id: id, name: "run_command", input: ["command": s("command")])
        case "read": return ToolCall(id: id, name: "read_file", input: ["path": s("filePath", "path")])
        case "write": return ToolCall(id: id, name: "write_file", input: ["path": s("filePath", "path"), "content": s("content")])
        case "edit": return ToolCall(id: id, name: "edit_file", input: ["path": s("filePath", "path"), "old_string": s("oldString"), "new_string": s("newString")])
        case "grep", "glob": return ToolCall(id: id, name: "search", input: ["pattern": s("pattern")])
        case "list": return ToolCall(id: id, name: "list_directory", input: ["path": s("path")])
        default: return ToolCall(id: id, name: name, input: input)
        }
    }
}
