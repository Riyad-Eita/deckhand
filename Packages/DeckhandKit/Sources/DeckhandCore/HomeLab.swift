import Foundation

/// Home lab systems reached through the SSH login Deckhand already has — no extra ports to open.
public enum HomeLab {}

// MARK: - Proxmox VE

/// A Proxmox VE host: its virtual machines and containers via `pvesh` on the host itself.
public enum Proxmox {
    public struct Guest: Sendable, Hashable, Identifiable {
        public enum Kind: String, Sendable { case qemu, lxc }
        public var kind: Kind
        public var vmid: Int
        public var name: String
        public var node: String
        public var running: Bool
        public var cpu: Double?          // share of the guest's cores in use
        public var memory: (used: Int64, total: Int64)?
        public var uptime: Int?
        public var id: String { "\(kind.rawValue)/\(vmid)" }

        public static func == (a: Guest, b: Guest) -> Bool { a.id == b.id && a.running == b.running && a.name == b.name }
        public func hash(into h: inout Hasher) { h.combine(id) }
    }

    public enum Action: String, Sendable, CaseIterable { case start, shutdown, reboot, stop }

    /// `pvesh` runs as root; a non-root login uses `sudo -n`.
    static let pvesh = #"P=pvesh; [ "$(id -u)" = 0 ] || P="sudo -n pvesh"; command -v pvesh >/dev/null 2>&1 || { echo '@@noproxmox'; exit 0; }"#

    public static let listCommand = pvesh + "; $P get /cluster/resources --type vm --output-format json 2>&1"

    public static func isProxmox(_ output: String) -> Bool { !output.contains("@@noproxmox") }

    public static func parse(_ output: String) -> [Guest] {
        guard let start = output.firstIndex(of: "["), let json = try? JSONValue.parse(Data(output[start...].utf8)) else { return [] }
        return (json.arrayValue ?? []).compactMap { g in
            guard let type = g["type"]?.stringValue.flatMap(Guest.Kind.init(rawValue:)), let vmid = g["vmid"]?.intValue,
                  g["template"]?.intValue != 1 else { return nil }
            let mem = g["mem"]?.doubleValue, max = g["maxmem"]?.doubleValue
            return Guest(kind: type, vmid: vmid, name: g["name"]?.stringValue ?? "\(vmid)", node: g["node"]?.stringValue ?? "",
                         running: g["status"]?.stringValue == "running", cpu: g["cpu"]?.doubleValue,
                         memory: mem.flatMap { m in max.map { (Int64(m), Int64($0)) } }, uptime: g["uptime"]?.intValue)
        }
        .sorted { $0.vmid < $1.vmid }
    }

    public static func actionCommand(_ action: Action, guest: Guest) -> String? {
        guard guest.node.range(of: "^[A-Za-z0-9.-]{1,63}$", options: .regularExpression) != nil else { return nil }
        return pvesh + "; $P create /nodes/\(guest.node)/\(guest.kind.rawValue)/\(guest.vmid)/status/\(action.rawValue) 2>&1; echo \"@@exit $?\""
    }
}

// MARK: - Home Assistant

/// Home Assistant's REST API, called from the server with the user's long-lived token. The token reaches curl
/// through a private file the script writes from stdin, never through a command line.
public enum HomeAssistant {
    public struct Entity: Sendable, Hashable, Identifiable {
        public var id: String
        public var name: String
        public var state: String
        public var domain: String { String(id.split(separator: ".").first ?? "") }
        /// Domains with an on/off toggle the app offers.
        public var toggles: Bool { ["light", "switch", "fan", "input_boolean", "automation"].contains(domain) }
        public var isOn: Bool { state == "on" }
    }

    public static func validURL(_ s: String) -> Bool {
        guard let u = URL(string: s), let scheme = u.scheme, ["http", "https"].contains(scheme), u.host != nil else { return false }
        return !s.contains("'") && !s.contains("\n")
    }

