import Foundation

/// Aider has no sign-in: it needs a model key in the environment or in `~/.aider.conf.yml`.
public enum AiderAuth {
    public static let statusCommand = #"""
    for v in ANTHROPIC_API_KEY OPENAI_API_KEY GEMINI_API_KEY OPENROUTER_API_KEY DEEPSEEK_API_KEY; do
      [ -n "$(printenv "$v")" ] && { echo "env $v"; exit 0; }
    done
    grep -qsE '^[[:space:]]*(openai-api-key|anthropic-api-key|api-key)[[:space:]]*:' "$HOME/.aider.conf.yml" && echo conf
    true
    """#

    public static func parse(_ output: String) -> String? {
        let t = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("env ") {
            let v = String(t.dropFirst(4))
            return v.replacingOccurrences(of: "_API_KEY", with: "").capitalized
        }
        return t == "conf" ? ".aider.conf.yml" : nil
    }

    /// Opens the config in the server's editor, with a short template the first time. The key stays on the server.
    public static let setupCommand = #"""
    F="$HOME/.aider.conf.yml"
    [ -f "$F" ] || printf '%s\n' '# Aider settings. Put one model key here, for example:' '# anthropic-api-key: <your key>' '# openai-api-key: <your key>' '# model: sonnet' > "$F"
    chmod 600 "$F"; ${EDITOR:-nano} "$F"
    """#
}

// MARK: - Aider (`aider --message …`, plain text)

/// Aider prints plain text. Edits show as `Applied edit to <path>` (or `Did not apply edit to <path> (--dry-run)`),
/// commits as `Commit <hash> <message>`, and each reply ends with
/// `Tokens: 2.1k sent, 230 received. Cost: $0.01 message, $0.02 session.` (aider/coders/base_coder.py, repo.py).
struct AiderEventDecoder: CLIEventDecoder {
    private var text = ""
    private var said = false
    private var started = false
    private var usage = Usage()
    private var edits = 0
    private(set) var failure: CLIError?

    /// Startup lines that aren't part of the answer; only skipped before the answer starts, so an answer line like
    /// "Added a test" survives.
    static let banner = ["Aider v", "Main model:", "Weak model:", "Model:", "Editor model:", "Git repo:", "Repo-map:", "Added ",
                         "Use /help"]
    /// Aider's own notes, skipped wherever they come.
    static let notes = ["Restored previous conversation history.", "You can use /undo", "https://aider.chat/",
                        "Warning: Input is not a terminal", "Can't initialize prompt toolkit"]

    mutating func consume(line raw: String) throws -> [AgentEvent] {
        if raw.hasPrefix("{"), let json = try? JSONValue.parse(raw) {
            switch WrapperLine.parse(json) {
            case .waiting(let until): failure = nil; return flush() + [.waitingForLimit(until: until)]
            case .resumed: failure = nil; return []
            case nil: return []
            }
        }
        var events: [AgentEvent] = []
        if !started { started = true; events.append(.sessionStarted("chat-history")) }   // aider continues from the folder's chat history
        let line = raw.trimmingCharacters(in: .whitespaces)
        if Self.notes.contains(where: line.hasPrefix) || line.wholeMatch(of: /Added .+ to the chat\./) != nil
            || !said && Self.banner.contains(where: line.hasPrefix) { return events }
        if let path = line.firstMatch(of: /^Applied edit to (.+)$/)?.output.1 {
            edits += 1
            return events + flush() + card("file_change", ["paths": .array([.string(String(path))])], "update \(path)")
        }
        if let path = line.firstMatch(of: /^Did not apply edit to (.+) \(--dry-run\)$/)?.output.1 {
            edits += 1
            return events + flush() + card("file_change", ["paths": .array([.string(String(path))])], "Not applied (read only): \(path)")
        }
        if let m = line.firstMatch(of: /^Commit ([0-9a-f]{7,}) (.+)$/) {
            return events + flush() + card("git_commit", ["message": .string(String(m.output.2))], "commit \(m.output.1)")
        }
        if let m = line.firstMatch(of: /^Tokens: ([0-9.]+k?) sent.*?, ([0-9.]+k?) received\./) {
            usage.inputTokens += Self.count(String(m.output.1))
            usage.outputTokens += Self.count(String(m.output.2))
            return events
        }
        // Only Aider's own errors (litellm's exception, its missing-key check), not an answer that talks about API keys.
        if line.contains("AuthenticationError") || line.contains("Missing these environment variables") {
            failure = CLIError("Aider on the server has no working model key. Add one in the server's CLI settings.")
            return events
        }
        guard !line.isEmpty || !text.isEmpty else { return events }
        let chunk = (text.isEmpty ? "" : "\n") + raw
        text += chunk; said = true
        return events + [.textDelta(chunk)]
    }

    private func card(_ name: String, _ input: [String: JSONValue], _ output: String) -> [AgentEvent] {
        let call = ToolCall(id: UUID().uuidString, name: name, input: .object(input))
        let result = ToolResult(toolUseID: call.id, content: output)
        return [.message(Message(role: .assistant, blocks: [.toolUse(call)])), .toolRunning(call), .toolFinished(call, result),
                .message(Message(role: .user, blocks: [.toolResult(result)]))]
    }

    private mutating func flush() -> [AgentEvent] {
        defer { text = "" }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? [] : [.message(Message(role: .assistant, blocks: [.text(t)]))]
    }

    mutating func finish() throws -> [AgentEvent] {
        if let failure { throw failure }
        guard said || edits > 0 else { throw CLIError("Aider stopped without an answer. Is it installed with a model key on the server?") }
        return flush() + [.usage(usage), .finished(.endTurn)]
    }

    /// "2.1k" → 2100
    static func count(_ s: String) -> Int {
        s.hasSuffix("k") ? Int((Double(s.dropLast()) ?? 0) * 1000) : Int(Double(s) ?? 0)
    }
}
