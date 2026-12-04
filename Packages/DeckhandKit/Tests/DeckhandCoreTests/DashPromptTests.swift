import Testing
@testable import DeckhandCore

/// A prompt that starts with "-" (a pasted bullet list) must not be read as a CLI option (#448).
struct DashPromptTests {
    @Test(arguments: ServerCLI.allCases)
    func leadingDashStaysThePrompt(cli: ServerCLI) {
        let cmd = ServerCLIRun.command(cli, prompt: "- fix the login\n- add a test", workingDirectory: "~", sessionID: nil, access: .edit)
        #expect(cmd.contains("' - fix the login\n- add a test'"), "\(cli): \(cmd)" as Comment)
        #expect(!cmd.contains("'- fix the login"), "\(cli): \(cmd)" as Comment)
    }

    @Test func otherPromptsAreUnchanged() {
        let cmd = ServerCLIRun.command(.codex, prompt: "fix -v flag", workingDirectory: "~", sessionID: nil, access: .edit)
        #expect(cmd.contains(" 'fix -v flag' < /dev/null"), Comment(rawValue: cmd))
    }
}
