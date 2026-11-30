import Testing
@testable import DeckhandCore

struct SpokenTextTests {
    @Test func markdownBecomesPlainSentences() {
        let reply = """
        ## Disk is fine
        The **root** disk is at *61%*. See [the docs](https://example.com/docs) or https://example.com.
        - `nginx` is running
        - 2. backups ran at 03:00

        ```bash
        df -h /
        ```
        ```
        uptime
        ```
        | a | b |
        |---|---|
        ---
        > Nothing else needs you.
        """
        let spoken = SpokenText.from(reply, codeNote: "Code is on the screen.")
        #expect(spoken == """
        Disk is fine
        The root disk is at 61%. See the docs or
        nginx is running
        2. backups ran at 03:00
        Code is on the screen.
        Nothing else needs you.
        """.replacingOccurrences(of: "See the docs or\n", with: "See the docs or\n"))
    }

    @Test func longRepliesEndAtASentence() {
        let long = String(repeating: "This sentence is short. ", count: 100)
        let spoken = SpokenText.from(long, codeNote: "", limit: 200)
        #expect(spoken.count <= 200 && spoken.hasSuffix("."))
        let noStops = String(repeating: "word ", count: 100)
        #expect(SpokenText.from(noStops, codeNote: "", limit: 50).hasSuffix("…"))
    }

    @Test func voiceCommands() {
        #expect(VoiceCommand.parse("Allow") == .allow)
        #expect(VoiceCommand.parse("yes, go ahead") == .allow)
        #expect(VoiceCommand.parse("Ja") == .allow)
        #expect(VoiceCommand.parse("No.") == .deny)
        #expect(VoiceCommand.parse("ablehnen") == .deny)
        #expect(VoiceCommand.parse("Stop!") == .stop)
        #expect(VoiceCommand.parse("stopp") == .stop)
        #expect(VoiceCommand.parse("no stop") == .stop)   // stopping wins
        #expect(VoiceCommand.parse("") == nil)
        #expect(VoiceCommand.parse("please do not stop the nginx service right now") == nil)
        #expect(VoiceCommand.parse("restart it") == nil)
    }
}
