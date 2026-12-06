import Foundation

/// Coding agents that run on the server under the user's own subscription.
public enum ServerCLI: String, Sendable, Codable, CaseIterable, Identifiable {
    case codex
    case claudeCode
    case gemini
    case opencode
    case antigravity
    case aider

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .codex: "Codex"
        case .claudeCode: "Claude Code"
        case .gemini: "Gemini CLI"
        case .opencode: "OpenCode"
        case .antigravity: "Antigravity CLI"
        case .aider: "Aider"
        }
    }

    public var executable: String {
        switch self {
        case .codex: "codex"
        case .claudeCode: "claude"
        case .gemini: "gemini"
        case .opencode: "opencode"
        case .antigravity: "agy"
        case .aider: "aider"
        }
    }

    /// Installs or updates into ~/.local without root (official installers / npm with a user prefix).
    public var installCommand: String {
        switch self {
        case .codex:
            "mkdir -p ~/.local/bin && npm install -g --prefix ~/.local @openai/codex@latest"
        case .claudeCode:
            "curl -fsSL https://claude.ai/install.sh | bash"
        case .gemini:
            "mkdir -p ~/.local/bin && npm install -g --prefix ~/.local @google/gemini-cli@latest"
        case .opencode:
            "mkdir -p ~/.local/bin && npm install -g --prefix ~/.local @opencode/cli@latest"
        case .antigravity:
            "curl -fsSL https://antigravity.google/cli/install.sh | bash -s -- --skip-aliases"
        case .aider:
            "curl -LsSf https://aider.chat/install.sh | sh"
        }
    }

    /// Prints something containing "logged in"/"Logged in" when authenticated.
    public var statusCommand: String {
        switch self {
        case .codex: "codex login status 2>&1"
        case .claudeCode: "claude auth status 2>&1"
        case .gemini: GeminiAuth.statusCommand
        case .opencode: OpenCodeAuth.statusCommand
        case .antigravity: "command -v agy >/dev/null 2>&1 && echo installed"
        case .aider: AiderAuth.statusCommand
        }
    }
}

/// How much a server CLI may do without asking (headless runs cannot ask interactively).
public enum CLIAccess: String, Sendable, Codable, CaseIterable, Identifiable {
    case readOnly
    case edit
    case full

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .readOnly: "Read only"
        case .edit: "Edit files"
        case .full: "Full access"
        }
    }
}

public enum ServerCLIRun {
    /// The shell command for one headless turn. `sessionID` continues an earlier conversation.
    /// Loads the connection tokens (MCPConnections' env file) for a run: Claude Code and Codex read MCP bearer tokens
    /// from the environment, and a login shell only loads them through ~/.profile or ~/.bashrc, which a custom
    /// ~/.bash_profile can skip.
    static let connectionEnv = "[ -f ~/.config/deckhand/env ] && . ~/.config/deckhand/env; "

