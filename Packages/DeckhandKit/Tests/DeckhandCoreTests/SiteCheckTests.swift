import Foundation
import Testing
@testable import DeckhandCore

@Suite struct SiteCheckTests {
    @Test func pagesAndResults() throws {
        #expect(SiteCheck.pages("https://a.example/ ftp://x https://a.example/login,https://a.example/ not-a-url") == ["https://a.example/", "https://a.example/login"])
        let out = "@@stamp 20261128-120000\n" + #"{"ok":false,"pages":[{"url":"https://a.example/","status":200,"errors":[],"changed":0.62},{"url":"https://a.example/x","status":200,"errors":[],"changed":0.03},{"url":"https://a.example/login","status":500,"errors":["TypeError"],"changed":null}]}"#
        let r = try #require(SiteCheck.parseLatest(out))
        #expect(r.stamp == "20261128-120000" && !r.ok)
        #expect(r.pages.map(\.problem) == [true, false, true])
        #expect(SiteCheck.parseLatest("") == nil)
        #expect(SiteCheck.acceptCommand("web", stamp: "2026; rm -rf /").contains("checks/2026-rf/") == false)
        #expect(SiteCheck.script.contains("0.25") && !SiteCheck.script.contains("LIMIT"))
        #expect(SiteCheck.runner.contains("PLAYWRIGHT_BROWSERS_PATH") && SiteCheck.runner.contains("NODE_PATH"))
    }

    @Test func deploysCarryTheCheck() {
        let a = Deploys.App(name: "web", repo: "https://example.com/web.git", checks: "https://a.example/ https://a.example/login")
        let save = Deploys.saveCommand(a, topic: "https://ntfy.sh/t", server: "6F9619FF-8B86-D011-B42D-00C04FC964FF")
        #expect(save.contains("sitecheck.js") && save.contains("sitecheck.sh"))
        #expect(Deploys.env(a, topic: "", server: "6F9619FF-8B86-D011-B42D-00C04FC964FF").contains("CHECKS='https://a.example/ https://a.example/login'"))
        #expect(Deploys.deployScript.contains(#"[ "$st" = live ] && [ -n "${CHECKS:-}" ]"#))
        let status = Deploys.parseStatus("@@app web\thttps://e/x.git\tmain\t5\t\t\t\n@@checks https://a.example/\n@@check 1795870000 20261128-120000 problem\n")
        #expect(status.first?.app.checks == "https://a.example/" && status.first?.lastCheck?.state == "problem")
    }
}
