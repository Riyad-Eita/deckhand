import Foundation
import Testing
@testable import DeckhandCore

struct FourEyesTests {
    let policy = FourEyes.Policy(dangerous: true, patterns: ["docker compose down", "Migrate"], approvers: ["anna", "ben"], minutes: 30)

    @Test func whatNeedsASecondApproval() {
        #expect(policy.reason(command: "rm -rf /srv/data", danger: "Deletes files recursively") == "Deletes files recursively")
        #expect(policy.reason(command: "cd app && docker compose down", danger: nil) != nil)
        #expect(policy.reason(command: "npm run migrate", danger: nil) != nil, "case-insensitive")
        #expect(policy.reason(command: "ls -la", danger: nil) == nil)
        var patternsOnly = policy; patternsOnly.dangerous = false
        #expect(patternsOnly.reason(command: "rm -rf /tmp/x", danger: "Deletes files") == nil)

        #expect(policy.problem == nil)
        #expect(FourEyes.Policy(approvers: []).problem != nil)
        #expect(FourEyes.Policy(approvers: ["Not Valid"]).problem != nil)
        #expect(FourEyes.Policy(dangerous: false, patterns: [" "], approvers: ["anna"]).problem != nil)
        #expect(FourEyes.Policy(approvers: ["anna"], minutes: 1).problem != nil)
        #expect(FourEyes.setupChange(FourEyes.Policy(approvers: []), members: ["me"]) == nil)
        let change = FourEyes.setupChange(policy, members: ["me", "x; rm"])!
        #expect(change.apply.contains("for u in anna ben me; do"), "invalid names are dropped")
        #expect(change.apply.contains("chmod 3770 /var/lib/deckhand/approvals"))
    }

    @Test func onlyAnotherApproverCounts() {
        func out(_ decisions: [String], request: String = "me 1000", now: Int = 1200) -> String {
            (["@@request \(request)"] + decisions + ["@@now \(now)", "@@me me"]).joined(separator: "\n")
        }
        #expect(FourEyes.decision(out([]), policy: policy) == .waiting)
        #expect(FourEyes.decision(out([#"@@decision anna 1100 anna {"ok":true,"device":"Pixel 9"}"#]), policy: policy) == .approved(by: "anna", device: "Pixel 9"))
        #expect(FourEyes.decision(out([#"@@decision ben 1100 ben {"ok":false,"note":"not now"}"#]), policy: policy) == .denied(by: "ben", note: "not now"))
        // The requester's own file, a file named after someone else, and someone not on the list don't count.
        #expect(FourEyes.decision(out([#"@@decision me 1100 me {"ok":true}"#]), policy: policy) == .waiting)
        #expect(FourEyes.decision(out([#"@@decision me 1100 anna {"ok":true}"#]), policy: policy) == .waiting)
        #expect(FourEyes.decision(out([#"@@decision carl 1100 carl {"ok":true}"#]), policy: policy) == .waiting)
        #expect(FourEyes.decision(out([], now: 1000 + 31 * 60), policy: policy) == .expired)
        #expect(FourEyes.decision(out([], request: "anna 1000"), policy: policy) == .invalid, "not my request")
        #expect(FourEyes.decision("@@now 1\n@@me me", policy: policy) == .invalid)
    }

