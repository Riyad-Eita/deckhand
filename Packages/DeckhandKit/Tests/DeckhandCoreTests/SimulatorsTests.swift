import Foundation
import Testing
@testable import DeckhandCore

struct SimulatorsTests {
    @Test func parsesAndSorts() {
        let out = """
        {"devices":{
         "com.apple.CoreSimulator.SimRuntime.iOS-26-4":[{"udid":"11111111-1111-1111-1111-111111111111","name":"iPhone 17","state":"Shutdown","isAvailable":true}],
         "com.apple.CoreSimulator.SimRuntime.iOS-27-2":[
           {"udid":"22222222-2222-2222-2222-222222222222","name":"iPad Pro 13-inch (M5)","state":"Shutdown","isAvailable":true},
           {"udid":"33333333-3333-3333-3333-333333333333","name":"iPhone 18 Pro","state":"Shutdown","isAvailable":true},
           {"udid":"44444444-4444-4444-4444-444444444444","name":"iPhone 18","state":"Booted","isAvailable":true},
           {"udid":"55555555-5555-5555-5555-555555555555","name":"Broken","state":"Shutdown","isAvailable":false}],
         "com.apple.CoreSimulator.SimRuntime.watchOS-12-0":[]}}
        """
        let d = Simulators.parse(out)
        #expect(d.map(\.name) == ["iPhone 18", "iPhone 18 Pro", "iPad Pro 13-inch (M5)", "iPhone 17"])
        #expect(d[0].booted && d[0].runtime == "iOS 27.2" && d[3].runtime == "iOS 26.4")
    }

    @Test func commandsRefuseOddIDs() {
        #expect(Simulators.screenshotCommand("x; rm -rf ~") == nil)
        #expect(Simulators.bootCommand("44444444-4444-4444-4444-444444444444")?.contains("simctl boot 44444444") == true)
        #expect(Simulators.parseScreenshot("noise\n@@png\naGVsbG8=\n@@end\n") == Data("hello".utf8))
        #expect(Simulators.parseScreenshot("@@failed\n") == nil)
    }

    /// On a Mac with a booted simulator: the real list and a real screenshot (skipped elsewhere).
    @Test func realSimulator() async throws {
        let shell = LocalShell()
        let list = try await shell.run(Simulators.listCommand, timeout: .seconds(60))
        let devices = Simulators.parse(list.stdout)
        guard let booted = devices.first(where: \.booted) else { return }
        let count = "ls \"${TMPDIR:-/tmp}\" | grep -c '^deckhand-shot' || true"
        let before = try await shell.run(count, timeout: .seconds(10)).stdout
        let shot = try await shell.run(Simulators.screenshotCommand(booted.udid)!, timeout: .seconds(60))
        #expect(try await shell.run(count, timeout: .seconds(10)).stdout == before, "the temporary file stayed")
        let png = try #require(Simulators.parseScreenshot(shot.stdout), "\(shot.stdout.prefix(300)) \(shot.stderr.prefix(300))")
        #expect(png.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]))
    }
}
