import DeckhandCore
import DeckhandSSH
import SwiftUI

/// One conflicted file: each conflict with both sides, a choice per conflict (yours, theirs, both, or a proposal from
/// the model), then the resolved file is saved and marked resolved.
struct MergeConflictView: View {
    let server: Server
    let repo: String
    let path: String
    let saved: () -> Void
    @State private var segments: [MergeConflicts.Segment]?
    @State private var choices: [Int: MergeConflicts.Choice] = [:]
    @State private var proposing: Int?
    @State private var proposals: [Int: String] = [:]
    @State private var error: String?
    @State private var busy = false
    @Environment(\.dismiss) private var dismiss

    private var conflicts: [MergeConflicts.Conflict] { segments.map(MergeConflicts.conflicts) ?? [] }

    var body: some View {
        List {
            if let error { ProblemView(message: error, compact: true) }
            if segments != nil {
                if conflicts.isEmpty {
                    Section { Label("No conflict markers left in this file.", systemImage: "checkmark.circle").foregroundStyle(.secondary) }
                }
                ForEach(Array(conflicts.enumerated()), id: \.offset) { i, c in
                    Section {
                        side(String(localized: "Yours · \(c.oursLabel)"), c.ours, chosen: choices[i] == .ours || choices[i] == .both, tint: .blue) { choices[i] = .ours }
                        side(String(localized: "Theirs · \(c.theirsLabel)"), c.theirs, chosen: choices[i] == .theirs || choices[i] == .both, tint: .purple) { choices[i] = .theirs }
                        HStack {
                            Button("Both") { choices[i] = .both }
                                .buttonStyle(.bordered).tint(choices[i] == .both ? Theme.accent : .secondary)
                            Spacer()
                            Button { Task { await propose(i) } } label: {
                                if proposing == i { ProgressView().controlSize(.small) } else { Label("Suggest", systemImage: "sparkles") }
                            }
                            .buttonStyle(.bordered)
                            .disabled(proposing != nil || !QuickAI.isAvailable)
                            .accessibilityIdentifier("conflict.suggest.\(i)")
                        }
                        if let p = proposals[i] {
                            if case .custom = choices[i] { side(String(localized: "Suggested"), p, chosen: true, tint: .green) { choices[i] = .custom(p) } }
                            else { side(String(localized: "Suggested"), p, chosen: false, tint: .green) { choices[i] = .custom(p) } }
                        }
                    } header: {
                        Text("Conflict \(i + 1) of \(conflicts.count)")
                    } footer: {
                        if let b = c.base, !b.isEmpty { Text("Before both changes: \(b.trimmingCharacters(in: .newlines))").font(Theme.monoSmall).lineLimit(3) }
                    }
                }
            } else if error == nil {
                HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
            }
        }
        .navigationTitle((path as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            if !conflicts.isEmpty {
                Button { Task { await save() } } label: {
                    Text(choices.count == conflicts.count ? String(localized: "Save and mark resolved") : String(localized: "Choose for \(conflicts.count - choices.count) more"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(choices.count != conflicts.count || busy)
                .padding()
                .background(.bar)
                .accessibilityIdentifier("conflict.save")
            }
        }
        .task { await load() }
    }

    private func side(_ title: String, _ text: String, chosen: Bool, tint: Color, pick: @escaping () -> Void) -> some View {
        Button(action: pick) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(title).font(.caption.weight(.semibold)).foregroundStyle(tint)
                    Spacer()
                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle").foregroundStyle(chosen ? Theme.accent : .secondary)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(text.isEmpty ? String(localized: "(nothing)") : text.trimmingCharacters(in: .newlines))
                        .font(Theme.monoSmall).foregroundStyle(.primary).fixedSize()
                }
            }
            .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
        .listRowBackground(chosen ? tint.opacity(0.10) : nil)
    }

    private func shell(_ cmd: String) async throws -> String {
        try await Connections.shared.connection(for: server).run(cmd, timeout: .seconds(30)).stdout
    }

    private func load() async {
        #if DEBUG
        if let seed = ProcessInfo.processInfo.environment["DECKHAND_SEED_CONFLICT"] { segments = MergeConflicts.parse(seed.replacingOccurrences(of: "|", with: "\n")); return }
        #endif
        do { segments = MergeConflicts.parse(try await shell(MergeConflicts.readCommand(repo, path: path))) } catch { self.error = error.localizedDescription }
    }

    private func propose(_ i: Int) async {
        guard let segments else { return }
        proposing = i; defer { proposing = nil }
        // The text right before and after this conflict, for context.
        var n = -1, before = "", after = ""
        for (k, s) in segments.enumerated() {
            if case .conflict = s { n += 1; if n == i {
                if k > 0, case .text(let t) = segments[k - 1] { before = t }
                if k + 1 < segments.count, case .text(let t) = segments[k + 1] { after = t }
            } }
        }
        do {
            let prompt = MergeConflicts.proposalPrompt(path: path, conflict: conflicts[i], before: before, after: after)
            if let r = try await QuickAI.run(MergeConflicts.proposalInstructions, prompt) {
                let p = MergeConflicts.cleanProposal(r.text)
                proposals[i] = p
                choices[i] = .custom(p)
            }
        } catch { self.error = error.localizedDescription }
    }

    private func save() async {
        guard let segments, let text = MergeConflicts.resolve(segments, choices: choices) else { return }
        busy = true; defer { busy = false }
        do {
            let out = try await shell(MergeConflicts.writeCommand(repo, path: path, text: text))
            if out.contains("@@ok") { saved(); dismiss() } else { error = out }
        } catch { self.error = error.localizedDescription }
    }
}
