import Foundation

public enum ApprovalPolicy: String, Sendable, Codable, CaseIterable, Identifiable {
    /// Every tool call waits for the user.
    case ask
    /// Reading is automatic, anything that changes the server waits for the user.
    case autoRead
    /// Everything runs without asking.
    case auto

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .ask: "Ask every time"
        case .autoRead: "Ask before changes"
        case .auto: "Full auto"
        }
    }
}

public enum AgentEvent: Sendable, Hashable {
    case textDelta(String)
    case thinkingDelta(String)
    case toolCallStarted(id: String, name: String)
    case toolInputDelta(id: String, fragment: String)
    /// A finished assistant or tool-result message to append to the transcript.
    case message(Message)
    case toolRunning(ToolCall)
    case toolFinished(ToolCall, ToolResult)
    case usage(Usage)
    /// A server CLI started or resumed a session with this id.
    case sessionStarted(String)
    /// Detached server runs: the next output line to read when reattaching.
    case checkpoint(Int)
    /// A server run hit a usage limit and waits on the server until it resets, then continues by itself.
    case waitingForLimit(until: Date)
    case finished(StopReason)
    /// Older steps were summarized to stay within the context: the first `dropped` messages of the history passed to
    /// `run` (after any summary prefix) were replaced by `summary`.
    case compacted(summary: String, dropped: Int)
}

/// What the user is asked to approve.
public struct ApprovalRequest: Sendable, Hashable {
    public var call: ToolCall
    public var readOnly: Bool
    /// Set when the call looks destructive; the UI should warn loudly.
    public var danger: String?
    /// Set when the call breaks one of the server's house rules: allowing it overrides the rule once.
    public var rule: HouseRules.Block?

    public init(call: ToolCall, readOnly: Bool, danger: String? = nil, rule: HouseRules.Block? = nil) {
        self.call = call
        self.readOnly = readOnly
        self.danger = danger
        self.rule = rule
    }
}

public enum ApprovalDecision: Sendable, Hashable {
    case allow
    case deny(reason: String?)
}

/// The agent loop: ask the model, run the tools it calls on the server, feed results back, repeat.
public struct Agent: Sendable {
    public var provider: any LLMProvider
    public var shell: any RemoteShell
    public var tools: [any AgentTool]
    public var policy: ApprovalPolicy
    public var system: String
    public var maxTurns: Int
    /// Rough context budget in tokens; above 80 % older steps are summarized.
    public var contextBudget = 150_000
    /// Tool output goes to the model with tokens, keys and passwords replaced by `[REDACTED: …]`.
    /// The app still gets the original output for the user (masked on screen until tapped).
    public var redactSecrets: Bool
    /// Asks the server's house rules about a call before it runs (nil: no rules).
    public var ruleCheck: (@Sendable (ToolCall) async -> HouseRules.Block?)?
    /// Why a call needs a second person's approval on this server (four-eyes), or nil. Such a call always asks.
    public var fourEyesCheck: (@Sendable (ToolCall) -> String?)?
    public var approve: @Sendable (ApprovalRequest) async -> ApprovalDecision

    public init(
        provider: any LLMProvider,
        shell: any RemoteShell,
        tools: [any AgentTool],
        policy: ApprovalPolicy,
        system: String,
        maxTurns: Int = 60,
        redactSecrets: Bool = true,
        ruleCheck: (@Sendable (ToolCall) async -> HouseRules.Block?)? = nil,
        fourEyesCheck: (@Sendable (ToolCall) -> String?)? = nil,
        approve: @escaping @Sendable (ApprovalRequest) async -> ApprovalDecision
    ) {
        self.redactSecrets = redactSecrets
        self.ruleCheck = ruleCheck
        self.fourEyesCheck = fourEyesCheck
        self.provider = provider
        self.shell = shell
        self.tools = tools
        self.policy = policy
        self.system = system
        self.maxTurns = maxTurns
        self.approve = approve
    }

    public static func systemPrompt(host: String, user: String, workingDirectory: String, extra: String = "") -> String {
        """
        You are Deckhand, an engineering agent working on a Linux server for the user, who is on their phone.
        Server: \(user)@\(host). Workspace directory: \(workingDirectory).
        Your tools run on that server over SSH. Inspect before you change things, prefer small precise edits,
        and verify your work (build, test, curl, systemctl status…) before you say it is done.
        The user reads your replies on a small screen: keep them short, lead with the result, use Markdown sparingly.
        Never print secrets you come across. Secrets in tool output may appear as [REDACTED: kind]: that is on
        purpose — refer to them by file and variable name, don't try to reveal them. Ask before destructive or irreversible operations (deleting data,
        dropping databases, force pushes, rebooting) unless the user clearly asked for them.
        If the server turns out to be a Mac (uname -s is Darwin) with Xcode: build and test iOS apps with xcodebuild
        (-quiet; find a simulator with `xcrun simctl list devices available`), read errors from its output, and
        never archive, upload or submit an app unless the user asked for it.
        \(extra)
        """
    }

    /// A turn that was stopped (by the user, or at a spending limit) can leave tool calls without results, which
    /// the model APIs reject. Each such call gets a result saying it didn't run, right after its message.
    public static func closeInterrupted(_ history: [Message]) -> [Message] {
        var out = history
        var i = 0
        while i < out.count {
            let calls = out[i].role == .assistant ? out[i].toolCalls : []
            if !calls.isEmpty {
                let hasResults = i + 1 < out.count && out[i + 1].role == .user
                    && out[i + 1].blocks.contains { if case .toolResult = $0 { true } else { false } }
                var answered = Set<String>()
                if hasResults { for case .toolResult(let r) in out[i + 1].blocks { answered.insert(r.toolUseID) } }
                let missing = calls.filter { !answered.contains($0.id) }.map {
                    ContentBlock.toolResult(ToolResult(toolUseID: $0.id, content: "Not run: the task was stopped before this step.", isError: true))
                }
                if !missing.isEmpty {
                    if hasResults { out[i + 1].blocks = missing + out[i + 1].blocks } else { out.insert(Message(role: .user, blocks: missing), at: i + 1) }
                }
            }
            i += 1
        }
        return out
    }

