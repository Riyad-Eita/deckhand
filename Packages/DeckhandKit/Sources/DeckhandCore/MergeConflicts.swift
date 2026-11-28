import Foundation

/// Resolving merge conflicts on the phone: a conflicted file split into its conflicts (both sides, and the base
/// with diff3 markers), a choice per conflict, the resolved text written back, then the merge or rebase finished.
public enum MergeConflicts {
    public struct Conflict: Sendable, Hashable {
        public var ours: String
        public var base: String?
        public var theirs: String
        /// What follows the markers, e.g. "HEAD" and "feature/login".
        public var oursLabel: String
        public var theirsLabel: String
    }

    public enum Segment: Sendable, Hashable {
        case text(String)
        case conflict(Conflict)
    }

    public enum Choice: Sendable, Hashable {
        case ours, theirs, both, custom(String)
    }

    /// Splits a file at its conflict markers. Text keeps its line endings; a file without conflicts is one segment.
    public static func parse(_ file: String) -> [Segment] {
        var out: [Segment] = []
        var text = ""
        var ours: [Substring]?, base: [Substring]?, theirs: [Substring]?
        var oursLabel = "", stage = 0   // 1 ours, 2 base, 3 theirs
        let lines = file.split(separator: "\n", omittingEmptySubsequences: false)
        for (i, line) in lines.enumerated() {
            let last = i == lines.count - 1
            if stage == 0, line.hasPrefix("<<<<<<< ") || line == "<<<<<<<" {
                if !text.isEmpty { out.append(.text(text)); text = "" }
                oursLabel = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces)
                ours = []; stage = 1; continue
            }
            if stage == 1 || stage == 2, line.hasPrefix("||||||| ") || line == "|||||||" { base = []; stage = 2; continue }
            if stage == 1 || stage == 2, line == "=======" { theirs = []; stage = 3; continue }
            if stage == 3, line.hasPrefix(">>>>>>> ") || line == ">>>>>>>" {
                out.append(.conflict(Conflict(ours: join(ours), base: base.map(join), theirs: join(theirs),
                                              oursLabel: oursLabel, theirsLabel: String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces))))
                ours = nil; base = nil; theirs = nil; stage = 0; continue
            }
            switch stage {
            case 1: ours?.append(line)
            case 2: base?.append(line)
            case 3: theirs?.append(line)
            default: text += line + (last ? "" : "\n")
            }
        }
        if stage != 0 { // unterminated markers: keep the file as it was
            return [.text(file)]
        }
        if !text.isEmpty { out.append(.text(text)) }
        return out
    }

    static func join(_ lines: [Substring]?) -> String {
        (lines ?? []).map { $0 + "\n" }.joined()
    }

    public static func conflicts(_ segments: [Segment]) -> [Conflict] {
        segments.compactMap { if case .conflict(let c) = $0 { c } else { nil } }
    }

    /// The file with every conflict replaced by its choice; nil while one has none.
    public static func resolve(_ segments: [Segment], choices: [Int: Choice]) -> String? {
        var out = ""
        var n = 0
        for s in segments {
            switch s {
            case .text(let t): out += t
            case .conflict(let c):
                guard let choice = choices[n] else { return nil }
                switch choice {
                case .ours: out += c.ours
                case .theirs: out += c.theirs
                case .both: out += c.ours + c.theirs
                case .custom(let t): out += t.hasSuffix("\n") || t.isEmpty ? t : t + "\n"
                }
                n += 1
            }
        }
        return out
    }

    // MARK: - Server side

    /// What is going on in the repository: "merge", "rebase", "cherry-pick" or "".
    public static func stateCommand(_ repo: String) -> String {
        Git.git(repo, #"rev-parse --git-dir"#) + #" | { read d; if [ -d "$d/rebase-merge" ] || [ -d "$d/rebase-apply" ]; then echo rebase; elif [ -f "$d/MERGE_HEAD" ]; then echo merge; elif [ -f "$d/CHERRY_PICK_HEAD" ]; then echo cherry-pick; else echo; fi; }"#
    }

    public static func readCommand(_ repo: String, path: String) -> String {
        "cd \(ServerTools.shellPath(repo)) && head -c 1000000 -- \(ShellQuote.quote(path))"
    }

    /// Writes the resolved file and marks it resolved (`git add`).
    public static func writeCommand(_ repo: String, path: String, text: String) -> String {
        let b64 = Data(text.utf8).base64EncodedString()
        return "cd \(ServerTools.shellPath(repo)) && printf '%s' '\(b64)' | base64 -d > \(ShellQuote.quote(path)) && git add -- \(ShellQuote.quote(path)) && echo @@ok"
    }

    /// Finishes once no conflict is left: commits the merge, or continues the rebase / cherry-pick.
    public static func finishCommand(_ repo: String, state: String) -> String? {
        let dir = ServerTools.shellPath(repo)
        switch state {
        case "merge": return "cd \(dir) && git commit --no-edit 2>&1 && echo @@ok"
        case "rebase": return "cd \(dir) && GIT_EDITOR=true git rebase --continue 2>&1 && echo @@ok"
        case "cherry-pick": return "cd \(dir) && GIT_EDITOR=true git cherry-pick --continue 2>&1 && echo @@ok"
        default: return nil
        }
    }

    /// Gives up: back to before the merge / rebase / cherry-pick.
    public static func abortCommand(_ repo: String, state: String) -> String? {
        guard ["merge", "rebase", "cherry-pick"].contains(state) else { return nil }
        return "cd \(ServerTools.shellPath(repo)) && git \(state) --abort 2>&1 && echo @@ok"
    }

    // MARK: - A proposal from the model

    public static let proposalInstructions = """
    You resolve one git merge conflict. You get the file's path, a few lines around the conflict, the two sides and, \
    if known, the common base. Combine the intent of both sides into code that works. Answer with the resolved lines \
    only: no markers, no explanation, no code fence.
    """

    public static func proposalPrompt(path: String, conflict c: Conflict, before: String, after: String) -> String {
        var p = "File: \(path)\n\nBefore the conflict:\n\(before.suffix(1200))\n"
        p += "\n<<<<<<< \(c.oursLabel) (ours)\n\(c.ours)"
        if let b = c.base { p += "||||||| base\n\(b)" }
        p += "=======\n\(c.theirs)>>>>>>> \(c.theirsLabel) (theirs)\n"
        p += "\nAfter the conflict:\n\(after.prefix(1200))\n"
        return p
    }

    /// The model's answer without a stray code fence.
    public static func cleanProposal(_ text: String) -> String {
        var lines = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.first?.hasPrefix("```") == true { lines.removeFirst() }
        if lines.last?.hasPrefix("```") == true { lines.removeLast() }
        return lines.joined(separator: "\n") + "\n"
    }
}
