import Foundation

/// Every open pull request gets its own preview on the user's server, like hosted preview deployments: a checker run
/// by cron (`~/.deckhand/previews/prev.py`) asks `gh` for open pull requests, builds each one with its Dockerfile or
/// compose file, serves it on a local port (reachable through the SSH tunnel) and — with a domain — at
/// `https://pr-<number>.<domain>` through Caddy. Previews of closed pull requests are removed with their data.
public enum PRPreviews {
    public static let directory = "$HOME/.deckhand/previews"
    /// Caddy site files of the previews; created by the root setup and owned by the SSH user, so the checker can add
    /// and remove sites without root.
    public static let caddyDirectory = "/etc/caddy/deckhand-previews"
    static let cronTag = "# deckhand-previews"

    public struct Config: Codable, Sendable, Hashable {
        /// `owner/name` on GitHub.
        public var repo: String
        /// Port the app listens on inside its container.
        public var port: Int
        /// The compose service that serves the app (only for repositories with a compose file).
        public var service: String?
        /// Memory and CPU limit for each container of a preview.
        public var memory: String
        public var cpus: String
        /// At most this many previews at once (the newest pull requests); the others wait.
        public var max: Int
        /// Base domain: previews at `pr-<number>.<domain>`. Needs a wildcard DNS record and the HTTPS setup.
        public var domain: String?
        /// Comment on the pull request with the preview link (only with a domain).
        public var comment: Bool
        /// Where to fetch from; nil: `https://github.com/<repo>.git` with `gh` as credential helper.
        public var remote: String?

        public init(repo: String, port: Int, service: String? = nil, memory: String = "512m", cpus: String = "1",
                    max: Int = 3, domain: String? = nil, comment: Bool = false, remote: String? = nil) {
            self.repo = repo; self.port = port; self.service = service; self.memory = memory; self.cpus = cpus
            self.max = max; self.domain = domain; self.comment = comment; self.remote = remote
        }

        public var slug: String { PRPreviews.slug(repo) }

