import Foundation

/// GitHub notifications through the server's `gh` (signed in with Connect GitHub): grouped by repository, open on
/// GitHub, mark read or done, and hand an issue or pull request to an agent.
public enum GitHubInbox {
    public enum Kind: String, Sendable { case issue = "Issue", pullRequest = "PullRequest", release = "Release", discussion = "Discussion", checks = "CheckSuite", other }

    public struct Item: Sendable, Hashable, Identifiable {
        public var id: String
        public var repo: String
        public var title: String
        public var kind: Kind
        /// Why it's there: review_requested, mention, assign, author, ci_activity, subscribed …
        public var reason: String
        public var unread: Bool
        public var updated: Date?
        /// The page on github.com (nil for kinds without one, like check suites).
        public var webURL: URL?
        /// Issue or PR number, when the subject is one.
        public var number: Int?
        public var canHandToAgent: Bool { (kind == .issue || kind == .pullRequest) && number != nil }
    }

    public struct Listing: Sendable, Hashable {
        public var items: [Item] = []
        public var noGH = false
        public var error: String?
        /// Repositories in the order of their newest notification.
        public var repos: [String] {
            var seen: [String] = []
            for i in items where !seen.contains(i.repo) { seen.append(i.repo) }
            return seen
        }
    }

    static let gh = PullRequests.gh
    public static let listCommand = """
    \(gh)
    [ -x "$GH" ] || { echo '@@nogh'; exit 0; }
    "$GH" api 'notifications?per_page=50' 2>&1 | tr -d '\\n'; echo
    """

    /// API subject URL → page: `…/repos/o/r/issues/12` → `https://github.com/o/r/issues/12`, `/pulls/` → `/pull/`.
    static func page(_ api: String?, repo: String, kind: Kind) -> (URL?, Int?) {
        guard let api, let r = api.range(of: "/repos/") else {
            return (kind == .release || kind == .other ? URL(string: "https://github.com/\(repo)") : nil, nil)
        }
        var path = String(api[r.upperBound...])
        path = path.replacingOccurrences(of: "/pulls/", with: "/pull/")
        let number = Int(path.split(separator: "/").last ?? "")
        return (URL(string: "https://github.com/" + path), (kind == .issue || kind == .pullRequest) ? number : nil)
    }

    public static func parse(_ output: String) -> Listing {
        var l = Listing()
        if output.contains("@@nogh") { l.noGH = true; return l }
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let json = try? JSONValue.parse(text), let list = json.arrayValue else {
            l.error = text.isEmpty ? nil : String(text.prefix(300)); return l
        }
        let iso = ISO8601DateFormatter()
        for n in list {
            guard let id = n["id"]?.stringValue, let repo = n["repository"]?["full_name"]?.stringValue else { continue }
            let kind = Kind(rawValue: n["subject"]?["type"]?.stringValue ?? "") ?? .other
            let (url, number) = page(n["subject"]?["url"]?.stringValue, repo: repo, kind: kind)
            l.items.append(Item(id: id, repo: repo, title: n["subject"]?["title"]?.stringValue ?? "", kind: kind,
                                reason: n["reason"]?.stringValue ?? "", unread: n["unread"]?.boolValue ?? false,
                                updated: n["updated_at"]?.stringValue.flatMap { iso.date(from: $0) }, webURL: url, number: number))
        }
        l.items.sort { ($0.updated ?? .distantPast) > ($1.updated ?? .distantPast) }
        return l
    }

    static func validID(_ id: String) -> Bool { !id.isEmpty && id.allSatisfy(\.isNumber) }

    /// Marks a thread read.
    public static func markReadCommand(_ id: String) -> String? {
        guard validID(id) else { return nil }
        return "\(gh)\n\"$GH\" api -X PATCH notifications/threads/\(id) >/dev/null 2>&1 && echo @@ok"
    }

    /// Marks a thread done (it leaves the inbox).
    public static func markDoneCommand(_ id: String) -> String? {
        guard validID(id) else { return nil }
        return "\(gh)\n\"$GH\" api -X DELETE notifications/threads/\(id) >/dev/null 2>&1 && echo @@ok"
    }

    /// What the agent gets: look into the issue or PR with `gh`, find the cause and propose a fix (no changes yet).
    public static func agentPrompt(_ i: Item) -> String? {
        guard i.canHandToAgent, let n = i.number else { return nil }
        let what = i.kind == .issue ? "issue" : "pull request"
        let view = i.kind == .issue ? "gh issue view \(n) -R \(i.repo) --comments" : "gh pr view \(n) -R \(i.repo) --comments"
        return """
        Look into GitHub \(what) \(i.repo)#\(n): "\(i.title)".
        Read it with `\(view)`. If this server has a checkout of \(i.repo), find the cause in the code; otherwise say what you'd need.
        Then propose a fix and wait for my OK before you change anything.
        """
    }
}
