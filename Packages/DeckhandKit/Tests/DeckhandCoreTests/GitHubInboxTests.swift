import Foundation
import Testing
@testable import DeckhandCore

@Suite struct GitHubInboxTests {
    static let sample = #"""
    [{"id":"101","unread":true,"reason":"review_requested","updated_at":"2026-11-29T10:00:00Z","subject":{"title":"Cache the session lookup","url":"https://api.github.com/repos/acme/web/pulls/42","type":"PullRequest"},"repository":{"full_name":"acme/web"}},
     {"id":"102","unread":false,"reason":"mention","updated_at":"2026-11-29T12:00:00Z","subject":{"title":"Login loops on Safari","url":"https://api.github.com/repos/acme/web/issues/77","type":"Issue"},"repository":{"full_name":"acme/web"}},
     {"id":"103","unread":true,"reason":"ci_activity","updated_at":"2026-11-28T08:00:00Z","subject":{"title":"CI failed on main","url":null,"type":"CheckSuite"},"repository":{"full_name":"acme/ops"}},
     {"id":"104","unread":true,"reason":"subscribed","updated_at":"2026-11-27T08:00:00Z","subject":{"title":"v2.0","url":"https://api.github.com/repos/acme/ops/releases/9","type":"Release"},"repository":{"full_name":"acme/ops"}}]
    """#

    @Test func parsesAndGroups() {
        let l = GitHubInbox.parse(Self.sample)
        #expect(l.items.map(\.id) == ["102", "101", "103", "104"])   // newest first
        #expect(l.repos == ["acme/web", "acme/ops"])
        let pr = l.items.first { $0.id == "101" }!
        #expect(pr.kind == .pullRequest && pr.number == 42 && pr.webURL?.absoluteString == "https://github.com/acme/web/pull/42")
        let issue = l.items.first { $0.id == "102" }!
        #expect(issue.webURL?.absoluteString == "https://github.com/acme/web/issues/77" && issue.canHandToAgent && !issue.unread)
        let ci = l.items.first { $0.id == "103" }!
        #expect(ci.kind == .checks && ci.webURL == nil && !ci.canHandToAgent)
        #expect(l.items.first { $0.id == "104" }!.kind == .release)
    }

    @Test func noGHAndErrors() {
        #expect(GitHubInbox.parse("@@nogh").noGH)
        #expect(GitHubInbox.parse("gh: Requires authentication (HTTP 401)").error?.contains("401") == true)
        #expect(GitHubInbox.parse("[]").items.isEmpty)
    }

    @Test func actionsOnlyForNumericIDs() {
        #expect(GitHubInbox.markDoneCommand("101")!.contains("api -X DELETE notifications/threads/101"))
        #expect(GitHubInbox.markReadCommand("101")!.contains("api -X PATCH notifications/threads/101"))
        #expect(GitHubInbox.markDoneCommand("1; rm -rf ~") == nil)
    }

    @Test func agentPrompt() {
        let l = GitHubInbox.parse(Self.sample)
        let p = GitHubInbox.agentPrompt(l.items.first { $0.id == "102" }!)!
        #expect(p.contains("gh issue view 77 -R acme/web --comments") && p.contains("wait for my OK"))
        #expect(GitHubInbox.agentPrompt(l.items.first { $0.id == "101" }!)!.contains("gh pr view 42"))
        #expect(GitHubInbox.agentPrompt(l.items.first { $0.id == "103" }!) == nil)
    }
}