        /// Why this configuration can't be used, or nil.
        public var problem: String? {
            if !PRPreviews.validRepo(repo) { return String(localized: "Enter the repository as owner/name.") }
            if !(1...65535).contains(port) { return String(localized: "The port must be between 1 and 65535.") }
            if let s = service, !s.isEmpty, s.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,62}$"#, options: .regularExpression) == nil {
                return String(localized: "That service name can't be used.")
            }
            if memory.range(of: #"^[1-9][0-9]{0,5}[mg]$"#, options: .regularExpression) == nil { return String(localized: "Memory looks like 512m or 2g.") }
            if cpus.range(of: #"^(0\.[1-9]|[1-9][0-9]?(\.[0-9])?)$"#, options: .regularExpression) == nil { return String(localized: "CPUs looks like 0.5, 1 or 2.") }
            if !(1...10).contains(max) { return String(localized: "Between 1 and 10 previews at once.") }
            if let d = domain, !d.isEmpty, !Domains.Domain.isValidName(d) { return String(localized: "That domain can't be used.") }
            if let r = remote, r.hasPrefix("-") || r.contains(" ") { return String(localized: "That address can't be used.") }
            return nil
        }

        var json: String {
            var c = self
            if c.service?.isEmpty == true { c.service = nil }
            if c.domain?.isEmpty == true { c.domain = nil }
            let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]
            return String(decoding: (try? e.encode(c)) ?? Data(), as: UTF8.self)
        }
    }

    public struct Preview: Codable, Sendable, Hashable, Identifiable {
        public enum Status: String, Codable, Sendable { case building, ready, failed, waiting }
        public var number: Int
        public var title: String
        public var url: String?
        public var branch: String?
        public var sha: String?
        public var status: Status
        public var port: Int?
        /// `https://pr-<n>.<domain>` once Caddy serves it.
        public var link: String?
        public var error: String?
        /// HTTPS couldn't be set up for this preview (it still works through the tunnel).
        public var httpsError: String?
        public var mode: String?
        public var http: Int?
        public var started: Int?
        public var finished: Int?
        public var commented: Bool?
        public var id: Int { number }
    }

    public struct Repo: Sendable, Hashable, Identifiable {
        public var config: Config
        public var previews: [Preview]
        /// The last `gh pr list` failed with this message.
        public var error: String?
        public var checked: Date?
        public var id: String { config.slug }
    }

    public struct Status: Sendable, Hashable {
        public var installed = false
        public var docker = true
        public var python = true
        /// The HTTPS setup was done: the checker can write Caddy sites.
        public var https = false
        public var repos: [Repo] = []
    }

    public static func validRepo(_ r: String) -> Bool {
        r.range(of: #"^[A-Za-z0-9_.-]{1,100}/[A-Za-z0-9_.-]{1,100}$"#, options: .regularExpression) != nil && !r.contains("..")
    }

    /// `Owner/My.Repo` → `owner-my-repo` (container, image and folder names).
    public static func slug(_ repo: String) -> String {
        var s = ""
        for ch in repo.lowercased() { s.append(ch.isASCII && (ch.isLetter || ch.isNumber) ? ch : "-") }
        while s.contains("--") { s = s.replacingOccurrences(of: "--", with: "-") }
        return String(s.trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(40))
    }

    static func validSlug(_ s: String) -> Bool { s.range(of: #"^[a-z0-9][a-z0-9-]{0,39}$"#, options: .regularExpression) != nil }

    /// The checker (python3, standard library). `tick` builds and removes previews; `rebuild <slug> <n>` asks for a
    /// new build; `drop <slug>` removes a repository's previews and settings.
    static let script = #"""
    #!/usr/bin/env python3
    # Deckhand: pull request previews. Managed by the Deckhand app.
    import fcntl, json, os, shutil, socket, subprocess, sys, time, urllib.error, urllib.request
    ROOT = os.path.expanduser("~/.deckhand/previews")
    CADDY_DIR = "/etc/caddy/deckhand-previews"
    CADDYFILE = "/etc/caddy/Caddyfile"
    COMPOSE = ["compose.yaml", "compose.yml", "docker-compose.yaml", "docker-compose.yml"]
    FORK = "From a fork: not built, because its code would run on this server."
    os.environ["PATH"] = os.path.expanduser("~/.local/bin") + ":/usr/local/bin:/usr/bin:/bin:" + os.environ.get("PATH", "")

    def load(p, d):
        try:
            with open(p) as f: return json.load(f)
        except Exception: return d

    def save(p, v):
        with open(p + ".tmp", "w") as f: json.dump(v, f, indent=1)
        os.replace(p + ".tmp", p)

    def run(args, log, timeout=600, cwd=None):
        log.write("$ " + " ".join(args) + "\n"); log.flush()
        try: return subprocess.run(args, cwd=cwd, stdout=log, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, timeout=timeout).returncode
        except subprocess.TimeoutExpired: log.write("timed out after %d s\n" % timeout); return 124
        except FileNotFoundError: log.write(args[0] + ": not found\n"); return 127

    def cap(args, cwd=None, timeout=120):
        try:
            r = subprocess.run(args, cwd=cwd, capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=timeout)
            return r.returncode, r.stdout, r.stderr
        except Exception as e: return 1, "", str(e)

    def repos():
        if not os.path.isdir(ROOT): return []
        return sorted(s for s in os.listdir(ROOT) if os.path.isfile(os.path.join(ROOT, s, "config.json")))

    def free_port():
        used = set()
        for s in repos():
            for p in load(os.path.join(ROOT, s, "state.json"), {}).get("previews", {}).values():
                if p.get("port"): used.add(p["port"])
        for port in range(42000, 43000):
            if port in used: continue
            k = socket.socket()
            try: k.bind(("127.0.0.1", port)); return port
            except OSError: pass
            finally: k.close()
        return None

    class NoRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, *a, **k): return None

    def probe(port):
        try: return urllib.request.build_opener(NoRedirect).open("http://127.0.0.1:%d/" % port, timeout=3).status
        except urllib.error.HTTPError as e: return e.code
        except Exception: return 0

    def names(slug, n): return "deckhand-pr-%s-%d" % (slug, n), "deckhand-pr-%s:%d" % (slug, n)

    def caddy_file(slug, n): return os.path.join(CADDY_DIR, "%s-pr-%d.caddy" % (slug, n))

    def caddy_reload(log):
        return run(["caddy", "reload", "--config", CADDYFILE, "--adapter", "caddyfile"], log, 60) == 0

    def teardown(slug, n, prev, log):
        name, image = names(slug, n)
        if prev.get("mode") == "compose":
            run(["docker", "compose", "-p", name, "down", "-v", "--rmi", "local", "--remove-orphans"], log, 300)
        else:
            run(["docker", "rm", "-f", "-v", name], log, 120)
            run(["docker", "rmi", "-f", image], log, 120)
        f = caddy_file(slug, n)
        if os.path.exists(f):
            os.remove(f); caddy_reload(log)
        shutil.rmtree(os.path.join(ROOT, slug, "pr-%d" % n), ignore_errors=True)
        for f in ("pr-%d.log" % n, "rebuild-%d" % n):
            if os.path.exists(os.path.join(ROOT, slug, f)): os.remove(os.path.join(ROOT, slug, f))

    def override(services, svc, cfg, port):
        y = ["services:"]
        for s in services:
            y.append("  %s:" % json.dumps(s))
            y.append("    container_name: !reset null")
            y.append("    deploy: {resources: {limits: {memory: %s, cpus: %s}}}" % (json.dumps(cfg["memory"]), json.dumps(cfg["cpus"])))
            if s == svc: y.append("    ports: !override [%s]" % json.dumps("127.0.0.1:%d:%d" % (port, cfg["port"])))
            else: y.append("    ports: !reset []")
        return "\n".join(y) + "\n"

    def build(slug, cfg, pr, prev, persist):
        d = os.path.join(ROOT, slug); n = pr["number"]
        name, image = names(slug, n)
        src = os.path.join(d, "pr-%d" % n)
        prev.update({"number": n, "title": pr.get("title", ""), "url": pr.get("url"), "branch": pr.get("headRefName"),
                     "sha": pr["headRefOid"], "status": "building", "started": int(time.time()), "finished": None,
                     "error": None, "httpsError": None, "http": None})
        prev["port"] = prev.get("port") or free_port()
        persist()
        def fail(msg):
            prev["status"] = "failed"; prev["error"] = msg; prev["finished"] = int(time.time())
        with open(os.path.join(d, "pr-%d.log" % n), "w") as log:
            log.write("Preview of #%d (%s) at %s\n" % (n, pr["headRefOid"][:7], time.strftime("%Y-%m-%d %H:%M:%S")))
            if not prev["port"]: return fail("No free port between 42000 and 42999")
            os.makedirs(src, exist_ok=True)
            if not os.path.isdir(os.path.join(src, ".git")): run(["git", "init", "-q", src], log)
            remote = cfg.get("remote") or "https://github.com/%s.git" % cfg["repo"]
            git = ["git", "-C", src, "-c", "credential.helper=", "-c", "credential.helper=!gh auth git-credential"]
            if run(git + ["fetch", "-q", "--depth", "1", remote, "pull/%d/head" % n], log) != 0: return fail("Couldn't fetch the pull request")
            if run(["git", "-C", src, "checkout", "-q", "-f", "FETCH_HEAD"], log) != 0: return fail("Couldn't check out the pull request")
            run(["git", "-C", src, "clean", "-fdxq"], log)
            compose = next((f for f in COMPOSE if os.path.exists(os.path.join(src, f))), None)
            svc = cfg.get("service")
            if compose and svc:
                rc, out, err = cap(["docker", "compose", "-f", compose, "config", "--services"], cwd=src)
                services = out.split()
                if rc != 0 or svc not in services: log.write(err); return fail("The compose file has no service %s" % svc)
                with open(os.path.join(src, ".deckhand-preview.yml"), "w") as f: f.write(override(services, svc, cfg, prev["port"]))
                prev["mode"] = "compose"
                if run(["docker", "compose", "-p", name, "-f", compose, "-f", ".deckhand-preview.yml", "up", "-d", "--build", "--remove-orphans"], log, 1800, cwd=src) != 0:
                    return fail("docker compose up failed")
            elif os.path.exists(os.path.join(src, "Dockerfile")):
                prev["mode"] = "docker"
                if run(["docker", "build", "-q", "-t", image, src], log, 1800) != 0: return fail("docker build failed")
                run(["docker", "rm", "-f", name], log)
                if run(["docker", "run", "-d", "--name", name, "--restart", "unless-stopped", "--memory", cfg["memory"], "--cpus", cfg["cpus"],
                        "--pids-limit", "512", "--label", "deckhand.preview=" + slug, "--label", "deckhand.pr=%d" % n,
                        "-e", "PR_NUMBER=%d" % n, "-p", "127.0.0.1:%d:%d" % (prev["port"], cfg["port"]), image], log) != 0:
                    return fail("docker run failed")
            elif compose: return fail("Choose the compose service that serves the app")
            else: return fail("No Dockerfile or compose file in the pull request")
            code = 0
            for _ in range(45):
                code = probe(prev["port"])
                if code: break
                time.sleep(2)
            prev["http"] = code
            prev["finished"] = int(time.time())
            if not code: return fail("The app doesn't answer on port %d" % cfg["port"])
            prev["status"] = "ready"
            dom = cfg.get("domain")
            if dom:
                host = "pr-%d.%s" % (n, dom)
                try:
                    with open(caddy_file(slug, n), "w") as f: f.write("%s {\n\treverse_proxy 127.0.0.1:%d\n}\n" % (host, prev["port"]))
                    if caddy_reload(log): prev["link"] = "https://" + host
                    else: prev["httpsError"] = "caddy reload failed"
                except OSError: prev["httpsError"] = "HTTPS isn't set up on this server"
            if cfg.get("comment") and prev.get("link") and not prev.get("commented"):
                body = "Preview of this pull request: %s\n\nUpdated on every push and removed when the pull request closes." % prev["link"]
                if run(["gh", "pr", "comment", str(n), "-R", cfg["repo"], "--body", body], log) == 0: prev["commented"] = True

    def tick_repo(slug):
        d = os.path.join(ROOT, slug)
        cfg = load(os.path.join(d, "config.json"), None)
        if not cfg: return
        sp = os.path.join(d, "state.json")
        st = load(sp, {}); st.setdefault("previews", {})
        persist = lambda: save(sp, st)
        rc, out, err = cap(["gh", "pr", "list", "-R", cfg["repo"], "--state", "open", "--json", "number,headRefOid,title,url,headRefName,isCrossRepository", "--limit", "100"])
        st["checked"] = int(time.time())
        try: prs = sorted(json.loads(out), key=lambda p: -p["number"]) if rc == 0 else None
        except ValueError: prs = None
        if prs is None:
            st["error"] = (err or out or "gh pr list failed").strip()[-300:]; persist(); return
        st["error"] = None
        # Pull requests from forks are never built: their code would run on this server.
        own = [p for p in prs if not p.get("isCrossRepository", True)]
        forks = {str(p["number"]) for p in prs if p.get("isCrossRepository", True)}
        wanted = {str(p["number"]) for p in own[: cfg.get("max", 3)]}
        with open(os.path.join(d, "teardown.log"), "a") as log:
            for k in list(st["previews"]):
                prev = st["previews"][k]
                if k not in wanted and prev.get("status") != "waiting" and not prev.get("fork"):
                    teardown(slug, int(k), prev, log)
                    if any(str(p["number"]) == k for p in prs): st["previews"][k] = {"number": int(k), "title": prev.get("title", ""), "url": prev.get("url"), "status": "waiting"}
                    else: del st["previews"][k]
                elif not any(str(p["number"]) == k for p in prs): del st["previews"][k]
        for p in prs:
            k = str(p["number"])
            if k in forks:
                st["previews"][k] = {"number": p["number"], "title": p.get("title", ""), "url": p.get("url"), "branch": p.get("headRefName"),
                                     "status": "failed", "fork": True, "error": FORK}
                again = os.path.join(d, "rebuild-" + k)
                if os.path.exists(again): os.remove(again)
            elif k not in wanted:
                st["previews"][k] = {"number": p["number"], "title": p.get("title", ""), "url": p.get("url"), "branch": p.get("headRefName"), "status": "waiting"}
        persist()
        for p in prs:
            k = str(p["number"])
            if k not in wanted: continue
            prev = st["previews"].setdefault(k, {})
            again = os.path.join(d, "rebuild-" + k)
            if prev.get("sha") == p["headRefOid"] and prev.get("status") in ("ready", "failed") and not os.path.exists(again): continue
            if os.path.exists(again): os.remove(again)
            build(slug, cfg, p, prev, persist)
            persist()

    def main():
        os.makedirs(ROOT, exist_ok=True)
        action = sys.argv[1] if len(sys.argv) > 1 else "tick"
        if action == "rebuild":
            open(os.path.join(ROOT, sys.argv[2], "rebuild-" + str(int(sys.argv[3]))), "w").close()
            action = "tick"
        lock = open(os.path.join(ROOT, ".lock"), "w")
        try: fcntl.flock(lock, fcntl.LOCK_EX | (0 if action == "drop" else fcntl.LOCK_NB))
        except OSError: return 0
        if action == "tick":
            for s in repos(): tick_repo(s)
        elif action == "drop":
            slug = sys.argv[2]; d = os.path.join(ROOT, slug)
            st = load(os.path.join(d, "state.json"), {})
            with open(os.devnull, "w") as log:
                for k, prev in st.get("previews", {}).items():
                    if prev.get("status") != "waiting": teardown(slug, int(k), prev, log)
            shutil.rmtree(d, ignore_errors=True)
            print("@@dropped")
        return 0

    sys.exit(main())
    """#

    /// Writes the checker and this repository's settings, adds the cron line (every 2 minutes) once and starts a
    /// first check in the background. Prints `@@ok`, `@@nopython`, `@@nocron`, `@@nodocker` or `@@nogh`.
    public static func installCommand(_ c: Config) -> String? {
        guard c.problem == nil, validSlug(c.slug) else { return nil }
        return """
        D=\(directory); mkdir -p $D/\(c.slug) && chmod 700 ~/.deckhand $D
        command -v python3 >/dev/null 2>&1 || { echo '@@nopython'; exit 0; }
        command -v docker >/dev/null 2>&1 || { echo '@@nodocker'; exit 0; }
        command -v gh >/dev/null 2>&1 || [ -x ~/.local/bin/gh ] || { echo '@@nogh'; exit 0; }
        command -v crontab >/dev/null 2>&1 || { echo '@@nocron'; exit 0; }
        printf '%s\\n' \(ShellQuote.quote(script)) > $D/prev.py && chmod 700 $D/prev.py
        printf '%s\\n' \(ShellQuote.quote(c.json)) > $D/\(c.slug)/config.json && chmod 600 $D/\(c.slug)/config.json
        crontab -l 2>/dev/null | grep -q -- ' \(cronTag)$' || { T=$(crontab -l 2>/dev/null); { [ -n "$T" ] && printf '%s\\n' "$T"; echo "*/2 * * * * python3 $HOME/.deckhand/previews/prev.py tick >/dev/null 2>&1 \(cronTag)"; } | crontab -; }
        nohup python3 $D/prev.py tick >/dev/null 2>&1 &
        echo '@@ok'
        """
    }

    /// Removes a repository's previews (containers, images, volumes, checkouts, Caddy sites) and settings; the cron
    /// line goes when no repository is left. Runs detached: a build in progress finishes first.
    public static func dropCommand(slug: String) -> String? {
        guard validSlug(slug) else { return nil }
        return """
        D=\(directory)
        [ -f $D/prev.py ] || { echo '@@dropped'; exit 0; }
        nohup sh -c 'python3 '"$D"'/prev.py drop \(slug) >/dev/null 2>&1; ls '"$D"'/*/config.json >/dev/null 2>&1 || { T=$(crontab -l 2>/dev/null | grep -v -- " \(cronTag)$"); if [ -n "$T" ]; then printf "%s\\n" "$T" | crontab -; else crontab -r 2>/dev/null; fi; }' >/dev/null 2>&1 &
        echo '@@dropping'
        """
    }

    /// Builds this pull request again on the next check (started right away when no check is running).
    public static func rebuildCommand(slug: String, number: Int) -> String? {
        guard validSlug(slug), number > 0 else { return nil }
        return "nohup python3 \(directory)/prev.py rebuild \(slug) \(number) >/dev/null 2>&1 & echo '@@ok'"
    }

    public static let checkNowCommand = "[ -f \(directory)/prev.py ] && { nohup python3 \(directory)/prev.py tick >/dev/null 2>&1 & }; echo '@@ok'"

    public static func logCommand(slug: String, number: Int) -> String? {
        guard validSlug(slug), number > 0 else { return nil }
        return "tail -n 300 \(directory)/\(slug)/pr-\(number).log 2>/dev/null || echo 'No build log yet.'"
    }

    public static let statusCommand = """
        D=\(directory)
        # An older checker on the server is replaced with this app's (fixes reach servers set up before).
        if [ -f $D/prev.py ]; then P=\(ShellQuote.quote(script))
          printf '%s\\n' "$P" | cmp -s - $D/prev.py || { printf '%s\\n' "$P" > $D/prev.py && chmod 700 $D/prev.py && echo '@@updated'; }
        fi
        command -v python3 >/dev/null 2>&1 || echo '@@nopython'
        command -v docker >/dev/null 2>&1 || echo '@@nodocker'
        crontab -l 2>/dev/null | grep -q -- ' \(cronTag)$' && echo '@@installed'
        [ -d \(caddyDirectory) ] && [ -w \(caddyDirectory) ] && echo '@@https'
        for c in $D/*/config.json; do [ -f "$c" ] || continue
          echo "@@repo $(tr -d '\\n' < "$c")"
          s="$(dirname "$c")/state.json"; [ -f "$s" ] && echo "@@state $(tr -d '\\n' < "$s")" || echo '@@state {}'
        done
        true
        """

    private struct State: Decodable {
        var previews: [String: Preview]?
        var error: String?
        var checked: Int?
    }

    public static func parseStatus(_ output: String) -> Status {
        var s = Status()
        var pending: Config?
        for line in output.split(separator: "\n").map(String.init) {
            switch line {
            case "@@installed": s.installed = true
            case "@@nodocker": s.docker = false
            case "@@nopython": s.python = false
            case "@@https": s.https = true
            default:
                if line.hasPrefix("@@repo ") {
                    pending = try? JSONDecoder().decode(Config.self, from: Data(line.dropFirst(7).utf8))
                } else if line.hasPrefix("@@state "), let c = pending {
                    let st = try? JSONDecoder().decode(State.self, from: Data(line.dropFirst(8).utf8))
                    let previews = (st?.previews.map { Array($0.values) } ?? []).sorted { $0.number > $1.number }
                    s.repos.append(Repo(config: c, previews: previews, error: st?.error,
                                        checked: st?.checked.map { Date(timeIntervalSince1970: TimeInterval($0)) }))
                    pending = nil
                }
            }
        }
        return s
    }

    /// Root, once per server: Caddy (installed if needed) imports the previews' site folder, which belongs to `user`
    /// so the checker can add sites without root. Wildcard DNS (`*.<domain>`) must point at the server.
    public static func httpsSetupChange(user: String) -> ConfigChange? {
        guard user.range(of: #"^[a-z_][a-z0-9_.-]{0,31}$"#, options: .regularExpression) != nil else { return nil }
        let importLine = "import \(caddyDirectory)/*.caddy"
        return ConfigChange(
            title: "Serve pull request previews", files: [Domains.caddyfile],
            apply: Domains.install + """

                mkdir -p \(caddyDirectory) && chown \(user) \(caddyDirectory) && chmod 755 \(caddyDirectory)
                grep -qxF '\(importLine)' \(Domains.caddyfile) || printf '\\n\(importLine)\\n' >> \(Domains.caddyfile)
                """,
            validate: Domains.validate, reload: Domains.reload,
            verify: "systemctl is-active --quiet caddy 2>/dev/null || pgrep -x caddy >/dev/null")
    }

    /// A made-up name under the domain for the wildcard DNS check (`Domains.checkCommand`).
    public static func dnsProbeName(_ domain: String) -> String { "pr-1.\(domain)" }
}