    /// Reads the token from the first stdin line, then calls `path` on Home Assistant.
    public static func requestCommand(base: String, path: String, body: String? = nil) -> String? {
        guard validURL(base), path.hasPrefix("/api/"), path.range(of: #"^[A-Za-z0-9/_.\-]+$"#, options: .regularExpression) != nil else { return nil }
        let url = base.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + path
        let data = body.map { " --data-binary " + ShellQuote.quote($0) } ?? ""
        return """
        umask 077; F=$(mktemp); trap 'rm -f "$F"' EXIT
        IFS= read -r T; printf 'header = "Authorization: Bearer %s"\\n' "$T" > "$F"; T=
        curl -sS --max-time 20 -w '\\n@@status %{http_code}\\n' --config "$F" -H 'Content-Type: application/json'\(data) \(ShellQuote.quote(url)) 2>&1
        """
    }

    public static func status(_ output: String) -> Int? {
        output.components(separatedBy: "\n").last { $0.hasPrefix("@@status ") }.flatMap { Int($0.dropFirst(9)) }
    }

    public static func body(_ output: String) -> String {
        output.components(separatedBy: "\n").filter { !$0.hasPrefix("@@status ") }.joined(separator: "\n")
    }

    public static func parseStates(_ output: String) -> [Entity] {
        let b = body(output)
        guard let start = b.firstIndex(of: "["), let json = try? JSONValue.parse(Data(b[start...].utf8)) else { return [] }
        let shown: Set<String> = ["light", "switch", "fan", "input_boolean", "automation", "sensor", "binary_sensor", "climate", "cover", "lock", "person"]
        return (json.arrayValue ?? []).compactMap { e in
            guard let id = e["entity_id"]?.stringValue, let state = e["state"]?.stringValue else { return nil }
            let entity = Entity(id: id, name: e["attributes"]?["friendly_name"]?.stringValue ?? id,
                                state: state + (e["attributes"]?["unit_of_measurement"]?.stringValue.map { " " + $0 } ?? ""))
            return shown.contains(entity.domain) ? entity : nil
        }
        .sorted { ($0.domain, $0.name) < ($1.domain, $1.name) }
    }

    /// `light.kitchen` → POST /api/services/light/toggle with its entity id.
    public static func toggle(_ e: Entity) -> (path: String, body: String) {
        ("/api/services/\(e.domain)/toggle", JSONValue.object(["entity_id": .string(e.id)]).jsonString())
    }

    public static func failure(_ output: String) -> String? {
        switch status(output) {
        case 200, 201: return nil
        case 401: return String(localized: "Home Assistant didn't accept the token.")
        case nil, 0: return String(localized: "Home Assistant can't be reached from the server at this address.")
        case let s?: return String(localized: "Home Assistant answered with status \(s).")
        }
    }
}

// MARK: - Synology

/// A Synology NAS over SSH: storage volumes, RAID state and packages, read with DSM's own tools.
public enum Synology {
    public struct Volume: Sendable, Hashable, Identifiable {
        public var path: String, size: String, used: String, percent: Int
        public var id: String { path }
    }
    public struct Array: Sendable, Hashable, Identifiable {
        public var name: String, level: String, healthy: Bool, detail: String
        public var id: String { name }
    }
    public struct Package: Sendable, Hashable, Identifiable {
        public var name: String, running: Bool
        public var id: String { name }
    }
    public struct Status: Sendable, Hashable {
        public var isSynology: Bool
        public var model: String?
        public var version: String?
        public var volumes: [Volume]
        public var arrays: [Array]
        public var packages: [Package]
    }

    public static let statusCommand = #"""
    if [ ! -f /etc/synoinfo.conf ]; then echo '@@nosynology'; exit 0; fi
    echo "@@model $(grep -m1 '^upnpmodelname=' /etc/synoinfo.conf | cut -d'"' -f2)"
    [ -f /etc.defaults/VERSION ] && . /etc.defaults/VERSION && echo "@@version DSM $productversion-$buildnumber"
    df -hP 2>/dev/null | awk '$6 ~ /^\/volume[0-9]+$/ {print "@@vol " $6 " " $2 " " $3 " " $5}'
    awk '/^md[0-9]+ :/ {name=$1; level=$4} /blocks/ && name {print "@@md " name " " level " " $NF; name=""}' /proc/mdstat 2>/dev/null
    if command -v synopkg >/dev/null 2>&1; then
      for p in $(synopkg list --name 2>/dev/null); do
        if synopkg is_onoff "$p" 2>/dev/null | grep -qi 'started\|is turned on'; then echo "@@pkg $p on"; else echo "@@pkg $p off"; fi
      done
    fi
    true
    """#

    public static func parse(_ output: String) -> Status {
        var s = Status(isSynology: !output.contains("@@nosynology"), model: nil, version: nil, volumes: [], arrays: [], packages: [])
        for line in output.split(separator: "\n").map(String.init) {
            let f = line.split(separator: " ").map(String.init)
            switch f.first {
            case "@@model": s.model = f.dropFirst().joined(separator: " ").nilIfEmpty
            case "@@version": s.version = f.dropFirst().joined(separator: " ").nilIfEmpty
            case "@@vol" where f.count >= 5:
                s.volumes.append(Volume(path: f[1], size: f[2], used: f[3], percent: Int(f[4].dropLast()) ?? 0))
            case "@@md" where f.count >= 4:
                // [UU] all members up; an underscore marks a missing or failed disk.
                let map = f[3]
                s.arrays.append(Array(name: f[1], level: f[2], healthy: !map.contains("_"), detail: map))
            case "@@pkg" where f.count >= 3:
                s.packages.append(Package(name: f[1], running: f[2] == "on"))
            default: break
            }
        }
        return s
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