    public static func command(
        _ cli: ServerCLI, prompt: String, workingDirectory: String, sessionID: String?, access: CLIAccess, options: CLIOptions = .init()
    ) -> String {
        let dir = ServerTools.shellPath(workingDirectory)
        // Most CLIs take the prompt as a positional argument: one that starts with "-" (a pasted bullet list) would be
        // read as an option. A leading space keeps every option parser off it and means nothing to the model.
        let prompt = prompt.hasPrefix("-") ? " " + prompt : prompt
        let p = ShellQuote.quote(prompt)
        switch cli {
        case .codex:
            let sandbox = switch access {
            case .readOnly: "read-only"
            case .edit: "workspace-write"
            case .full: "danger-full-access"
            }
            var cmd = connectionEnv + "cd \(dir) && codex exec --json --skip-git-repo-check -s \(sandbox)" + CLIModels.flags(cli, options)
            if let sessionID { cmd += " resume \(ShellQuote.quote(sessionID))" }
            return cmd + " \(p) < /dev/null"
        case .claudeCode:
            let mode = switch access {
            case .readOnly: "--permission-mode plan"
            case .edit: "--permission-mode acceptEdits"
            // Claude Code refuses bypassPermissions as root, so a root login allows every shell command instead
            // (house rules still apply through the PreToolUse hook).
            case .full: #"$([ "$(id -u)" = 0 ] && echo '--permission-mode acceptEdits --allowedTools Bash' || echo '--permission-mode bypassPermissions')"#
            }
            let asks = access == .edit ? options.askDirectory : nil
            var cmd = connectionEnv + "cd \(dir) && " + (asks.map(PermissionPrompt.prefix) ?? "")
                + "claude -p \(p) --output-format stream-json --verbose --include-partial-messages \(mode)" + CLIModels.flags(cli, options)
                + (asks != nil ? PermissionPrompt.claudeFlags : "")
            if let sessionID { cmd += " --resume \(ShellQuote.quote(sessionID))" }
            return cmd + " < /dev/null"
        case .gemini:
            let mode = switch access {
            case .readOnly: "plan"
            case .edit: "auto_edit"
            case .full: "yolo"
            }
            // Gemini CLI has no flag to add to its system prompt; extra instructions lead the prompt instead.
            let text = options.instructions.map { "<instructions>\n\($0)\n</instructions>\n\n\(prompt)" } ?? prompt
            var cmd = "cd \(dir) && gemini -p \(ShellQuote.quote(text)) --output-format stream-json --approval-mode \(mode)" + CLIModels.flags(cli, options)
            if let sessionID { cmd += " --resume \(ShellQuote.quote(sessionID))" }
            return cmd + " < /dev/null"
        case .opencode:
            // Read only: OpenCode's plan agent. Edit files: permission requests are refused (no one to ask).
            // Full access: --auto approves them.
            let mode = switch access {
            case .readOnly: " --agent plan"
            case .edit: ""
            case .full: " --auto"
            }
            let text = options.instructions.map { "<instructions>\n\($0)\n</instructions>\n\n\(prompt)" } ?? prompt
            var cmd = "cd \(dir) && opencode run --format json\(mode)" + CLIModels.flags(cli, options)
            if let sessionID { cmd += " --session \(ShellQuote.quote(sessionID))" }
            return cmd + " \(ShellQuote.quote(text)) < /dev/null"
        case .antigravity:
            // Plan reads only; accept-edits changes files, other actions are soft-denied (no one can approve them);
            // full access skips the permission checks.
            let mode = switch access {
            case .readOnly: " --mode plan"
            case .edit: " --mode accept-edits"
            case .full: " --dangerously-skip-permissions"
            }
            let text = options.instructions.map { "<instructions>\n\($0)\n</instructions>\n\n\(prompt)" } ?? prompt
            var cmd = "cd \(dir) && PATH=\"$HOME/.local/bin:$PATH\" agy -p \(ShellQuote.quote(text)) --output-format stream-json\(mode)" + CLIModels.flags(cli, options)
            if let sessionID { cmd += " --conversation \(ShellQuote.quote(sessionID))" }
            return cmd + " < /dev/null"
        case .aider:
            // Read only: --dry-run (edits are shown, not written). Aider never runs shell commands headless (they need
            // an explicit yes); suggesting them and fetching URLs from the message are switched off too.
            let mode = access == .readOnly ? " --dry-run" : ""
            let text = options.instructions.map { "<instructions>\n\($0)\n</instructions>\n\n\(prompt)" } ?? prompt
            var cmd = "cd \(dir) && PATH=\"$HOME/.local/bin:$PATH\" aider --message \(ShellQuote.quote(text)) --yes-always --no-pretty --no-stream"
                + " --no-fancy-input --no-check-update --no-show-model-warnings --no-suggest-shell-commands --no-detect-urls\(mode)"
                + CLIModels.flags(cli, options)
            if sessionID != nil { cmd += " --restore-chat-history" }
            return cmd + " < /dev/null"
        }
    }

