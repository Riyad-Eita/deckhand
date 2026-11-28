import Foundation
import Testing
@testable import DeckhandCore

@Suite struct MergeConflictsTests {
    let file = """
    let a = 1
    <<<<<<< HEAD
    let timeout = 30
    ||||||| base
    let timeout = 10
    =======
    let timeout = 60
    let retries = 3
    >>>>>>> feature/retry
    print(a)
    <<<<<<< HEAD
    log("ours")
    =======
    log("theirs")
    >>>>>>> feature/retry

    """

    @Test func splitsAndResolves() throws {
        let segments = MergeConflicts.parse(file)
        let conflicts = MergeConflicts.conflicts(segments)
        #expect(conflicts.count == 2)
        #expect(conflicts[0].ours == "let timeout = 30\n" && conflicts[0].base == "let timeout = 10\n")
        #expect(conflicts[0].theirs == "let timeout = 60\nlet retries = 3\n")
        #expect(conflicts[0].oursLabel == "HEAD" && conflicts[0].theirsLabel == "feature/retry" && conflicts[1].base == nil)
        #expect(MergeConflicts.resolve(segments, choices: [0: .ours]) == nil)
        let resolved = try #require(MergeConflicts.resolve(segments, choices: [0: .theirs, 1: .both]))
        #expect(resolved == "let a = 1\nlet timeout = 60\nlet retries = 3\nprint(a)\nlog(\"ours\")\nlog(\"theirs\")\n")
        let custom = try #require(MergeConflicts.resolve(segments, choices: [0: .custom("let timeout = 45"), 1: .ours]))
        #expect(custom.contains("let timeout = 45\nprint(a)"))
        // No markers: the file is one piece; broken markers leave it alone.
        #expect(MergeConflicts.parse("plain\n") == [.text("plain\n")])
        #expect(MergeConflicts.parse("a\n<<<<<<< HEAD\nb\n") == [.text("a\n<<<<<<< HEAD\nb\n")])
        #expect(MergeConflicts.cleanProposal("```swift\nlet x = 1\n```") == "let x = 1\n")
        #expect(MergeConflicts.proposalPrompt(path: "a.swift", conflict: conflicts[0], before: "x", after: "y").contains("||||||| base"))
    }

    /// A real merge conflict in a throwaway repository: read, resolve, write, finish the merge.
    @Test func resolvesARealMerge() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "dh-merge-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let sh = LocalShell()
        func run(_ c: String) async throws -> String { try await sh.run(c, timeout: .seconds(30)).stdout }
        _ = try await run("""
        mkdir -p '\(dir)' && cd '\(dir)' && git init -q -b main && git config user.email t@example.com && git config user.name T \
        && printf 'a\\nx = 1\\nb\\n' > f.txt && git add f.txt && git commit -qm base \
        && git checkout -qb other && printf 'a\\nx = 2\\nb\\n' > f.txt && git commit -qam other \
        && git checkout -q main && printf 'a\\nx = 3\\nb\\n' > f.txt && git commit -qam main && (git merge -q other >/dev/null 2>&1; true)
        """)
        #expect(try await run(MergeConflicts.stateCommand(dir)).trimmingCharacters(in: .whitespacesAndNewlines) == "merge")
        let segments = MergeConflicts.parse(try await run(MergeConflicts.readCommand(dir, path: "f.txt")))
        #expect(MergeConflicts.conflicts(segments).count == 1)
        let text = try #require(MergeConflicts.resolve(segments, choices: [0: .theirs]))
        #expect(try await run(MergeConflicts.writeCommand(dir, path: "f.txt", text: text)).contains("@@ok"))
        #expect(try await run(try #require(MergeConflicts.finishCommand(dir, state: "merge"))).contains("@@ok"))
        #expect(try await run(MergeConflicts.stateCommand(dir)).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        #expect(try String(contentsOfFile: dir + "/f.txt", encoding: .utf8) == "a\nx = 2\nb\n")
        #expect(MergeConflicts.finishCommand(dir, state: "") == nil && MergeConflicts.abortCommand(dir, state: "x") == nil)
    }
}