    /// One deny stops the action whatever order the files come in; a decision written after the request expired
    /// doesn't count.
    @Test func denyWinsAndLateDecisionsDontCount() {
        func out(_ decisions: [String], now: Int = 1200) -> String {
            (["@@request me 1000"] + decisions + ["@@now \(now)", "@@me me"]).joined(separator: "\n")
        }
        let approve = #"@@decision anna 1100 anna {"ok":true,"device":"Pixel 9"}"#
        let deny = #"@@decision ben 1150 ben {"ok":false,"note":"not now"}"#
        #expect(FourEyes.decision(out([approve, deny]), policy: policy) == .denied(by: "ben", note: "not now"))
        #expect(FourEyes.decision(out([deny, approve]), policy: policy) == .denied(by: "ben", note: "not now"))
        let late = #"@@decision anna 2900 anna {"ok":true,"device":"Pixel 9"}"#   // 31 minutes after the request
        #expect(FourEyes.decision(out([late], now: 2950), policy: policy) == .expired)
        #expect(FourEyes.decision(out([#"@@decision anna 2800 anna {"ok":true}"#], now: 2950), policy: policy) == .approved(by: "anna", device: ""),
                "written in time, read later")
        #expect(FourEyes.decision(out([#"@@decision anna x anna {"ok":true}"#]), policy: policy) == .waiting, "no time, no approval")
    }

    @Test func pendingAndLogParsing() {
        let out = """
        @@req 0123456789ab anna 2000 {"command":"systemctl stop nginx","device":"Pixel 9","folder":"~","reason":"Stops a service"}
        @@req aaaaaaaaaaaa me 2100 {"command":"rm -rf x","device":"iPhone","folder":"~","reason":"r"}
        @@req bbbbbbbbbbbb ben 100 {"command":"old","device":"","folder":"~","reason":"r"}
        @@req ../../etc/x ben 2100 {"command":"x"}
        @@req cccccccccccc ben 2200 {"command":"answered","device":"","folder":"~","reason":"r"}
        @@req dddddddddddd ben 2200 {"command":"forged answer","device":"","folder":"~","reason":"r"}
        @@answered cccccccccccc anna anna
        @@answered dddddddddddd ben anna
        @@now 2900
        @@me me
        """
        let list = FourEyes.parsePending(out, policy: policy)
        #expect(list.map(\.id) == ["dddddddddddd", "0123456789ab"], "own, expired, answered and bad ids are left out; a forged answer doesn't hide one")
        #expect(list[1].user == "anna" && list[1].command == "systemctl stop nginx" && list[1].device == "Pixel 9")

        let log = FourEyes.parseLog("""
        @@log me {"at":1000,"command":"systemctl stop nginx","device":"iPhone","event":"requested","id":"0123456789ab"}
        @@log anna {"at":1060,"device":"Pixel 9","event":"approved","id":"0123456789ab"}
        @@log me {"at":1070,"event":"ran","id":"0123456789ab"}
        garbage
        """)
        #expect(log.map(\.event) == ["ran", "approved", "requested"])
        #expect(log[1].user == "anna" && log[1].device == "Pixel 9")
    }

    /// The commands against a local folder (one account, so only the requester's side and the "own" guard).
    @Test func commandsRoundTrip() async throws {
        let store = NSTemporaryDirectory() + "fourEyes-" + UUID().uuidString.prefix(8)
        try FileManager.default.createDirectory(atPath: store, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: store) }
        let shell = LocalShell()
        func sh(_ c: String?) async throws -> String { try await shell.run(c!, timeout: .seconds(20)).stdout }
        let me = try await sh("id -un").trimmingCharacters(in: .whitespacesAndNewlines)
        let id = FourEyes.makeID()

        #expect(try await sh(FourEyes.requestCommand(id: id, command: "rm -rf '/srv/old'", reason: "Deletes files", device: "iPhone", where: "~", store: store)).contains("@@requested"))
        #expect(try await sh(FourEyes.requestCommand(id: id, command: "again", reason: "", device: "", where: "~", store: store)).contains("@@exists"))
        var p = policy; p.approvers = ["someone-else"]
        #expect(FourEyes.decision(try await sh(FourEyes.checkCommand(id: id, store: store)), policy: p) == .waiting)
        #expect(try await sh(FourEyes.decideCommand(id: id, approve: true, device: "iPhone", minutes: 30, store: store)).contains("@@own"), "no approving your own request")
        // A decision file written by the requester themself doesn't approve it.
        try #"{"ok":true}"#.write(toFile: "\(store)/a-\(id)-someone-else.json", atomically: true, encoding: .utf8)
        let check = try await sh(FourEyes.checkCommand(id: id, store: store))
        #expect(FourEyes.decision(check, policy: p) == .waiting)
        #expect(check.range(of: "@@decision \(me) [0-9]+ someone-else \\{", options: .regularExpression) != nil, "owner, time, named user")
        #expect(FourEyes.parsePending(try await sh(FourEyes.pendingCommand(store: store)), policy: p).isEmpty)

        _ = try await sh(FourEyes.ranCommand(id: id, ok: true, store: store))
        let log = FourEyes.parseLog(try await sh(FourEyes.logCommand(store: store)))
        #expect(log.map(\.event).sorted() == ["ran", "requested"])
        #expect(log.allSatisfy { $0.user == me && $0.request == id })
        #expect(log.first { $0.event == "requested" }?.command == "rm -rf '/srv/old'")
        #expect(FourEyes.requestCommand(id: "../x", command: "", reason: "", device: "", where: "") == nil)
        #expect(try await sh(FourEyes.requestCommand(id: FourEyes.makeID(), command: "x", reason: "", device: "", where: "~", store: store + "/missing")).contains("@@nostore"))
    }
}

@Suite struct FourEyesAgentTests {
    /// A command matching a four-eyes pattern asks even in full auto, with the reason shown as the warning.
    @Test func patternAsksEvenInFullAuto() async throws {
        let call = ToolCall(id: "t1", name: "run_command", input: ["command": "docker compose down"])
        let provider = ScriptedProvider([
            [.completed(Message(role: .assistant, blocks: [.toolUse(call)]), .toolUse, Usage())],
            [.completed(Message(role: .assistant, blocks: [.text("ok")]), .endTurn, Usage())],
        ])
        let policy = FourEyes.Policy(dangerous: false, patterns: ["compose down"], approvers: ["anna"])
        let asked = Locked<ApprovalRequest?>(nil)
        let agent = Agent(
            provider: provider, shell: LocalShell(), tools: ServerTools.all(workingDirectory: "/tmp"),
            policy: .auto, system: "s", fourEyesCheck: { policy.reason(for: $0) },
            approve: { req in asked.set(req); return .deny(reason: "anna didn't approve this step.") })
        var results: [ToolResult] = []
        for try await e in agent.run(history: [], userMessage: .user("x")) {
            if case .toolFinished(_, let r) = e { results.append(r) }
        }
        #expect(asked.value?.danger?.contains("compose down") == true)
        #expect(results.first?.isError == true && results.first?.content.contains("anna didn't approve") == true)
    }

    @Test func approvalsInTheActionLog() {
        let call = ToolCall(id: "t1", name: "run_command", input: ["command": "rm -rf /srv/old"])
        let messages = [Message(role: .assistant, blocks: [.toolUse(call)]),
                        Message(role: .user, blocks: [.toolResult(ToolResult(toolUseID: "t1", content: "", isError: false))])]
        let approvals = FourEyes.decodeApprovals(FourEyes.encodeApprovals(["t1": ["me · iPhone", "anna · Pixel 9"]]))
        let entries = ActionLog.entries(messages, approvals: approvals)
        #expect(entries.first?.approvals == ["me · iPhone", "anna · Pixel 9"])
        #expect(ActionLog.markdown(title: "t", server: "s", folder: "~", engine: "e", entries: entries).contains("Approved by: me · iPhone, anna · Pixel 9"))
        #expect(ActionLog.entries(messages).first?.approvals == [])
        #expect(FourEyes.describe(ToolCall(id: "x", name: "write_file", input: ["path": "/etc/ssh/sshd_config"])) == "write_file /etc/ssh/sshd_config")
    }
}
