import Foundation
import Testing
@testable import DeckhandCore

@Suite struct PrivateSSHTests {
    @Test func parsesStatus() {
        let running = PrivateSSH.parseStatus("""
        @@installed
        {"Version": "1.90.4", "BackendState": "Running", "AuthURL": "", "TailscaleIPs": ["100.101.102.103", "fd7a:115c:a1e0::1"],
         "Self": {"DNSName": "web-1.tail1234.ts.net.", "TailscaleIPs": ["100.101.102.103", "fd7a:115c:a1e0::1"]}}
        """)
        #expect(running.installed && running.running)
        #expect(running.ipv4 == "100.101.102.103" && running.dnsName == "web-1.tail1234.ts.net" && running.authURL == nil)

        let login = PrivateSSH.parseStatus(#"@@installed\#n{"BackendState": "NeedsLogin", "AuthURL": "https://login.tailscale.com/a/abc123", "Self": {"DNSName": ""}}"#)
        #expect(!login.running && login.authURL == "https://login.tailscale.com/a/abc123" && login.dnsName == nil)

        #expect(PrivateSSH.parseStatus("@@missing") == PrivateSSH.Status())
    }

    @Test func parsesLoginStart() {
        #expect(PrivateSSH.parseLogin("@@url https://login.tailscale.com/a/1f2e3d") == .url(URL(string: "https://login.tailscale.com/a/1f2e3d")!))
        #expect(PrivateSSH.parseLogin("@@running") == .alreadyRunning)
        #expect(PrivateSSH.parseLogin("@@nourl\nfailed to connect to local tailscaled") == .failed("failed to connect to local tailscaled"))
    }

    static let ufw = SSHPort.Inspection(ports: [22], portFiles: [], socketActivated: false, socketGenerator: false, firewall: .ufw,
                                        firewallSSHRules: ["22/tcp:allow", "OpenSSH:limit"], selinuxEnforcing: false, listening: [22], sshdFound: true)

    @Test func closingNeedsAFirewall() {
        var none = Self.ufw
        none.firewall = .none
        #expect(PrivateSSH.closePublic(inspection: none) == nil)
        #expect(PrivateSSH.problem(none) != nil)
        #expect(PrivateSSH.problem(Self.ufw) == nil)
        #expect(!PrivateSSH.publicClosed(Self.ufw))
        var closed = Self.ufw
        closed.firewallSSHRules = []
        #expect(PrivateSSH.publicClosed(closed))
    }

    /// Runs the ufw change with a stub `ufw` that logs its arguments: the Tailscale rule comes first, every public SSH
    /// rule is deleted, and the change is guarded.
    @Test func closePublicWithUFW() async throws {
        let change = try #require(PrivateSSH.closePublic(inspection: Self.ufw))
        #expect(change.guardSeconds == SSHPort.guardSeconds)
        #expect(change.verify.contains("Running"))
        let dir = FileManager.default.temporaryDirectory.appending(path: "ps-\(UUID().uuidString.prefix(6))").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        FileManager.default.createFile(atPath: dir + "/ufw", contents: Data("#!/bin/sh\necho \"$*\" >> \"\(dir)/log\"\n".utf8), attributes: [.posixPermissions: 0o755])
        let r = try await LocalShell().run("PATH='\(dir):/usr/bin:/bin' bash -e -c \(ShellQuote.quote(change.apply))", timeout: .seconds(10))
        #expect(r.exitCode == 0, "\(r.stderr)")
        let log = try String(contentsOfFile: dir + "/log", encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(log == [
            "allow in on tailscale0 to any port 22 proto tcp comment SSH via Tailscale (Deckhand)",
            "allow 41641/udp comment Tailscale (Deckhand)",
            "delete allow 22/tcp",
            "delete limit OpenSSH",
        ])
    }

    @Test func firewalldMovesTailscaleToTrusted() throws {
        var i = Self.ufw
        i.firewall = .firewalld(zone: "public")
        let change = try #require(PrivateSSH.closePublic(inspection: i))
        #expect(change.apply.hasPrefix("firewall-cmd --permanent --zone=trusted --add-interface=tailscale0"))
        #expect(change.apply.contains("--zone='public' --remove-service=ssh"))
        #expect(change.files.contains("/etc/firewalld/zones/trusted.xml"))
        #expect(PrivateSSH.reopenPublic(inspection: i)?.apply == "firewall-cmd --permanent --zone='public' --add-port=22/tcp")
    }
}
