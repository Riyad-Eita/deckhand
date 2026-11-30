import Foundation

/// A saved procedure (deploy, restore, rotate keys): steps with a command and an optional check, run in order on one
/// or several servers. `{{name}}` or `{{name:default}}` placeholders in any step are asked for once before a run.
public struct Runbook: Codable, Sendable, Hashable, Identifiable {
    public struct Step: Codable, Sendable, Hashable, Identifiable {
        public var id = UUID()
        public var title: String
        public var command: String
        /// Runs after the command; exit 0 means the step worked. Empty: the command's own exit code decides.
        public var check: String
        /// Wait for a tap before this step (to look at the server first, or for a step that can't be undone).
        public var pause: Bool

        public init(title: String = "", command: String, check: String = "", pause: Bool = false) {
            self.title = title; self.command = command; self.check = check; self.pause = pause
        }

        /// The title, or the command's first line when there is none.
        public var displayTitle: String {
            let t = title.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty { return t }
            let first = command.split(separator: "\n").first.map(String.init) ?? command
            return first.count > 60 ? String(first.prefix(60)) + "…" : first
        }

        /// Why this step can destroy data or lock the user out, if it can (the same check agent tool calls get).
        public var danger: String? {
            DangerCheck.assess(ToolCall(id: id.uuidString, name: "run_command", input: ["command": .string(command)]))
        }
    }

    public var id = UUID()
    public var title: String
    public var notes: String
    public var steps: [Step]
    public var created = Date()
    public var lastRun: Date?

    public init(title: String, notes: String = "", steps: [Step]) {
        self.title = title; self.notes = notes; self.steps = steps
    }

    // MARK: Placeholders


    /// Placeholders of all steps (commands and checks), in order of first appearance; a repeated name is asked once.
    public var placeholders: [Snippet.Placeholder] {
        var out: [Snippet.Placeholder] = []
        for text in steps.flatMap({ [$0.command, $0.check] }) {
            for p in Snippet(title: "", command: text).placeholders where !out.contains(where: { $0.name == p.name }) { out.append(p) }
        }
        return out
    }

    /// The runbook with placeholders filled in. A missing value uses the default, wherever in the runbook it was given.
    public func filled(_ given: [String: String]) -> Runbook {
        var values = Dictionary(placeholders.map { ($0.name, $0.defaultValue) }, uniquingKeysWith: { a, _ in a })
        for (k, v) in given { values[k] = v }
        var copy = self
        for i in copy.steps.indices {
            copy.steps[i].command = Snippet(title: "", command: steps[i].command).filled(values)
            copy.steps[i].check = Snippet(title: "", command: steps[i].check).filled(values)
        }
        return copy
    }

    // MARK: From a conversation

    /// The shell commands a conversation ran successfully, as steps: the agent's work turned into a procedure to
    /// repeat. Failed commands and exact repeats are left out; read-only looks stay in (they are often the checks).
    public static func steps(from messages: [Message]) -> [Step] {
        var results: [String: ToolResult] = [:]
        for m in messages { for case .toolResult(let r) in m.blocks { results[r.toolUseID] = r } }
        var seen = Set<String>()
        var out: [Step] = []
        for m in messages where m.role == .assistant {
            for case .toolUse(let call) in m.blocks where call.name == "run_command" {
                guard let command = call.input["command"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !command.isEmpty, seen.insert(command).inserted else { continue }
                if let r = results[call.id], r.isError || exitCode(r.content).map({ $0 != 0 }) == true { continue }
                out.append(Step(title: call.input["description"]?.stringValue ?? "", command: command))
            }
        }
        return out
    }

    /// "exit code: 2\n…" (the app's own runs and Codex) → 2.
    static func exitCode(_ content: String) -> Int? {
        guard let m = content.firstMatch(of: /^exit code: (-?\d+)/) else { return nil }
        return Int(m.output.1)
    }
}

/// Runs a runbook: every step in order on each server, stopping that server at its first failed step.
public enum RunbookRun {
    public enum StepState: Sendable, Hashable {
        case waiting
        /// Paused before the step until `gate` lets it go.
        case paused
        case running
        case done(output: String, seconds: Double)
        case failed(output: String)
        case skipped

        public var finished: Bool {
            switch self {
            case .done, .failed, .skipped: true
            default: false
            }
        }
    }

    public enum Decision: Sendable { case run, skip, stop }

    /// The shell line for one step: its command, then its check if it has one. The marker line tells them apart.
    static func script(_ step: Runbook.Step) -> String {
        let check = step.check.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !check.isEmpty else { return step.command }
        return "{\n\(step.command)\n} || exit $?\necho '@@deckhand:check'\n\(check)"
    }

    /// Runs `runbook` on the targets: one server after another (`parallel` false: the rest are skipped once a server
    /// fails), or all at once. Before a step with `pause`, `gate` is asked what to do (once per server).
    public static func run(
        _ runbook: Runbook, on targets: [FleetRun.Target], parallel: Bool, timeout: Duration = .seconds(600),
        gate: @escaping @Sendable (UUID, Int) async -> Decision,
        update: @escaping @Sendable (UUID, Int, StepState) async -> Void
    ) async {
        @Sendable func one(_ t: FleetRun.Target) async -> Bool {
            var shell: (any RemoteShell)?
            for (i, step) in runbook.steps.enumerated() {
                if step.pause {
                    await update(t.id, i, .paused)
                    switch await gate(t.id, i) {
                    case .run: break
                    case .skip: await update(t.id, i, .skipped); continue
                    case .stop:
                        for j in i..<runbook.steps.count { await update(t.id, j, .skipped) }
                        return false
                    }
                }
                await update(t.id, i, .running)
                let start = Date()
                do {
                    if shell == nil { shell = try await t.shell() }
                    let r = try await shell!.run(script(step), timeout: timeout)
                    let output = Self.output(r)
                    if r.exitCode == 0 {
                        await update(t.id, i, .done(output: output, seconds: Date().timeIntervalSince(start)))
                        continue
                    }
                    let checkFailed = r.stdout.contains("@@deckhand:check")
                    let reason = checkFailed ? String(localized: "The check failed (exit \(r.exitCode)).") : String(localized: "Exit code \(r.exitCode).")
                    await update(t.id, i, .failed(output: reason + (output.isEmpty ? "" : "\n" + output)))
                } catch {
                    await update(t.id, i, .failed(output: error.localizedDescription))
                }
                for j in (i + 1)..<max(i + 1, runbook.steps.count) { await update(t.id, j, .skipped) }
                return false
            }
            return true
        }
        if parallel {
            await withTaskGroup(of: Void.self) { group in
                for t in targets { group.addTask { _ = await one(t) } }
            }
        } else {
            var stopped = false
            for t in targets {
                if stopped {
                    for j in runbook.steps.indices { await update(t.id, j, .skipped) }
                    continue
                }
                if await !one(t) { stopped = true }
            }
        }
    }

    static func output(_ r: CommandResult) -> String {
        let stdout = r.stdout.replacingOccurrences(of: "@@deckhand:check\n", with: "").replacingOccurrences(of: "@@deckhand:check", with: "")
        let both = stdout + (r.stderr.isEmpty ? "" : (stdout.isEmpty ? "" : "\n") + r.stderr)
        return String(both.trimmingCharacters(in: .whitespacesAndNewlines).suffix(20_000))
    }
}
