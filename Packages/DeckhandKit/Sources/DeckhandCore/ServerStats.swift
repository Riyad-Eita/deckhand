import Foundation

/// A snapshot of a Linux server's (or a Mac's) health, gathered with one command (no agent needed on the server).
public struct ServerStats: Sendable, Hashable {
    public struct Disk: Sendable, Hashable, Identifiable {
        public var mount: String
        public var totalKB: Int64
        public var usedKB: Int64
        public var availableKB: Int64
        public var id: String { mount }
        /// Like `df`: space reserved for root doesn't count as available to users.
        public var usedFraction: Double {
            usedKB + availableKB > 0 ? Double(usedKB) / Double(usedKB + availableKB) : 0
        }
    }

    /// 0…1 over the sampling window.
    public var cpu: Double
    public var cores: Int
    public var load: (Double, Double, Double)
    public var memTotalKB: Int64
    public var memAvailableKB: Int64
    public var swapTotalKB: Int64
    public var swapFreeKB: Int64
    public var uptime: TimeInterval
    public var disks: [Disk]
    /// The probe ran on macOS (a Mac with Remote Login).
    public var isMac = false

    public var memUsedFraction: Double {
        memTotalKB > 0 ? Double(memTotalKB - memAvailableKB) / Double(memTotalKB) : 0
    }

    public enum Warning: Sendable, Hashable {
        case diskFull(mount: String, percent: Int)
        case memoryLow
        case loadHigh(cores: Int)
    }

    /// Things worth flagging, most important first.
    public var warningList: [Warning] {
        var w: [Warning] = []
        for d in disks where d.usedFraction >= 0.85 {
            w.append(.diskFull(mount: d.mount, percent: Int((d.usedFraction * 100).rounded(.up))))
        }
        if memUsedFraction >= 0.9 { w.append(.memoryLow) }
        if cores > 0 && load.0 > Double(cores) * 1.5 { w.append(.loadHigh(cores: cores)) }
        return w
    }

    /// English text of the warnings (used for agent prompts).
    public var warnings: [String] {
        warningList.map {
            switch $0 {
            case .diskFull(let m, let p): "\(m) is \(p) % full"
            case .memoryLow: "Memory is almost exhausted"
            case .loadHigh(let c): "Load is high for \(c) cores"
            }
        }
    }

    public static func == (a: ServerStats, b: ServerStats) -> Bool {
        a.cpu == b.cpu && a.cores == b.cores && a.load == b.load && a.memTotalKB == b.memTotalKB
            && a.memAvailableKB == b.memAvailableKB && a.uptime == b.uptime && a.disks == b.disks
    }

    public func hash(into h: inout Hasher) {
        h.combine(cpu); h.combine(memAvailableKB); h.combine(uptime); h.combine(disks)
    }

    /// Two /proc/stat samples half a second apart, memory, load, uptime, cores and real filesystems. On a Mac (no /proc)
    /// the same sections come from `top`, `vm_stat` and `sysctl`, with CPU as a percentage (`@@cpupct`) and the start
    /// volume's used space counted for the whole APFS container, as Finder shows it.
    public static let probeCommand = """
    if [ "$(uname -s)" = Darwin ]; then
    echo '@@darwin'
    echo '@@cpupct'; top -l 2 -n 0 -s 1 2>/dev/null | awk '/^CPU usage/ { u = $3; s = $5 } END { sub("%", "", u); sub("%", "", s); print u + s }'
    echo '@@mem'; vm_stat | awk -v ps="$(sysctl -n hw.pagesize)" -v t="$(sysctl -n hw.memsize)" \\
      '/^Pages (free|inactive|speculative|purgeable):/ { a += $NF } END { printf "MemTotal: %d kB\\nMemAvailable: %d kB\\n", t / 1024, a * ps / 1024 }'
    sysctl -n vm.swapusage | awk '{ t = $3; f = $9; sub("M", "", t); sub("M", "", f); printf "SwapTotal: %d kB\\nSwapFree: %d kB\\n", t * 1024, f * 1024 }'
    echo '@@load'; sysctl -n vm.loadavg | tr -d '{}'
    echo '@@uptime'; echo $(( $(date +%s) - $(sysctl -n kern.boottime | sed 's/^{ sec = \\([0-9]*\\).*/\\1/') ))
    echo '@@cores'; sysctl -n hw.ncpu
    echo '@@df'; df -P -k / /Volumes/* 2>/dev/null | awk 'NR == 1 || (!seen[$1]++ && $2 > 0) { if ($6 == "/") $3 = $2 - $4; print }'
    else
    echo '@@cpu1'; head -1 /proc/stat; sleep 0.5; echo '@@cpu2'; head -1 /proc/stat
    echo '@@mem'; grep -E '^(MemTotal|MemAvailable|SwapTotal|SwapFree):' /proc/meminfo
    echo '@@load'; cat /proc/loadavg
    echo '@@uptime'; cut -d' ' -f1 /proc/uptime
    echo '@@cores'; nproc 2>/dev/null || grep -c ^processor /proc/cpuinfo
    echo '@@df'; df -P -k -x tmpfs -x devtmpfs -x overlay -x squashfs -x efivarfs 2>/dev/null
    fi
    """

