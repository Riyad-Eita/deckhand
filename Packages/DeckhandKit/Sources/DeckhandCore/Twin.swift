import Foundation

/// Rehearse a risky change on a disposable twin of a Docker service: the container is cloned — same image,
/// environment and command, with copies of its named volumes — into an isolated network on the same server. The
/// change runs on the twin, health checks look at it, and only a change that worked is applied to the real service.
/// The twin and its copied data are removed afterwards.
public enum Twin {
    public struct Container: Sendable, Hashable, Identifiable {
        public var name: String
        public var image: String
        public var status: String
        /// The compose service, when it belongs to one.
        public var service: String?
        public var id: String { name }
    }

    public struct Check: Sendable, Hashable {
        /// Port inside the container and path for an HTTP check; nil: only "still running, not restarting".
        public var port: Int?
        public var path: String
        public init(port: Int? = nil, path: String = "/") { self.port = port; self.path = path }
    }

    public struct Result: Sendable, Hashable {
        public var created: Bool
        public var changeExit: Int?
        public var changeOutput: String
        public var running: Bool
        public var restarts: Int
        public var http: Int?
        public var cpu: String?
        public var memory: String?
        public var copiedVolumes: [String]
        public var error: String?

        public init() {
            created = false; changeExit = nil; changeOutput = ""; running = false; restarts = 0
            http = nil; cpu = nil; memory = nil; copiedVolumes = []; error = nil
        }

        /// The change worked and the twin is healthy.
        public var passed: Bool {
            created && changeExit == 0 && running && restarts == 0 && (http.map { (200..<400).contains($0) } ?? true)
        }
    }

    static func valid(_ s: String) -> Bool { s.range(of: "^[A-Za-z0-9][A-Za-z0-9_.-]{0,127}$", options: .regularExpression) != nil }

    public static func validID(_ id: String) -> Bool { id.range(of: "^[a-z0-9]{6,16}$", options: .regularExpression) != nil }

    public static func makeID() -> String { String(UUID().uuidString.lowercased().filter(\.isHexDigit).prefix(10)) }

    public static let listCommand = #"docker ps --format '{{json .}}' 2>&1"#

    public static func parseList(_ output: String) -> [Container] {
        output.split(separator: "\n").compactMap { line -> Container? in
            guard let j = try? JSONValue.parse(Data(line.utf8)), let name = j["Names"]?.stringValue,
                  !name.hasPrefix("deckhand-twin-") else { return nil }
            let labels = j["Labels"]?.stringValue ?? ""
            let service = labels.split(separator: ",").first { $0.hasPrefix("com.docker.compose.service=") }
                .map { String($0.dropFirst("com.docker.compose.service=".count)) }
            return Container(name: name, image: j["Image"]?.stringValue ?? "", status: j["Status"]?.stringValue ?? "", service: service)
        }
        .sorted { $0.name < $1.name }
    }

