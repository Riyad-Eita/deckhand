import Foundation
import Testing
@testable import DeckhandCore

struct PlatformLoginsTests {
    private func home() throws -> String {
        let h = FileManager.default.temporaryDirectory.appending(path: "pl-\(UUID().uuidString.prefix(6))").path
        try FileManager.default.createDirectory(atPath: h, withIntermediateDirectories: true)
        return h
    }

    private func run(_ cmd: String, home: String, token: String) async throws -> String {
        let shell = LocalShell()
        return try await shell.run("printf '%s\\n' \(ShellQuote.quote(token)) | HOME='\(home)' GIT_CONFIG_NOSYSTEM=1 sh -c \(ShellQuote.quote(cmd))", timeout: .seconds(30)).stdout
    }

    /// GitLab in a throwaway HOME: git asks the helper and gets the token; the token file is private; removal undoes it.
    @Test func gitlabCredentialHelper() async throws {
        let h = try home()
        defer { try? FileManager.default.removeItem(atPath: h) }
        let token = "glpat-abcdefghijklmnop1234"
        let cmd = PlatformLogins.saveCommand(.gitlab)!
        #expect(!cmd.contains(token))
        #expect(try await run(cmd, home: h, token: token).contains("@@ok"))
        let shell = LocalShell()
        let fill = try await shell.run("printf 'protocol=https\\nhost=gitlab.com\\n\\n' | HOME='\(h)' GIT_CONFIG_NOSYSTEM=1 git credential fill", timeout: .seconds(20)).stdout
        #expect(fill.contains("username=oauth2") && fill.contains("password=\(token)"))
        let mode = try FileManager.default.attributesOfItem(atPath: h + "/.config/deckhand/gitlab-token")[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(PlatformLogins.parseStatus(try await run(PlatformLogins.statusCommand, home: h, token: "")) == [.gitlab])
        _ = try await run(PlatformLogins.removeCommand(.gitlab), home: h, token: "")
        #expect(PlatformLogins.parseStatus(try await run(PlatformLogins.statusCommand, home: h, token: "")).isEmpty)
    }

    /// Vercel and Cloudflare: one private env file, loaded by login shells; replacing a token keeps one line.
    @Test func envTokens() async throws {
        let h = try home()
        defer { try? FileManager.default.removeItem(atPath: h) }
        _ = try await run(PlatformLogins.saveCommand(.vercel)!, home: h, token: "vercel_token_0123456789")
        _ = try await run(PlatformLogins.saveCommand(.vercel)!, home: h, token: "vercel_token_new_9876543210")
        _ = try await run(PlatformLogins.saveCommand(.cloudflare)!, home: h, token: "cf-token-0123456789abcdef")
        let env = try String(contentsOfFile: h + "/.config/deckhand/platforms.env", encoding: .utf8)
        #expect(env == "export VERCEL_TOKEN=vercel_token_new_9876543210\nexport CLOUDFLARE_API_TOKEN=cf-token-0123456789abcdef\n")
        let profile = try String(contentsOfFile: h + "/.profile", encoding: .utf8)
        #expect(profile.components(separatedBy: "\n").filter { $0.contains("platforms.env") }.count == 1)   // added once
        let shell = LocalShell()
        let seen = try await shell.run("HOME='\(h)' sh -c '. \"$HOME/.profile\"; echo $VERCEL_TOKEN'", timeout: .seconds(10)).stdout
        #expect(seen == "vercel_token_new_9876543210\n")
        #expect(PlatformLogins.parseStatus(try await run(PlatformLogins.statusCommand, home: h, token: "")) == [.vercel, .cloudflare])
        _ = try await run(PlatformLogins.removeCommand(.vercel), home: h, token: "")
        #expect(try String(contentsOfFile: h + "/.config/deckhand/platforms.env", encoding: .utf8) == "export CLOUDFLARE_API_TOKEN=cf-token-0123456789abcdef\n")
    }

    @Test func checksAndValidation() {
        #expect(PlatformLogins.validToken("glpat-abcdefghijklmnop1234") && !PlatformLogins.validToken("abc def") && !PlatformLogins.validToken("x'; rm -rf ~"))
        #expect(PlatformLogins.saveCommand(.dockerHub, user: "me; reboot") == nil)
        #expect(PlatformLogins.saveCommand(.dockerHub, user: "acme")?.contains("--username acme --password-stdin") == true)
        let r = PlatformLogins.checkRequest(.gitlab, token: "t")
        #expect(r.value(forHTTPHeaderField: "PRIVATE-TOKEN") == "t" && r.url?.host == "gitlab.com")
        #expect(PlatformLogins.checkAnswer(.gitlab, status: 200, data: Data(#"{"username":"ann"}"#.utf8)) == "ann")
        #expect(PlatformLogins.checkAnswer(.cloudflare, status: 200, data: Data(#"{"result":{"status":"active"}}"#.utf8)) == "")
        #expect(PlatformLogins.checkAnswer(.vercel, status: 401, data: Data("{}".utf8)) == nil)
    }
}