    public static func parse(_ output: String) -> ServerStats? {
        var sections: [String: [String]] = [:]
        var current = ""
        for raw in output.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("@@") { current = String(line.dropFirst(2)); sections[current, default: []] += []; continue }
            sections[current, default: []].append(line)
        }
        func cpuTimes(_ key: String) -> (busy: Double, total: Double)? {
            guard let line = sections[key]?.first, line.hasPrefix("cpu") else { return nil }
            let v = line.split(separator: " ").dropFirst().compactMap { Double($0) }
            guard v.count >= 4 else { return nil }
            let idle = v[3] + (v.count > 4 ? v[4] : 0)
            let total = v.reduce(0, +)
            return (total - idle, total)
        }
        let cpu: Double
        if let a = cpuTimes("cpu1"), let b = cpuTimes("cpu2") {
            let dt = b.total - a.total
            cpu = dt > 0 ? max(0, min(1, (b.busy - a.busy) / dt)) : 0
        } else if let line = sections["cpupct"]?.first, let pct = Double(line) {
            cpu = max(0, min(1, pct / 100))
        } else { return nil }

        var mem: [String: Int64] = [:]
        for line in sections["mem"] ?? [] {
            let parts = line.split(whereSeparator: { $0 == ":" || $0 == " " })
            if parts.count >= 2, let v = Int64(parts[1]) { mem[String(parts[0])] = v }
        }
        let loads = (sections["load"]?.first ?? "").split(separator: " ").prefix(3).compactMap { Double($0) }
        let uptime = Double(sections["uptime"]?.first ?? "") ?? 0
        let cores = Int(sections["cores"]?.first ?? "") ?? 0

        var disks: [Disk] = []
        for line in (sections["df"] ?? []).dropFirst() {
            let p = line.split(separator: " ", omittingEmptySubsequences: true)
            guard p.count >= 6, let total = Int64(p[1]), let used = Int64(p[2]), let avail = Int64(p[3]), total > 0 else { continue }
            let mount = p[5...].joined(separator: " ")
            if mount.hasPrefix("/boot") || mount.hasPrefix("/snap") { continue }
            // Files Docker binds into a container (/etc/hosts, …) show up as "disks" of the host — skip them.
            if ["/etc/hosts", "/etc/hostname", "/etc/resolv.conf"].contains(mount) { continue }
            disks.append(Disk(mount: mount, totalKB: total, usedKB: used, availableKB: avail))
        }

        return ServerStats(
            cpu: cpu, cores: cores,
            load: (loads.count > 0 ? loads[0] : 0, loads.count > 1 ? loads[1] : 0, loads.count > 2 ? loads[2] : 0),
            memTotalKB: mem["MemTotal"] ?? 0, memAvailableKB: mem["MemAvailable"] ?? 0,
            swapTotalKB: mem["SwapTotal"] ?? 0, swapFreeKB: mem["SwapFree"] ?? 0,
            uptime: uptime, disks: disks, isMac: sections["darwin"] != nil)
    }
}

public enum ByteFormat {
    public static func kb(_ kb: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: kb * 1024, countStyle: .binary)
    }

    public static func duration(_ seconds: TimeInterval) -> String {
        let d = Int(seconds) / 86400, h = Int(seconds) % 86400 / 3600, m = Int(seconds) % 3600 / 60
        return d > 0 ? "\(d)d \(h)h" : h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }
}
