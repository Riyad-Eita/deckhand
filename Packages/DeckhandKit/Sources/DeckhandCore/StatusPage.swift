import Foundation

/// A public status page made from the uptime checks, built and hosted by the server itself: the uptime runner
/// rewrites a static page every minute (names and states only — no URLs, units or hosts), with the incident notes
/// the owner posts from the app. The page is a folder any web server can serve, or Deckhand serves it on a port.
public enum StatusPage {
    static let dir = Uptime.dir + "/page"

    public struct Config: Codable, Sendable, Hashable {
        public var title: String
        /// Uptime check ids shown on the page, in this order.
        public var checks: [String]
        /// Where the page is written; empty: `~/.deckhand/uptime/page/public`.
        public var folder: String
        /// Port the server serves the folder on (python's http.server); nil: serve it with your own web server.
        public var port: Int?

        public init(title: String, checks: [String], folder: String = "", port: Int? = nil) {
            self.title = title; self.checks = checks; self.folder = folder; self.port = port
        }
    }

    public struct Note: Codable, Sendable, Hashable, Identifiable {
        public enum State: String, Codable, Sendable, CaseIterable { case investigating, identified, monitoring, resolved }
        public var id: String
        public var date: Date
        public var title: String
        public var body: String
        public var state: State

        public init(id: String = String(UUID().uuidString.prefix(8)).lowercased(), date: Date = Date(), title: String,
                    body: String = "", state: State = .investigating) {
            self.id = id; self.date = date; self.title = title; self.body = body; self.state = state
        }
    }

    public struct Status: Sendable, Hashable {
        public var config: Config?
        public var notes: [Note]
        public var serving: Bool
        public var builtAt: Date?
        public init(config: Config?, notes: [Note], serving: Bool, builtAt: Date?) {
            self.config = config; self.notes = notes; self.serving = serving; self.builtAt = builtAt
        }
    }