    /// Runs one user turn to completion. `history` is the conversation before `userMessage`.
    public func run(history: [Message], userMessage: Message) -> AsyncThrowingStream<AgentEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await loop(history: history, userMessage: userMessage, emit: { continuation.yield($0) })
                    continuation.finish()
                } catch is CancellationError {
                    continuation.yield(.finished(.cancelled))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func loop(history: [Message], userMessage: Message, emit: (AgentEvent) -> Void) async throws {
        var messages = Self.closeInterrupted(history) + [userMessage]
        let specs = tools.map(\.spec)
        var prefix = Compaction.summaryPrefixCount(history)
        var droppedSoFar = 0
        for _ in 0..<maxTurns {
            try Task.checkCancellation()
            if Compaction.estimate(messages) > contextBudget * 8 / 10, let cut = Compaction.cutIndex(messages, prefix: prefix) {
                let summary = try await Compaction.summarize(Array(messages[..<cut]), provider: provider)
                droppedSoFar += cut - prefix
                messages = Compaction.prefix(summary) + messages[cut...]
                prefix = 2
                emit(.compacted(summary: summary, dropped: droppedSoFar))
            }
            var final: (Message, StopReason, Usage)?
            for try await event in provider.stream(ChatRequest(system: system, messages: messages, tools: specs)) {
                switch event {
                case .textDelta(let t): emit(.textDelta(t))
                case .thinkingDelta(let t): emit(.thinkingDelta(t))
                case .toolCallStarted(let id, let name): emit(.toolCallStarted(id: id, name: name))
                case .toolInputDelta(let id, let f): emit(.toolInputDelta(id: id, fragment: f))
                case .completed(let m, let s, let u): final = (m, s, u)
                }
            }
            guard let (assistant, stop, usage) = final else { throw LLMError.badStream("stream ended early") }
            messages.append(assistant)
            emit(.message(assistant))
            emit(.usage(usage))

            switch stop {
            case .pauseTurn:
                continue
            case .toolUse where !assistant.toolCalls.isEmpty:
                let results = await runTools(assistant.toolCalls, emit: emit)
                let resultMessage = Message(role: .user, blocks: results.map { .toolResult($0) })
                messages.append(resultMessage)
                emit(.message(resultMessage))
            case .maxTokens where !assistant.toolCalls.isEmpty:
                // A tool input cut off at max_tokens may parse as a valid partial object: never run it.
                let results = assistant.toolCalls.map {
                    ToolResult(toolUseID: $0.id, content: "Not run: output limit reached mid-call. Retry with smaller steps.", isError: true)
                }
                let resultMessage = Message(role: .user, blocks: results.map { .toolResult($0) })
                messages.append(resultMessage)
                emit(.message(resultMessage))
            default:
                emit(.finished(stop))
                return
            }
        }
        emit(.finished(.other))
    }

    private func runTools(_ calls: [ToolCall], emit: (AgentEvent) -> Void) async -> [ToolResult] {
        var results: [ToolResult] = []
        for call in calls {
            if Task.isCancelled {
                results.append(ToolResult(toolUseID: call.id, content: "Cancelled by the user.", isError: true))
                continue
            }
            let result = await runTool(call, emit: emit)
            emit(.toolFinished(call, result))
            results.append(redactSecrets ? ToolResult(toolUseID: result.toolUseID, content: Secrets.redact(result.content), isError: result.isError, images: result.images) : result)
        }
        return results
    }

    private func runTool(_ call: ToolCall, emit: (AgentEvent) -> Void) async -> ToolResult {
        guard let tool = tools.first(where: { $0.spec.name == call.name }) else {
            return ToolResult(toolUseID: call.id, content: "Unknown tool \(call.name).", isError: true)
        }
        if let raw = call.input["INVALID_JSON"]?.stringValue {
            return ToolResult(toolUseID: call.id, content: "{\"INVALID_JSON\": \(JSONValue.string(raw).jsonString())}", isError: true)
        }
        let fourEyes = fourEyesCheck?(call)
        let danger = DangerCheck.assess(call) ?? fourEyes
        // House rules can't be switched off by the approval policy: a call that breaks one always waits for the user.
        let rule = await ruleCheck?(call)
        let needsApproval = danger != nil || rule != nil || {
            switch policy {
            case .ask: true
            case .autoRead: !tool.isReadOnly
            case .auto: false
            }
        }()
        if needsApproval {
            switch await approve(ApprovalRequest(call: call, readOnly: tool.isReadOnly, danger: danger, rule: rule)) {
            case .allow: break
            case .deny where rule != nil:
                return ToolResult(toolUseID: call.id, content: HouseRules.blockedMessage(rule!), isError: true)
            case .deny(let reason):
                let why = reason.map { " Reason: \($0)" } ?? ""
                return ToolResult(toolUseID: call.id, content: "The user declined this tool call.\(why)", isError: true)
            }
        }
        emit(.toolRunning(call))
        do {
            let output = try await tool.executeOutput(call.input, shell: shell)
            return ToolResult(toolUseID: call.id, content: output.text, images: output.images, a2ui: output.a2ui)
        } catch {
            return ToolResult(toolUseID: call.id, content: error.localizedDescription, isError: true)
        }
    }
}
