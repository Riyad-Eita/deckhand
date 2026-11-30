import Foundation
import Testing
@testable import DeckhandCore

struct StatusPageTests {
    /// Builds a page from real uptime files with the real program: names and states only, notes escaped, no targets.
    @Test func buildsThePageWithoutTargets() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "sp-\(UUID().uuidString.prefix(6))").path
        let d = home + "/.deckhand/uptime"
        try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: home) }
        try "site\tShop <b>\thttps://internal.example.com/health\t1\t200\t\ndb\tDatabase\ttcp:10.0.0.5:5432\t1\t200\t\nhidden\tAdmin\thttps://admin.example.com\t1\t200\t\n"
            .write(toFile: d + "/checks.tsv", atomically: true, encoding: .utf8)
        let now = Int(Date().timeIntervalSince1970)
        try (0..<30).map { "\(now - $0 * 600) 200 80 1" }.joined(separator: "\n").appending("\n").write(toFile: d + "/site.log", atomically: true, encoding: .utf8)
        try ((1..<30).map { "\(now - $0 * 600) 200 0 1" } + ["\(now) 0 0 0"]).joined(separator: "\n").appending("\n").write(toFile: d + "/db.log", atomically: true, encoding: .utf8)

        let shell = LocalShell()
        func sh(_ cmd: String) async throws -> String { try await shell.run("HOME='\(home)' sh -c \(ShellQuote.quote(cmd))", timeout: .seconds(60)).stdout }
        let config = StatusPage.Config(title: "Acme <status>", checks: ["site", "db", "gone"])
        #expect(try await sh(StatusPage.saveCommand(config)).contains("@@ok"))
        let notes = [StatusPage.Note(title: "Database maintenance", body: "Restarting <postgres>.\nBack in 5 minutes.", state: .identified)]
        #expect(try await sh(StatusPage.saveNotesCommand(notes)).contains("@@ok"))

        let page = try String(contentsOfFile: d + "/page/public/index.html", encoding: .utf8)
        #expect(page.contains("<title>Acme &lt;status&gt;</title>"))
        #expect(page.contains("Shop &lt;b&gt;") && page.contains("Database"))
        #expect(!page.contains("Admin"), "checks not chosen stay off the page")
        #expect(!page.contains("internal.example.com") && !page.contains("10.0.0.5"), "no targets on a public page")
        #expect(page.contains("Partial outage"))
        #expect(page.contains("Restarting &lt;postgres&gt;.") && page.contains("Identified"))
        #expect(page.contains("100.00% uptime"))

        let status = StatusPage.parse(try await sh(StatusPage.statusCommand))
        #expect(status.config == config)
        #expect(status.notes.map(\.title) == ["Database maintenance"])
        #expect(status.builtAt != nil && !status.serving)

        // All up and the note resolved: the banner says so.
        try "\(now) 200 0 1\n".write(toFile: d + "/db.log", atomically: true, encoding: .utf8)
        var resolved = notes; resolved[0].state = .resolved
        _ = try await sh(StatusPage.saveNotesCommand(resolved))
        #expect(try String(contentsOfFile: d + "/page/public/index.html", encoding: .utf8).contains("All systems operational"))

        _ = try await sh(StatusPage.removeCommand)
        #expect(StatusPage.parse(try await sh(StatusPage.statusCommand)).config == nil)
    }

    @Test func servesOnAPortAndStops() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "sp-\(UUID().uuidString.prefix(6))").path
        let d = home + "/.deckhand/uptime"
        try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: home) }
        try "site\tShop\thttps://x.example.com\t1\t200\t\n".write(toFile: d + "/checks.tsv", atomically: true, encoding: .utf8)
        let shell = LocalShell(), port = freePort()
        func sh(_ cmd: String) async throws -> String { try await shell.run("HOME='\(home)' sh -c \(ShellQuote.quote(cmd))", timeout: .seconds(60)).stdout }
        _ = try await sh(StatusPage.saveCommand(.init(title: "Acme", checks: ["site"], port: port)))
        var body = ""
        for _ in 0..<50 {
            body = (try? await sh("curl -s --max-time 2 http://127.0.0.1:\(port)/")) ?? ""
            if body.contains("<h1>Acme</h1>") { break }
            try await Task.sleep(for: .milliseconds(200))
        }
        #expect(body.contains("<h1>Acme</h1>"))
        #expect(StatusPage.parse(try await sh(StatusPage.statusCommand)).serving)
        _ = try await sh(StatusPage.saveCommand(.init(title: "Acme", checks: ["site"], port: nil)))
        #expect(!StatusPage.parse(try await sh(StatusPage.statusCommand)).serving)
        _ = try await sh(StatusPage.removeCommand)
    }

    @Test func validation() {
        #expect(StatusPage.isValid(.init(title: "Acme", checks: ["a"])))
        #expect(StatusPage.isValid(.init(title: "Acme", checks: ["a"], folder: "/var/www/status", port: 8090)))
        #expect(!StatusPage.isValid(.init(title: "", checks: ["a"])))
        #expect(!StatusPage.isValid(.init(title: "Acme", checks: [])))
        #expect(!StatusPage.isValid(.init(title: "Acme", checks: ["a"], port: 80)))
        #expect(!StatusPage.isValid(.init(title: "Acme", checks: ["a"], folder: "www")))
        #expect(!StatusPage.isValid(.init(title: "Acme", checks: ["a"], folder: "/var/www/../../etc")))
    }
}
