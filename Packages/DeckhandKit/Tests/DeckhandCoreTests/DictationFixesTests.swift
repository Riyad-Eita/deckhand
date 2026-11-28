import Testing
@testable import DeckhandCore

@Suite struct DictationFixesTests {
    @Test func serverWordsAreFixed() {
        // What Apple's recognizer really wrote for "Restart nginx on the web server …".
        #expect(DictationFixes.apply("Restarting ginks on the web server and show me the last 50 log lines.")
                == "Restarting nginx on the web server and show me the last 50 log lines.")
        #expect(DictationFixes.apply("check engine x and system control status") == "check nginx and systemctl status")
        #expect(DictationFixes.apply("Pseudo apt upgrade") == "sudo apt upgrade")
        #expect(DictationFixes.apply("a pseudo random name") == "a pseudo random name")
        #expect(DictationFixes.apply("open the T mux session and journal ctl") == "open the tmux session and journalctl")
        #expect(DictationFixes.apply("jinxed") == "jinxed")
    }
}
