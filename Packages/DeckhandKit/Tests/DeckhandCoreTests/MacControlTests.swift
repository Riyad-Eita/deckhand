import Foundation
import Testing
@testable import DeckhandCore

struct MacControlTests {
    /// Runs a command the way an SSH login on a Mac does (zsh) — or sh where zsh is missing.
    func run(_ command: String, stdin: String? = nil, env: [String: String]? = nil) throws -> String {
        let p = Process()
        if let env { p.environment = env }
        p.executableURL = URL(fileURLWithPath: FileManager.default.fileExists(atPath: "/bin/zsh") ? "/bin/zsh" : "/bin/sh")
        p.arguments = ["-c", command]
        let out = Pipe(), inp = Pipe()
        p.standardOutput = out; p.standardError = out; p.standardInput = inp
        try p.run()
        if let stdin { inp.fileHandleForWriting.write(Data(stdin.utf8)) }
        try inp.fileHandleForWriting.close()
        p.waitUntilExit()
        return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }

    /// The screenshot goes to ~/.deckhand with mode 600, never to the shared /tmp (a stand-in screencapture on PATH).
    @Test func screenshotIsPrivateToTheUser() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("mc-\(UUID().uuidString)")
        let bin = home.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let fake = bin.appendingPathComponent("screencapture")
        try "#!/bin/sh\nfor a; do last=$a; done\nprintf 'jpeg' > \"$last\"\n".write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        let env = ["HOME": home.path, "PATH": "\(bin.path):/usr/bin:/bin"]

        #expect(!MacControl.shotPath.hasPrefix("/"))
        #expect(MacControl.outcome(try run(MacControl.screenshotCommand, env: env)) == .ok)
        let shot = home.appendingPathComponent(MacControl.shotPath)
        #expect(try String(contentsOf: shot, encoding: .utf8) == "jpeg")
        let mode = try FileManager.default.attributesOfItem(atPath: shot.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        _ = try run(MacControl.removeShotCommand, env: env)
        #expect(!FileManager.default.fileExists(atPath: shot.path))

        // Without a picture (no Screen Recording permission) it reports the failure.
        try "#!/bin/sh\nexit 1\n".write(to: fake, atomically: true, encoding: .utf8)
        #expect(MacControl.outcome(try run(MacControl.screenshotCommand, env: env)) == .failed("screen"))
    }

    @Test func clipboardFolderIsPrivate() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("mc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        // An existing, open folder is closed again.
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".deckhand/clip"), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        #expect(MacControl.outcome(try run(MacControl.prepareClipboardCommand, env: ["HOME": home.path, "PATH": "/usr/bin:/bin"])) == .ok)
        let mode = try FileManager.default.attributesOfItem(atPath: home.appendingPathComponent(".deckhand/clip").path)[.posixPermissions] as? Int
        #expect(mode == 0o700)
        #expect(MacControl.clipboardFolder.hasPrefix("~/"))
    }

    @Test func checkedReportsSuccessAndFailure() throws {
        #expect(MacControl.outcome(try run(MacControl.checked("true", failure: "x"))) == .ok)
        #expect(MacControl.outcome(try run(MacControl.checked("false", failure: "shortcut"))) == .failed("shortcut"))
    }

    @Test func openTellsLinksFromApps() throws {
        #expect(MacControl.open("https://example.com")?.contains("open 'https://example.com'") == true)
        #expect(MacControl.open("Safari")?.contains("open -a 'Safari'") == true)
        #expect(MacControl.open("  ") == nil)
        // Names can't break out of the quotes.
        #expect(MacControl.open("x'; rm -rf ~; '")?.contains(#"'x'\''; rm -rf ~; '\'''"#) == true)
    }

    @Test func outcomesAndShortcutLists() {
        #expect(MacControl.outcome("something\n@@ok\n") == .ok)
        #expect(MacControl.outcome("@@err screen\n") == .failed("screen"))
        #expect(MacControl.outcome("") == .failed("error"))
        #expect(MacControl.shortcuts("Morning\n\nResize Image\n@@ok\n") == ["Morning", "Resize Image"])
    }

    @Test func keepAwakeIsBounded() {
        #expect(MacControl.keepAwake(hours: 99).contains("-t 86400"))
        #expect(MacControl.keepAwake(hours: 0).contains("-t 3600"))
    }
}
