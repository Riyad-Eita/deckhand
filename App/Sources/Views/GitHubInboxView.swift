import DeckhandCore
import SwiftUI

/// GitHub notifications through the server's `gh`: grouped by repository; open, mark read or done, or hand an issue
/// or pull request to an agent.
struct GitHubInboxView: View {
    let server: Server
    @Environment(\.openURL) private var openURL
    @State private var listing: GitHubInbox.Listing?
    @State private var error: String?
    @State private var prompt: String?

    var body: some View {
        List {
            if let error { ProblemView(message: error, compact: true) }
            if let l = listing {
                if l.noGH || l.error != nil {
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Connect GitHub first").font(.headline)
                            Text("Notifications come from the GitHub CLI on this server. Sign in under Tools → Connect GitHub.")
                                .font(.subheadline).foregroundStyle(.secondary)
                            if let e = l.error { Text(e).font(Theme.monoSmall).foregroundStyle(.secondary).lineLimit(3) }
                        }
                    }
                } else if l.items.isEmpty {
                    Section { Label("All caught up.", systemImage: "checkmark.circle").foregroundStyle(.secondary) }
                } else {
                    ForEach(l.repos, id: \.self) { repo in
                        Section(repo) { ForEach(l.items.filter { $0.repo == repo }) { row($0) } }
                    }
                }
            } else if error == nil {
                HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
            }
        }
        .navigationTitle("GitHub inbox")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
        .investigate(on: server, prompt: $prompt)
    }

    private func icon(_ k: GitHubInbox.Kind) -> String {
        switch k {
        case .issue: "smallcircle.filled.circle"
        case .pullRequest: "arrow.triangle.pull"
        case .release: "tag"
        case .discussion: "bubble.left.and.bubble.right"
        case .checks: "checkmark.seal"
        case .other: "bell"
        }
    }

    private func reason(_ r: String) -> String {
        switch r {
        case "review_requested": String(localized: "Review requested")
        case "mention", "team_mention": String(localized: "Mentioned")
        case "assign": String(localized: "Assigned")
        case "author": String(localized: "Yours")
        case "comment": String(localized: "Comment")
        case "ci_activity": String(localized: "CI")
        case "state_change": String(localized: "State changed")
        default: String(localized: "Watching")
        }
    }

    private func row(_ i: GitHubInbox.Item) -> some View {
        Button { if let u = i.webURL { openURL(u); Task { await act(GitHubInbox.markReadCommand(i.id), i, remove: false) } } } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: icon(i.kind)).foregroundStyle(i.unread ? Theme.accent : .secondary).frame(width: 20).padding(.top, 2)
                VStack(alignment: .leading, spacing: 3) {
                    Text(i.title).font(i.unread ? .body.weight(.semibold) : .body).foregroundStyle(.primary).lineLimit(2)
                    HStack(spacing: 6) {
                        if let n = i.number { Text("#\(n)").font(Theme.monoSmall) }
                        Text(reason(i.reason))
                        if let u = i.updated { Text("· \(u, format: .relative(presentation: .named))") }
                    }
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("inbox.\(i.id)")
        .swipeActions(edge: .trailing) {
            Button { Task { await act(GitHubInbox.markDoneCommand(i.id), i, remove: true) } } label: { Label("Done", systemImage: "checkmark") }
                .tint(.green)
        }
        .swipeActions(edge: .leading) {
            if i.unread {
                Button { Task { await act(GitHubInbox.markReadCommand(i.id), i, remove: false) } } label: { Label("Read", systemImage: "envelope.open") }
                    .tint(.blue)
            }
        }
        .contextMenu {
            if let u = i.webURL { Button { openURL(u) } label: { Label("Open on GitHub", systemImage: "safari") } }
            if let p = GitHubInbox.agentPrompt(i) {
                Button { prompt = p } label: { Label("Hand to an agent", systemImage: "sparkles") }
            }
            Button { Task { await act(GitHubInbox.markDoneCommand(i.id), i, remove: true) } } label: { Label("Mark done", systemImage: "checkmark") }
        }
    }

    /// Runs a read/done action; the list changes at once and goes back if the server says no.
    private func act(_ cmd: String?, _ i: GitHubInbox.Item, remove: Bool) async {
        guard let cmd, var l = listing, let idx = l.items.firstIndex(where: { $0.id == i.id }) else { return }
        let before = l
        if remove { l.items.remove(at: idx) } else { l.items[idx].unread = false }
        withAnimation(.snappy) { listing = l }
        #if DEBUG
        if ProcessInfo.processInfo.environment["DECKHAND_SEED_GH_INBOX"] != nil { return }
        #endif
        do {
            let conn = try await Connections.shared.connection(for: server)
            guard try await conn.run(cmd, timeout: .seconds(20)).stdout.contains("@@ok") else { throw CLIError(String(localized: "GitHub didn't accept that.")) }
        } catch { listing = before; self.error = error.localizedDescription }
    }

    private func load() async {
        #if DEBUG
        if let seed = ProcessInfo.processInfo.environment["DECKHAND_SEED_GH_INBOX"] { listing = GitHubInbox.parse(seed); return }
        #endif
        do {
            let conn = try await Connections.shared.connection(for: server)
            listing = GitHubInbox.parse(try await conn.run(GitHubInbox.listCommand, timeout: .seconds(60)).stdout)
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