    /// The server-side helper (python3, standard library): clone, check, remove.
    static let helper = #"""
    import json, os, subprocess, sys, tempfile, time
    def sh(args, **kw): return subprocess.run(args, capture_output=True, text=True, **kw)
    def out(k, v): print("@@" + k + " " + (v if isinstance(v, str) else json.dumps(v)), flush=True)
    action, cid, tid = sys.argv[1], sys.argv[2], sys.argv[3]
    T = "deckhand-twin-" + tid; N = T + "-net"
    def cleanup():
        sh(["docker", "rm", "-f", T])
        for v in sh(["docker", "volume", "ls", "-q", "--filter", "label=deckhand.twin=" + tid]).stdout.split():
            sh(["docker", "volume", "rm", "-f", v])
        sh(["docker", "network", "rm", N])
    if action == "remove":
        cleanup(); out("removed", "ok"); sys.exit(0)
    if action == "create":
        info = json.loads(sh(["docker", "inspect", cid]).stdout or "[]")
        if not info: out("error", "container not found"); sys.exit(0)
        c = info[0]; cfg = c["Config"]
        cleanup()
        r = sh(["docker", "network", "create", "--internal", "--label", "deckhand.twin=" + tid, N])
        if r.returncode: out("error", r.stderr.strip()[-300:]); sys.exit(0)
        args = ["docker", "run", "-d", "--name", T, "--network", N, "--label", "deckhand.twin=" + tid, "--network-alias", "twin"]
        copied = []
        for m in c.get("Mounts", []):
            if m.get("Type") == "volume" and m.get("Name"):
                nv = T + "-" + str(len(copied))
                sh(["docker", "volume", "create", "--label", "deckhand.twin=" + tid, nv])
                cp = sh(["docker", "run", "--rm", "--network", "none", "-v", m["Name"] + ":/from:ro", "-v", nv + ":/to", "busybox", "sh", "-c", "cp -a /from/. /to/"])
                if cp.returncode: out("error", "copying volume " + m["Name"] + ": " + cp.stderr.strip()[-200:]); cleanup(); sys.exit(0)
                args += ["-v", nv + ":" + m["Destination"] + ("" if m.get("RW", True) else ":ro")]
                copied.append(m["Name"])
            elif m.get("Type") == "bind":
                # Bind mounts are the real files on the host: the twin gets them read-only so it can't change them.
                args += ["-v", m["Source"] + ":" + m["Destination"] + ":ro"]
        # The environment goes through a private file (mode 600), not -e arguments: those show up in `ps` for every
        # account, and environments hold passwords. A value with a line break can't go into an env file.
        fd, envfile = tempfile.mkstemp(prefix="deckhand-twin-env-")
        with os.fdopen(fd, "w") as f:
            for e in cfg.get("Env") or []:
                if "\n" in e: args += ["-e", e]
                else: f.write(e + "\n")
        args += ["--env-file", envfile]
        if cfg.get("User"): args += ["--user", cfg["User"]]
        if cfg.get("WorkingDir"): args += ["-w", cfg["WorkingDir"]]
        if cfg.get("Entrypoint"): args += ["--entrypoint", cfg["Entrypoint"][0]]
        args.append(cfg["Image"])
        if cfg.get("Entrypoint") and len(cfg["Entrypoint"]) > 1: args += cfg["Entrypoint"][1:]
        args += cfg.get("Cmd") or []
        try: r = sh(args)
        finally: os.unlink(envfile)
        if r.returncode: out("error", r.stderr.strip()[-300:]); cleanup(); sys.exit(0)
        out("copied", copied); out("created", T); sys.exit(0)
    if action == "check":
        port, path = sys.argv[4], sys.argv[5]
        time.sleep(3)
        st = json.loads(sh(["docker", "inspect", T]).stdout or "[{}]")[0].get("State", {})
        out("running", "yes" if st.get("Running") and not st.get("Restarting") else "no")
        out("restarts", str(json.loads(sh(["docker", "inspect", "-f", "{{json .RestartCount}}", T]).stdout or "0")))
        if port != "-":
            code = "0"
            for _ in range(10):
                w = sh(["docker", "run", "--rm", "--network", N, "busybox", "wget", "-q", "-S", "-O", "/dev/null", "-T", "5", "http://twin:" + port + path])
                lines = [l for l in w.stderr.splitlines() if "HTTP/" in l]
                if lines: code = lines[-1].split()[1]; break
                time.sleep(2)
            out("http", code)
        s = sh(["docker", "stats", "--no-stream", "--format", "{{.CPUPerc}}\t{{.MemUsage}}", T]).stdout.strip().split("\t")
        if len(s) == 2: out("cpu", s[0]); out("mem", s[1].split(" / ")[0])
    """#

    static func run(_ action: String, container: String, id: String, extra: [String] = []) -> String? {
        guard valid(container), validID(id) else { return nil }
        let b64 = Data(helper.utf8).base64EncodedString()
        let args = ([action, container, id] + extra).map(ShellQuote.quote).joined(separator: " ")
        return "command -v docker >/dev/null 2>&1 || { echo '@@error docker is not available to this user'; exit 0; }; "
            + "T=$(mktemp) && printf '%s' '\(b64)' | base64 -d > \"$T\" && python3 \"$T\" \(args) 2>&1; rm -f \"$T\""
    }

    public static func createCommand(container: String, id: String) -> String? { run("create", container: container, id: id) }
    public static func removeCommand(container: String, id: String) -> String? { run("remove", container: container, id: id) }

    public static func checkCommand(container: String, id: String, check: Check) -> String? {
        guard check.path.hasPrefix("/"), check.path.range(of: #"^[A-Za-z0-9/_.\-?=&%]*$"#, options: .regularExpression) != nil else { return nil }
        return run("check", container: container, id: id, extra: [check.port.map(String.init) ?? "-", check.path])
    }

    /// Runs `commands` inside a container (the twin, or the real one once the twin passed). Ends with `@@exit <code>`.
    public static func execCommand(in container: String, commands: String) -> String? {
        guard valid(container), !commands.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return "docker exec \(container) sh -c \(ShellQuote.quote(commands)) 2>&1; echo \"@@exit $?\""
    }

    public static func twinName(_ id: String) -> String { "deckhand-twin-\(id)" }

    /// Collects the helper's `@@key value` lines into the result.
    public static func merge(_ output: String, into r: inout Result) {
        for line in output.split(separator: "\n").map(String.init) {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2 || parts.first == "@@exit" else { continue }
            let v = parts.count == 2 ? parts[1] : ""
            switch parts[0] {
            case "@@created": r.created = true
            case "@@copied": r.copiedVolumes = (try? JSONDecoder().decode([String].self, from: Data(v.utf8))) ?? []
            case "@@error": r.error = v
            case "@@running": r.running = v == "yes"
            case "@@restarts": r.restarts = Int(v) ?? 0
            case "@@http": r.http = Int(v)
            case "@@cpu": r.cpu = v
            case "@@mem": r.memory = v
            case "@@exit": r.changeExit = Int(v)
            default: break
            }
        }
    }

    /// Output of an exec without its `@@exit` line.
    public static func execOutput(_ output: String) -> String {
        output.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.hasPrefix("@@exit") }.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