    public static func isValid(_ c: Config) -> Bool {
        guard !c.title.trimmingCharacters(in: .whitespaces).isEmpty, c.title.count <= 80, !c.checks.isEmpty else { return false }
        if let p = c.port, !(1024...65535).contains(p) { return false }
        let f = c.folder.trimmingCharacters(in: .whitespaces)
        // An absolute path or one in the home folder; no parent hops.
        return f.isEmpty || ((f.hasPrefix("/") || f.hasPrefix("~/")) && !f.contains("..") && !f.contains("\n") && f.count < 300)
    }

    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        e.outputFormatting = [.sortedKeys]
        return e
    }

    static func write(_ data: Data, to file: String) -> String {
        "printf '%s' '\(data.base64EncodedString())' | base64 -d > \"$P/\(file).tmp\" && mv \"$P/\(file).tmp\" \"$P/\(file)\""
    }

    /// Stores the page's settings and builds it at once (the uptime runner keeps it fresh from then on).
    public static func saveCommand(_ c: Config) -> String {
        let config = (try? encoder().encode(c)) ?? Data()
        return """
        D=\(Uptime.dir); P=\(dir); mkdir -p "$P" && chmod 700 "$P"
        printf '%s' '\(Data(program.utf8).base64EncodedString())' | base64 -d > "$P/page.py"
        \(write(config, to: "config.json"))
        [ -f "$P/notes.json" ] || echo '[]' > "$P/notes.json"
        command -v python3 >/dev/null 2>&1 || { echo '@@nopython'; exit 0; }
        python3 "$P/page.py" "$D" && echo '@@ok'
        """
    }

    public static func saveNotesCommand(_ notes: [Note]) -> String {
        let data = (try? encoder().encode(notes.sorted { $0.date > $1.date })) ?? Data("[]".utf8)
        return """
        D=\(Uptime.dir); P=\(dir); mkdir -p "$P"
        \(write(data, to: "notes.json"))
        [ -f "$P/config.json" ] && python3 "$P/page.py" "$D"; echo '@@ok'
        """
    }

    /// Takes the page down: stops serving and removes the settings (the folder's files are removed too when they
    /// are the default ones).
    public static let removeCommand = """
    P=\(dir); [ -f "$P/serve.pid" ] && kill "$(cat "$P/serve.pid")" 2>/dev/null
    rm -rf "$P"; echo '@@ok'
    """

    public static let statusCommand = """
    P=\(dir)
    [ -f "$P/config.json" ] && echo "@@config $(base64 < "$P/config.json" | tr -d '\\n')"
    [ -f "$P/notes.json" ] && echo "@@notes $(base64 < "$P/notes.json" | tr -d '\\n')"
    [ -f "$P/serve.pid" ] && kill -0 "$(cat "$P/serve.pid")" 2>/dev/null && echo '@@serving'
    [ -f "$P/built" ] && echo "@@built $(cat "$P/built")"
    true
    """

    public static func parse(_ output: String) -> Status {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        var s = Status(config: nil, notes: [], serving: false, builtAt: nil)
        for line in output.split(separator: "\n").map(String.init) {
            if line.hasPrefix("@@config "), let data = Data(base64Encoded: String(line.dropFirst(9))) {
                s.config = try? d.decode(Config.self, from: data)
            } else if line.hasPrefix("@@notes "), let data = Data(base64Encoded: String(line.dropFirst(8))) {
                s.notes = (try? d.decode([Note].self, from: data)) ?? []
            } else if line == "@@serving" {
                s.serving = true
            } else if line.hasPrefix("@@built "), let t = Double(line.dropFirst(8)) {
                s.builtAt = Date(timeIntervalSince1970: t)
            }
        }
        return s
    }

    /// The page builder (python3, standard library only), run by the uptime runner every minute.
    static let program = #"""
    import html, json, os, subprocess, sys, time
    D = sys.argv[1]; P = os.path.join(D, "page")
    cfg = json.load(open(os.path.join(P, "config.json")))
    notes = json.load(open(os.path.join(P, "notes.json"))) if os.path.exists(os.path.join(P, "notes.json")) else []
    out = os.path.expanduser(cfg.get("folder") or "") or os.path.join(P, "public")
    os.makedirs(out, exist_ok=True)
    names = {}
    for line in open(os.path.join(D, "checks.tsv")) if os.path.exists(os.path.join(D, "checks.tsv")) else []:
        f = line.rstrip("\n").split("\t")
        if len(f) >= 2: names[f[0]] = f[1]
    now = time.time(); e = html.escape
    rows, states = [], []
    for cid in cfg.get("checks", []):
        if cid not in names: continue
        res = []
        try:
            for l in open(os.path.join(D, cid + ".log")):
                p = l.split()
                if len(p) >= 4: res.append((float(p[0]), p[3] == "1"))
        except OSError: pass
        up = res[-1][1] if res else None
        states.append(up)
        hours = []
        for h in range(24):
            lo, hi = now - (24 - h) * 3600, now - (23 - h) * 3600
            seg = [ok for t, ok in res if lo <= t < hi]
            hours.append(None if not seg else (all(seg), sum(seg) / len(seg)))
        share = (sum(ok for _, ok in res) / len(res) * 100) if res else None
        bars = "".join('<i class="%s" title="%s"></i>' % ("n" if x is None else ("u" if x[0] else ("p" if x[1] > 0 else "d")),
                       "" if x is None else "%d%%" % round(x[1] * 100)) for x in hours)
        label = "Operational" if up else ("Down" if up is False else "No data yet")
        rows.append('<li><div class="r"><b>%s</b><span class="s %s">%s</span></div><div class="bars">%s</div>'
                    '<div class="m"><span>24 hours ago</span><span>%s</span><span>now</span></div></li>'
                    % (e(names[cid]), "u" if up else ("d" if up is False else "n"), label, bars,
                       "" if share is None else "%.2f%% uptime" % share))
    down = sum(1 for s in states if s is False)
    open_notes = [n for n in notes if n.get("state") != "resolved"]
    if down == 0 and not open_notes: banner, cls = "All systems operational", "u"
    elif down == 0: banner, cls = "Operational, with an update below", "p"
    elif down == len([s for s in states if s is not None]): banner, cls = "Major outage", "d"
    else: banner, cls = "Partial outage", "p"
    def note(n):
        when = time.strftime("%Y-%m-%d %H:%M UTC", time.gmtime(n.get("date", 0)))
        body = "".join("<p>%s</p>" % e(p) for p in (n.get("body") or "").split("\n") if p.strip())
        return '<article><h3>%s <small class="%s">%s</small></h3>%s<time>%s</time></article>' % (
            e(n.get("title", "")), e(n.get("state", "")), e(n.get("state", "").capitalize()), body, when)
    recent = [n for n in notes if n.get("state") != "resolved" or now - n.get("date", 0) < 14 * 86400][:10]
    page = """<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
    <meta http-equiv="refresh" content="60"><title>%(t)s</title><style>
    :root{--bg:#fafaf8;--fg:#1d1d1b;--mut:#6b6b66;--card:#fff;--line:#e6e5e0;--u:#2f9e5b;--p:#d9922b;--d:#d2453b;--n:#c9c8c2}
    @media(prefers-color-scheme:dark){:root{--bg:#121211;--fg:#ecebe6;--mut:#9a9993;--card:#1b1b1a;--line:#2c2c2a;--n:#3a3a37}}
    *{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--fg);font:16px/1.5 -apple-system,system-ui,sans-serif}
    main{max-width:720px;margin:0 auto;padding:40px 16px}h1{font-size:28px;margin:0 0 20px}
    .banner{padding:16px 18px;border-radius:12px;color:#fff;font-weight:600;margin-bottom:28px}
    .banner.u{background:var(--u)}.banner.p{background:var(--p)}.banner.d{background:var(--d)}
    ul{list-style:none;padding:0;margin:0;background:var(--card);border:1px solid var(--line);border-radius:12px}
    li{padding:16px 18px;border-top:1px solid var(--line)}li:first-child{border-top:0}
    .r{display:flex;justify-content:space-between;gap:12px}.s{font-size:14px;font-weight:600}.s.u{color:var(--u)}.s.d{color:var(--d)}.s.n{color:var(--mut)}
    .bars{display:flex;gap:2px;margin:10px 0 4px}.bars i{flex:1;height:26px;border-radius:2px;background:var(--n)}
    .bars i.u{background:var(--u)}.bars i.p{background:var(--p)}.bars i.d{background:var(--d)}
    .m{display:flex;justify-content:space-between;font-size:12px;color:var(--mut)}
    h2{font-size:18px;margin:36px 0 12px}article{background:var(--card);border:1px solid var(--line);border-radius:12px;padding:14px 18px;margin-bottom:12px}
    article h3{margin:0 0 6px;font-size:16px}article small{font-size:12px;font-weight:600;color:var(--mut);margin-left:6px}
    article small.resolved{color:var(--u)}article p{margin:0 0 6px}time{font-size:12px;color:var(--mut)}
    footer{margin-top:36px;font-size:12px;color:var(--mut)}
    </style></head><body><main><h1>%(t)s</h1><div class="banner %(c)s">%(b)s</div><ul>%(rows)s</ul>%(notes)s
    <footer>Updated %(u)s</footer></main></body></html>""" % {
        "t": e(cfg.get("title", "Status")), "c": cls, "b": banner, "rows": "".join(rows) or "<li>No checks yet.</li>",
        "notes": ("<h2>Updates</h2>" + "".join(note(n) for n in recent)) if recent else "",
        "u": time.strftime("%Y-%m-%d %H:%M UTC", time.gmtime(now))}
    tmp = os.path.join(out, ".index.html.tmp")
    open(tmp, "w").write(page); os.chmod(tmp, 0o644); os.replace(tmp, os.path.join(out, "index.html"))
    open(os.path.join(P, "built"), "w").write(str(int(now)))
    port = cfg.get("port")
    pidf = os.path.join(P, "serve.pid")
    def alive():
        try: os.kill(int(open(pidf).read()), 0); return True
        except Exception: return False
    if port and not alive():
        p = subprocess.Popen([sys.executable, "-m", "http.server", str(int(port)), "--directory", out],
                             stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        open(pidf, "w").write(str(p.pid))
    elif not port and alive():
        try: os.kill(int(open(pidf).read()), 15)
        except Exception: pass
        os.remove(pidf)
    """#
}
