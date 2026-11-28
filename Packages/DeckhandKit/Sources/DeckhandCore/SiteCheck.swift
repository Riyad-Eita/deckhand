import Foundation

/// Checks an app's site after every deploy, on the server with its headless browser: loads the main pages, checks
/// the answer and JavaScript errors, takes a screenshot of each and compares it with the last good one. A problem
/// pushes (ntfy) with the screenshot and a link to the deploy, where one tap rolls back; a good check becomes the
/// new reference.
public enum SiteCheck {
    /// Share of changed pixels (on a small copy) above which a page counts as looking different.
    public static let changedLimit = 0.25

    /// Playwright script: `node sitecheck.js <outDir> <goodDir> <url>…` writes `<i>.jpg` and `result.json`.
    static let script = #"""
    const {chromium} = require('playwright');
    const fs = require('fs'), path = require('path');
    const [out, good, ...urls] = process.argv.slice(2);
    (async () => {
      fs.mkdirSync(out, {recursive: true});
      const b = await chromium.launch({headless: true, args: ['--no-sandbox']});
      const pages = [];
      for (let i = 0; i < urls.length; i++) {
        const url = urls[i], errors = [];
        const p = await b.newPage({viewport: {width: 1280, height: 800}});
        p.on('pageerror', e => errors.push(String(e && e.message || e).slice(0, 300)));
        let status = 0;
        try { const r = await p.goto(url, {waitUntil: 'load', timeout: 30000}); status = r ? r.status() : 0; }
        catch (e) { errors.push('load: ' + String(e && e.message || e).slice(0, 300)); }
        await p.waitForTimeout(800);
        const shot = path.join(out, i + '.jpg');
        try { fs.writeFileSync(shot, await p.screenshot({type: 'jpeg', quality: 70})); } catch (e) {}
        let changed = null;
        const ref = path.join(good, i + '.jpg');
        if (fs.existsSync(ref) && fs.existsSync(shot)) {
          const a = fs.readFileSync(ref).toString('base64'), c = fs.readFileSync(shot).toString('base64');
          changed = await p.evaluate(async ([a, c]) => {
            const load = s => new Promise(res => { const im = new Image(); im.onload = () => res(im); im.src = 'data:image/jpeg;base64,' + s; });
            const [x, y] = await Promise.all([load(a), load(c)]);
            const w = 320, h = 200, cv = document.createElement('canvas'); cv.width = w; cv.height = h;
            const g = cv.getContext('2d');
            g.drawImage(x, 0, 0, w, h); const d1 = g.getImageData(0, 0, w, h).data;
            g.drawImage(y, 0, 0, w, h); const d2 = g.getImageData(0, 0, w, h).data;
            let n = 0;
            for (let k = 0; k < d1.length; k += 4) {
              if (Math.abs(d1[k] - d2[k]) + Math.abs(d1[k + 1] - d2[k + 1]) + Math.abs(d1[k + 2] - d2[k + 2]) > 90) n++;
            }
            return n / (w * h);
          }, [a, c]);
        }
        await p.close();
        pages.push({url, status, errors, changed});
      }
      await b.close();
      const ok = pages.every(x => x.status > 0 && x.status < 400 && x.errors.length === 0 && (x.changed === null || x.changed <= LIMIT));
      fs.writeFileSync(path.join(out, 'result.json'), JSON.stringify({ok, pages}));
      console.log(ok ? '@@ok' : '@@problem');
    })().catch(e => { console.log('@@failed ' + String(e && e.message || e)); process.exit(0); });
    """#.replacingOccurrences(of: "LIMIT", with: String(changedLimit))

    /// Runs after a live deploy (from deploy.sh, with app.env loaded): check, keep the last good screenshots, push on a problem.
    static let runner = #"""
    #!/bin/bash
    # Deckhand site check after a deploy. Managed by the Deckhand app.
    A="$(cd "$(dirname "$0")" && pwd)"; . "$A/app.env"; ts="$1"
    [ -n "${CHECKS:-}" ] || exit 0
    BROWSER_ENV
    B="$HOME/.deckhand/browser"; [ -d "$B/node_modules/playwright" ] || { echo "$(date +%s) $ts - nobrowser" >> "$A/checks.log"; exit 0; }
    O="$A/checks/$ts"; mkdir -p "$O" "$A/checks/good"
    r=$(cd "$B" && NODE_PATH="$B/node_modules" timeout 300 node "$A/sitecheck.js" "$O" "$A/checks/good" $CHECKS 2>/dev/null | grep '^@@' | tail -n 1)
    case "$r" in
      @@ok) rm -f "$A/checks/good/"*.jpg; cp "$O/"*.jpg "$A/checks/good/" 2>/dev/null; st=ok ;;
      @@problem) st=problem ;;
      *) st=failed ;;
    esac
    echo "$(date +%s) $ts $st" >> "$A/checks.log"
    if [ "$st" = problem ] && [ -n "${TOPIC:-}" ]; then
      shot=$(ls "$O"/*.jpg 2>/dev/null | head -n 1)
      msg="Something looks wrong after the deploy of $NAME. Tap to see the check and roll back."
      if [ -n "$shot" ]; then curl -fsS -m 30 -T "$shot" -H "Filename: check.jpg" -H "Title: Site check: $NAME" -H "Message: $msg" -H "Priority: high" -H "Tags: warning" -H "Click: deckhand://deploy/${SERVER:-}/$NAME" "$TOPIC" >/dev/null 2>&1
      else curl -fsS -m 10 -H "Title: Site check: $NAME" -H "Priority: high" -H "Click: deckhand://deploy/${SERVER:-}/$NAME" -d "$msg" "$TOPIC" >/dev/null 2>&1; fi
    fi
    ls -1d "$A"/checks/2*/ 2>/dev/null | sort -r | tail -n +11 | xargs rm -rf 2>/dev/null
    exit 0
    """#.replacingOccurrences(of: "BROWSER_ENV", with: BrowserSetup.env)

    public struct Page: Sendable, Hashable, Identifiable {
        public var index: Int
        public var url: String
        public var status: Int
        public var errors: [String]
        /// Share of changed pixels against the last good screenshot; nil when there was none yet.
        public var changed: Double?
        public var id: Int { index }
        public var problem: Bool { status <= 0 || status >= 400 || !errors.isEmpty || (changed ?? 0) > SiteCheck.changedLimit }
    }

    public struct Result: Sendable, Hashable {
        public var stamp: String
        public var ok: Bool
        public var pages: [Page]
    }

    /// The latest check of an app: stamp line, then result.json.
    public static func latestCommand(_ app: String) -> String {
        let a = "\(Deploys.root)/\(app)"
        return #"d=$(ls -1d "A"/checks/2*/ 2>/dev/null | sort -r | head -n 1); [ -n "$d" ] || exit 0; echo "@@stamp $(basename "$d")"; cat "$d/result.json" 2>/dev/null"#
            .replacingOccurrences(of: "\"A\"", with: "\"\(a)\"")
    }

    public static func parseLatest(_ out: String) -> Result? {
        let lines = out.split(separator: "\n", maxSplits: 1).map(String.init)
        guard lines.count == 2, lines[0].hasPrefix("@@stamp "), let json = try? JSONValue.parse(lines[1]) else { return nil }
        let pages = (json["pages"]?.arrayValue ?? []).enumerated().map { i, p in
            Page(index: i, url: p["url"]?.stringValue ?? "", status: p["status"]?.intValue ?? 0,
                 errors: (p["errors"]?.arrayValue ?? []).compactMap(\.stringValue), changed: p["changed"]?.doubleValue)
        }
        return Result(stamp: String(lines[0].dropFirst(8)), ok: json["ok"]?.boolValue ?? false, pages: pages)
    }

    /// A screenshot of a check (base64 JPEG).
    public static func screenshotCommand(_ app: String, stamp: String, index: Int) -> String {
        "base64 < \(Deploys.root)/\(app)/checks/\(stamp.filter { $0.isNumber || $0 == "-" })/\(index).jpg 2>/dev/null | tr -d '\\n'"
    }

    /// Takes a check's screenshots as the new reference (an intended change of the look).
    public static func acceptCommand(_ app: String, stamp: String) -> String {
        let a = "\(Deploys.root)/\(app)"
        let s = stamp.filter { $0.isNumber || $0 == "-" }
        return "rm -f \(a)/checks/good/*.jpg; mkdir -p \(a)/checks/good && cp \(a)/checks/\(s)/*.jpg \(a)/checks/good/ && echo @@ok"
    }

    /// Runs a check now (detached), against the live release.
    public static func runNowCommand(_ app: String) -> String {
        "nohup \(Deploys.root)/\(app)/sitecheck.sh \"$(date -u +%Y%m%d-%H%M%S)\" >/dev/null 2>&1 < /dev/null & echo @@started"
    }

    /// Cleaned page list (http/https only, at most 8, no spaces).
    public static func pages(_ text: String) -> [String] {
        var out: [String] = []
        for p in text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "," }).map(String.init) {
            guard let u = URL(string: p), ["http", "https"].contains(u.scheme ?? ""), u.host != nil, !p.contains("'"), !out.contains(p) else { continue }
            out.append(p)
            if out.count == 8 { break }
        }
        return out
    }
}
