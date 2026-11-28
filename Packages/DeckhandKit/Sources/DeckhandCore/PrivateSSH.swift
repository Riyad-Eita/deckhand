import Foundation

/// SSH only through Tailscale: install and sign in on the server, prove the iPhone reaches it over the tailnet,
/// then close the public SSH port in a guarded step (it reopens by itself unless the app confirms over Tailscale).
public enum PrivateSSH {
    public struct Status: Equatable, Sendable {
        public var installed = false
        /// Tailscale's BackendState: Running, NeedsLogin, Stopped, Starting, NoState.
        public var state = ""
        public var authURL: String?
        /// The server's tailnet address (100.x.y.z).
        public var ipv4: String?
        /// MagicDNS name without the trailing dot, e.g. `web-1.tail1234.ts.net`.
        public var dnsName: String?
        public var running: Bool { state == "Running" && ipv4 != nil }
    }

    /// Runs without root: is it installed, and what does `tailscale status --json` say.
    public static let statusScript = """
    if command -v tailscale >/dev/null 2>&1; then echo @@installed; tailscale status --json 2>/dev/null; else echo @@missing; fi
    """

    public static func parseStatus(_ output: String) -> Status {
        var s = Status()
        s.installed = output.contains("@@installed")
        guard let start = output.firstIndex(of: "{"), let json = try? JSONValue.parse(String(output[start...])) else { return s }
        s.state = json["BackendState"]?.stringValue ?? ""
        s.authURL = json["AuthURL"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        let ips = json["Self"]?["TailscaleIPs"]?.arrayValue?.compactMap(\.stringValue) ?? json["TailscaleIPs"]?.arrayValue?.compactMap(\.stringValue) ?? []
        s.ipv4 = ips.first { $0.contains(".") }
        s.dnsName = json["Self"]?["DNSName"]?.stringValue.map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }.flatMap { $0.isEmpty ? nil : $0 }
        return s
    }

    /// As root: Tailscale's official installer, then the service.
    public static let installScript = """
    if ! command -v tailscale >/dev/null 2>&1; then
      if command -v curl >/dev/null 2>&1; then curl -fsSL https://tailscale.com/install.sh | sh
      else wget -qO- https://tailscale.com/install.sh | sh; fi
    fi
    systemctl enable --now tailscaled >/dev/null 2>&1 || true
    command -v tailscale >/dev/null 2>&1 && echo @@installed
    """

    /// As root: starts the sign-in in the background (it waits for the browser) and prints the login link.
    /// The server's DNS settings are left alone (`--accept-dns=false`).
    public static let loginScript = """
    L=/tmp/deckhand-tailscale-up.log
    pkill -f 'tailscale up' 2>/dev/null || true
    nohup tailscale up --accept-dns=false --timeout=900s >"$L" 2>&1 </dev/null &
    for i in $(seq 1 30); do
      u=$(grep -oE 'https://login\\.tailscale\\.com/[A-Za-z0-9/._-]+' "$L" | head -n1)
      [ -n "$u" ] && { echo "@@url $u"; exit 0; }
      tailscale status --json 2>/dev/null | grep -q '"BackendState": *"Running"' && { echo "@@running"; exit 0; }
      sleep 1
    done
    echo "@@nourl"; tail -n 5 "$L"
    """

    public enum LoginStart: Equatable, Sendable {
        case url(URL)
        case alreadyRunning
        case failed(String)
    }

    public static func parseLogin(_ output: String) -> LoginStart {
        for line in output.split(separator: "\n") {
            if line.hasPrefix("@@url "), let u = URL(string: String(line.dropFirst(6))) { return .url(u) }
            if line == "@@running" { return .alreadyRunning }
        }
        let tail = output.split(separator: "\n").filter { !$0.hasPrefix("@@") }.joined(separator: "\n")
        return .failed(tail.isEmpty ? String(localized: "Tailscale didn't show a sign-in link.") : tail)
    }