    /// Runs one turn detached from the connection: it keeps going on the server if the phone disconnects.
    /// Pass `fromLine` > 1, or `start: false`, to reattach to a run that is already there; nothing is started then.
    /// `sudo`: the run uses the password stored by `RunSudo.prepare` (call that first).
    public static func runDetached(
        _ cli: ServerCLI, shell: any StreamingShell, prompt: String, workingDirectory: String,
        sessionID: String?, access: CLIAccess, options: CLIOptions = .init(), run: DetachedRun, fromLine: Int = 1,
        start: Bool? = nil, meta: DetachedRun.Meta? = nil, notify: DetachedRun.Notify? = nil, startAt: Date? = nil,
        sudo: Bool = false, apiKey: Bool = false
    ) -> AsyncThrowingStream<AgentEvent, Error> {
        let limitAware = LimitAwareRun.command(
            cli, prompt: prompt, workingDirectory: workingDirectory, sessionID: sessionID, access: access, options: options, run: run,
            startAt: startAt)
        // An own-key task on the server: the CLI uses the API key RunKey.prepare stored (then deleted at once).
        let keyed = apiKey ? RunKey.wrap(limitAware, run: run, cli: cli) : limitAware
        let cliCommand = sudo ? RunSudo.wrap(keyed, run: run) : keyed
        return AsyncThrowingStream { continuation in
            let task = Task {
                var decoder = cli.decoder()
                do {
                    // Reattaching never starts anything, also when no line was read yet.
                    if start ?? (fromLine <= 1) {
                        let started = try await shell.run(run.startCommand(cliCommand, meta: meta, notify: notify), timeout: .seconds(30))
                        guard started.stdout.contains("started") else { throw CLIError("Couldn't start \(cli.displayName) on the server.") }
                    }
                    var line = max(1, fromLine)
                    var exit: Int32?
                    for try await text in shell.streamLines(run.readCommand(fromLine: line)) {
                        switch DetachedRun.marker(text) {
                        case .exit(let code): exit = code
                        case .missing: throw CLIError("This run is no longer on the server.")
                        case nil:
                            for event in try decoder.consume(line: text) { continuation.yield(event) }
                            line += 1
                            continuation.yield(.checkpoint(line))
                        }
                    }
                    guard exit != nil else { throw CLIError("Lost the connection to the run.") }
                    if exit == 143 { continuation.yield(.finished(.cancelled)) } else {
                        for event in try decoder.finish() { continuation.yield(event) }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: decoder.failure ?? error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Runs one turn and translates the CLI's JSON lines into agent events.
    public static func run(
        _ cli: ServerCLI, shell: any StreamingShell, prompt: String, workingDirectory: String,
        sessionID: String?, access: CLIAccess, options: CLIOptions = .init()
    ) -> AsyncThrowingStream<AgentEvent, Error> {
        let command = command(cli, prompt: prompt, workingDirectory: workingDirectory, sessionID: sessionID, access: access, options: options)
        return AsyncThrowingStream { continuation in
            let task = Task {
                var decoder = cli.decoder()
                do {
                    for try await line in shell.streamLines(command) {
                        for event in try decoder.consume(line: line) { continuation.yield(event) }
                    }
                    for event in try decoder.finish() { continuation.yield(event) }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.yield(.finished(.cancelled))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: decoder.failure ?? error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

public struct CLIError: Error, LocalizedError, Sendable, Equatable {
    public var message: String
    public init(_ message: String) { self.message = message }
    /// Looked up in the app's string catalog by its English text (falls back to it).
    public var errorDescription: String? { String(localized: String.LocalizationValue(message)) }
}

/// Lines the limit-aware wrapper adds to the CLI's output (see `LimitAwareRun`).
enum WrapperLine {
    case waiting(Date)
    case resumed

    static func parse(_ json: JSONValue) -> WrapperLine? {
        switch json["type"]?.stringValue {
        case "deckhand.waiting": .waiting(Date(timeIntervalSince1970: json["until"]?.doubleValue ?? 0))
        case "deckhand.resumed": .resumed
        default: nil
        }
    }
}

extension ServerCLI {
    func decoder() -> any CLIEventDecoder {
        switch self {
        case .codex: CodexEventDecoder()
        case .claudeCode: ClaudeCodeEventDecoder()
        case .gemini: GeminiEventDecoder()
        case .opencode: OpenCodeEventDecoder()
        case .antigravity: AntigravityEventDecoder()
        case .aider: AiderEventDecoder()
        }
    }
}

protocol CLIEventDecoder: Sendable {
    /// The CLI's own error message, if it reported one before failing.
    var failure: CLIError? { get }
    mutating func consume(line: String) throws -> [AgentEvent]
    mutating func finish() throws -> [AgentEvent]
}

extension JSONValue {
    fileprivate var objectOrEmpty: JSONValue { objectValue == nil ? .object([:]) : self }
}

// MARK: - Codex (`codex exec --json`)

struct CodexEventDecoder: CLIEventDecoder {
    private var started: [String: ToolCall] = [:]
    private var finished = false
    private(set) var failure: CLIError?

    mutating func consume(line: String) throws -> [AgentEvent] {
        guard let json = try? JSONValue.parse(line), let type = json["type"]?.stringValue else { return [] }
        switch WrapperLine.parse(json) {
        case .waiting(let until): failure = nil; return [.waitingForLimit(until: until)]
        case .resumed: failure = nil; finished = false; return []
        case nil: break
        }
        switch type {
        case "thread.started":
            return json["thread_id"]?.stringValue.map { [.sessionStarted($0)] } ?? []
        case "item.started":
            guard let item = json["item"], let call = Self.toolCall(for: item) else { return [] }
            started[call.id] = call
            return [.message(Message(role: .assistant, blocks: [.toolUse(call)])), .toolRunning(call)]
        case "item.completed":
            guard let item = json["item"] else { return [] }
            switch item["type"]?.stringValue {
            case "agent_message":
                let text = item["text"]?.stringValue ?? ""
                return text.isEmpty ? [] : [.message(Message(role: .assistant, blocks: [.text(text)]))]
            case "reasoning":
                let text = item["text"]?.stringValue ?? ""
                return text.isEmpty ? [] : [.message(Message(role: .assistant, blocks: [.thinking(text: text, signature: nil)]))]
            default:
                guard let call = Self.toolCall(for: item) else { return [] }
                var events: [AgentEvent] = []
                if started.removeValue(forKey: call.id) == nil {
                    events.append(.message(Message(role: .assistant, blocks: [.toolUse(call)])))
                }
                let result = Self.result(for: item, callID: call.id)
                events.append(.toolFinished(call, result))
                events.append(.message(Message(role: .user, blocks: [.toolResult(result)])))
                return events
            }
        case "turn.completed":
            finished = true
            failure = nil
            let u = json["usage"]
            return [
                .usage(Usage(
                    inputTokens: u?["input_tokens"]?.intValue ?? 0,
                    outputTokens: u?["output_tokens"]?.intValue ?? 0,
                    cacheReadTokens: u?["cached_input_tokens"]?.intValue ?? 0)),
                .finished(.endTurn),
            ]
        case "turn.failed":
            let message = json["error"]?["message"]?.stringValue ?? "Codex failed."
            // Reported when the stream ends: a limit-aware run may still wait and continue after this.
            failure = CLIError(Self.friendly(message))
        case "error":
            let message = json["message"]?.stringValue ?? ""
            if !message.hasPrefix("Re-connecting") { failure = CLIError(Self.friendly(message)) }
        default:
            break
        }
        return []
    }

    mutating func finish() throws -> [AgentEvent] {
        if let failure { throw failure }
        if finished { return [] }
        return [.finished(.other)]
    }

    static func friendly(_ message: String) -> String {
        if message.contains("requires a newer version of Codex") {
            return "Codex on the server is too old for this model. Update it from the server's CLI settings."
        }
        return message
    }

    static func toolCall(for item: JSONValue) -> ToolCall? {
        guard let id = item["id"]?.stringValue, let type = item["type"]?.stringValue else { return nil }
        switch type {
        case "agent_message", "reasoning":
            return nil
        case "command_execution":
            return ToolCall(id: id, name: "run_command", input: ["command": .string(Self.unwrap(item["command"]?.stringValue ?? ""))])
        case "file_change":
            let paths = (item["changes"]?.arrayValue ?? []).compactMap { $0["path"]?.stringValue }
            return ToolCall(id: id, name: "file_change", input: ["paths": .array(paths.map { .string($0) })])
        default:
            return ToolCall(id: id, name: type, input: item)
        }
    }

    /// `/bin/bash -lc 'uname -r'` → `uname -r`
    static func unwrap(_ command: String) -> String {
        for prefix in ["/bin/bash -lc ", "bash -lc ", "/bin/sh -c ", "sh -c "] where command.hasPrefix(prefix) {
            var rest = String(command.dropFirst(prefix.count))
            if rest.hasPrefix("'"), rest.hasSuffix("'"), rest.count >= 2 {
                rest = String(rest.dropFirst().dropLast()).replacingOccurrences(of: "'\\''", with: "'")
            } else if rest.hasPrefix("\""), rest.hasSuffix("\""), rest.count >= 2 {
                var out = ""
                var escaped = false
                for ch in rest.dropFirst().dropLast() {
                    if escaped {
                        if !"\"\\$`".contains(ch) { out.append("\\") }
                        out.append(ch)
                        escaped = false
                    } else if ch == "\\" {
                        escaped = true
                    } else {
                        out.append(ch)
                    }
                }
                rest = out
            }
            return rest
        }
        return command
    }

    static func result(for item: JSONValue, callID: String) -> ToolResult {
        switch item["type"]?.stringValue {
        case "command_execution":
            let code = item["exit_code"]?.intValue
            let output = item["aggregated_output"]?.stringValue ?? ""
            let failed = (code ?? 0) != 0 || item["status"]?.stringValue == "failed"
            return ToolResult(toolUseID: callID, content: "exit code: \(code.map(String.init) ?? "?")\n\(output)", isError: failed)
        case "file_change":
            let lines = (item["changes"]?.arrayValue ?? []).map {
                "\($0["kind"]?.stringValue ?? "update") \($0["path"]?.stringValue ?? "")"
            }
            return ToolResult(toolUseID: callID, content: lines.joined(separator: "\n"), isError: item["status"]?.stringValue == "failed")
        default:
            return ToolResult(toolUseID: callID, content: item.jsonString(), isError: item["status"]?.stringValue == "failed")
        }
    }
}

// MARK: - Claude Code (`claude -p --output-format stream-json --verbose`)

struct ClaudeCodeEventDecoder: CLIEventDecoder {
    private var calls: [String: ToolCall] = [:]
    private var finished = false
    private(set) var failure: CLIError?

    mutating func consume(line: String) throws -> [AgentEvent] {
        guard let json = try? JSONValue.parse(line), let type = json["type"]?.stringValue else { return [] }
        switch WrapperLine.parse(json) {
        case .waiting(let until): failure = nil; return [.waitingForLimit(until: until)]
        case .resumed: failure = nil; finished = false; return []
        case nil: break
        }
        switch type {
        case "system":
            if json["subtype"]?.stringValue == "init", let id = json["session_id"]?.stringValue { return [.sessionStarted(id)] }
        case "stream_event":
            // --include-partial-messages: text while it is written; the whole message follows as "assistant".
            guard let event = json["event"], event["type"]?.stringValue == "content_block_delta", let delta = event["delta"] else { return [] }
            switch delta["type"]?.stringValue {
            case "text_delta": return delta["text"]?.stringValue.map { [.textDelta($0)] } ?? []
            case "thinking_delta": return delta["thinking"]?.stringValue.map { [.thinkingDelta($0)] } ?? []
            default: return []
            }
        case "assistant":
            var blocks: [ContentBlock] = []
            var running: [ToolCall] = []
            for block in json["message"]?["content"]?.arrayValue ?? [] {
                switch block["type"]?.stringValue {
                case "text":
                    if let t = block["text"]?.stringValue, !t.isEmpty { blocks.append(.text(t)) }
                case "thinking":
                    if let t = block["thinking"]?.stringValue, !t.isEmpty { blocks.append(.thinking(text: t, signature: nil)) }
                case "tool_use":
                    let call = Self.normalize(
                        id: block["id"]?.stringValue ?? UUID().uuidString,
                        name: block["name"]?.stringValue ?? "tool",
                        input: block["input"]?.objectOrEmpty ?? .object([:]))
                    calls[call.id] = call
                    blocks.append(.toolUse(call))
                    running.append(call)
                default:
                    break
                }
            }
            guard !blocks.isEmpty else { return [] }
            return [.message(Message(role: .assistant, blocks: blocks))] + running.map { .toolRunning($0) }
        case "user":
            var events: [AgentEvent] = []
            var results: [ContentBlock] = []
            for block in json["message"]?["content"]?.arrayValue ?? [] where block["type"]?.stringValue == "tool_result" {
                let id = block["tool_use_id"]?.stringValue ?? ""
                let content: String
                if let s = block["content"]?.stringValue { content = s } else {
                    content = (block["content"]?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
                }
                let result = ToolResult(toolUseID: id, content: content, isError: block["is_error"]?.boolValue ?? false)
                if let call = calls[id] { events.append(.toolFinished(call, result)) }
                results.append(.toolResult(result))
            }
            if !results.isEmpty { events.append(.message(Message(role: .user, blocks: results))) }
            return events
        case "result":
            finished = true
            let u = json["usage"]
            var events: [AgentEvent] = [.usage(Usage(
                inputTokens: u?["input_tokens"]?.intValue ?? 0,
                outputTokens: u?["output_tokens"]?.intValue ?? 0,
                cacheReadTokens: u?["cache_read_input_tokens"]?.intValue ?? 0))]
            if json["is_error"]?.boolValue == true {
                let message = json["result"]?.stringValue ?? json["subtype"]?.stringValue ?? "Claude Code failed."
                // Reported when the stream ends: a limit-aware run may still wait and continue after this.
                failure = CLIError(Self.friendly(message))
                finished = false
                return events
            }
            failure = nil
            events.append(.finished(.endTurn))
            return events
        default:
            break
        }
        return []
    }

    mutating func finish() throws -> [AgentEvent] {
        if finished { return [] }
        if let failure { throw failure }
        throw CLIError("Claude Code stopped without a result. Is it installed and logged in on the server?")
    }

    static func friendly(_ message: String) -> String {
        // An own-key run on the server: the key itself was refused.
        if message.contains("external API key") {
            return "Your API key was refused. Check it in Settings → Model."
        }
        if message.contains("/login") || message.contains("Invalid API key") {
            return "Claude Code on the server is not logged in. Log in from the server's CLI settings."
        }
        return message
    }

    /// Maps Claude Code's tool names onto the app's tool vocabulary so the cards look the same.
    static func normalize(id: String, name: String, input: JSONValue) -> ToolCall {
        func s(_ k: String) -> JSONValue { input[k] ?? .string("") }
        switch name {
        case "Bash": return ToolCall(id: id, name: "run_command", input: ["command": s("command")])
        case "Read": return ToolCall(id: id, name: "read_file", input: ["path": s("file_path")])
        case "Write": return ToolCall(id: id, name: "write_file", input: ["path": s("file_path"), "content": s("content")])
        case "Edit", "MultiEdit":
            return ToolCall(id: id, name: "edit_file", input: [
                "path": s("file_path"), "old_string": s("old_string"), "new_string": s("new_string"),
            ])
        case "Grep": return ToolCall(id: id, name: "search", input: ["pattern": s("pattern")])
        case "Glob": return ToolCall(id: id, name: "search", input: ["pattern": s("pattern")])
        case "LS": return ToolCall(id: id, name: "list_directory", input: ["path": s("path")])
        default: return ToolCall(id: id, name: name, input: input)
        }
    }
}