    /// Public SSH is closed when the firewall is on and no rule lets SSH in from anywhere (a rule on `tailscale0`
    /// doesn't count — `SSHPort.inspectScript` leaves those out).
    public static func publicClosed(_ i: SSHPort.Inspection) -> Bool {
        i.firewall != .none && i.firewallSSHRules.isEmpty
    }

    /// Why the public port can't be closed safely, or nil.
    public static func problem(_ i: SSHPort.Inspection) -> String? {
        if i.firewall == .none {
            return "Turn on the firewall first (Security → Firewall). Without it Deckhand can't close SSH to the internet and keep it open on Tailscale."
        }
        return nil
    }

    /// The guarded change: SSH is let in on `tailscale0` only, Tailscale's own port stays open for direct
    /// connections, and every rule that let SSH in from anywhere is removed. Rolls back by itself unless confirmed.
    public static func closePublic(inspection i: SSHPort.Inspection, guardSeconds: Int = SSHPort.guardSeconds) -> ConfigChange? {
        let ports = i.ports
        var apply: String
        var files: [String]
        var reload: String
        switch i.firewall {
        case .ufw:
            files = ["/etc/ufw/user.rules", "/etc/ufw/user6.rules"]
            apply = ports.map { "ufw allow in on tailscale0 to any port \($0) proto tcp comment 'SSH via Tailscale (Deckhand)'" }.joined(separator: "\n")
            apply += "\nufw allow 41641/udp comment 'Tailscale (Deckhand)'"
            for entry in i.firewallSSHRules {
                let parts = entry.split(separator: ":").map(String.init)
                let action = parts.count > 1 && parts[1] == "limit" ? "limit" : "allow"
                apply += "\nufw delete \(action) \(ShellQuote.quote(parts[0]))"
            }
            reload = "ufw reload >/dev/null"
        case .firewalld(let zone):
            let z = ShellQuote.quote(zone)
            files = ["/etc/firewalld/zones/\(zone).xml", "/etc/firewalld/zones/trusted.xml"]
            apply = "firewall-cmd --permanent --zone=trusted --add-interface=tailscale0"
            apply += "\nfirewall-cmd --permanent --zone=\(z) --add-port=41641/udp"
            apply += "\nfirewall-cmd --permanent --zone=\(z) --remove-service=ssh || true"
            for p in ports { apply += "\nfirewall-cmd --permanent --zone=\(z) --remove-port=\(p)/tcp || true" }
            reload = "firewall-cmd --reload >/dev/null"
        case .none:
            return nil
        }
        let verify = "tailscale status --json 2>/dev/null | grep -q '\"BackendState\": *\"Running\"'"
        return ConfigChange(title: "Close SSH to the internet (Tailscale only)", files: files, apply: apply,
                            validate: "true", reload: reload, verify: verify, guardSeconds: guardSeconds)
    }

    /// Lets SSH in from anywhere again (keeps the Tailscale rules).
    public static func reopenPublic(inspection i: SSHPort.Inspection) -> ConfigChange? {
        switch i.firewall {
        case .ufw:
            return ConfigChange(title: "Open SSH to the internet again", files: ["/etc/ufw/user.rules", "/etc/ufw/user6.rules"],
                                apply: i.ports.map { "ufw allow \($0)/tcp comment 'SSH (Deckhand)'" }.joined(separator: "\n"),
                                reload: "ufw reload >/dev/null")
        case .firewalld(let zone):
            return ConfigChange(title: "Open SSH to the internet again", files: ["/etc/firewalld/zones/\(zone).xml"],
                                apply: i.ports.map { "firewall-cmd --permanent --zone=\(ShellQuote.quote(zone)) --add-port=\($0)/tcp" }.joined(separator: "\n"),
                                reload: "firewall-cmd --reload >/dev/null")
        case .none:
            return nil
        }
    }
}

extension PrivateSSH {
    /// A ufw server with SSH open on port 22 — for previews and seeded UI tests.
    public static let demoInspection = SSHPort.Inspection(
        ports: [22], portFiles: [], socketActivated: false, socketGenerator: false, firewall: .ufw,
        firewallSSHRules: ["22/tcp:allow"], selinuxEnforcing: false, listening: [22], sshdFound: true)
}
