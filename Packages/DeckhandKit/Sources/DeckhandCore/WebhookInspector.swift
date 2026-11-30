import Foundation

/// A temporary webhook endpoint on the user's own server: a small Python server that answers only under a random
/// secret path, logs every request (method, path, headers, body) and stops by itself after an hour. Requests can be
/// replayed to a local service on the server.
public enum WebhookInspector {
    public static let dir = "~/.deckhand/webhooks"

    public struct Request: Sendable, Hashable, Identifiable {
        public var id: Int
        public var time: Date
        public var method: String
        public var path: String
        public var query: String
        public var headers: [(String, String)]
        /// Body as text when it's UTF-8, else nil (see `bodyBase64`).
        public var body: String?
        public var bodyBase64: String
        public var size: Int
        public static func == (a: Request, b: Request) -> Bool { a.id == b.id && a.time == b.time }
        public func hash(into h: inout Hasher) { h.combine(id); h.combine(time) }
        public func header(_ name: String) -> String? { headers.first { $0.0.caseInsensitiveCompare(name) == .orderedSame }?.1 }
    }

    /// Path tokens are 24 lowercase hex characters.
    public static func makeToken() -> String { (0..<12).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined() }
    static func valid(token: String) -> Bool { token.count == 24 && token.allSatisfy { $0.isHexDigit && !$0.isUppercase } }

    /// The server program (python3, standard library only).
    static let program = #"""
    import base64, http.server, json, os, sys, time
    port, token, log = int(sys.argv[1]), sys.argv[2], sys.argv[3]
    prefix = "/" + token
    class H(http.server.BaseHTTPRequestHandler):
        def handle_any(self):
            path, _, query = self.path.partition("?")
            if path != prefix and not path.startswith(prefix + "/"):
                self.send_response(404); self.end_headers(); return
            n = int(self.headers.get("Content-Length") or 0)
            body = self.rfile.read(min(n, 262144)) if n else b""
            entry = {"t": time.time(), "m": self.command, "p": path[len(prefix):] or "/", "q": query,
                     "h": [[k, v] for k, v in self.headers.items()], "b": base64.b64encode(body).decode(), "n": n}
            with open(log, "a") as f: f.write(json.dumps(entry) + "\n")
            self.send_response(200); self.send_header("Content-Type", "text/plain"); self.end_headers(); self.wfile.write(b"ok\n")
        do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = do_HEAD = do_OPTIONS = handle_any
        def log_message(self, *a): pass
    server = http.server.ThreadingHTTPServer(("0.0.0.0", port), H)
    open(log + ".ready", "w").close()   # listening: the start command waits for this file
    server.serve_forever()
    """#

    /// Starts the endpoint (no root). Prints `@@started` or `@@busy` when the port is taken.
    public static func startCommand(port: Int, token: String) -> String? {
        guard valid(token: token), (1024...65535).contains(port) else { return nil }
        let b64 = Data(program.utf8).base64EncodedString()
        return """
        D=\(dir); mkdir -p $D && chmod 700 $D
        open() { python3 -c "import socket,sys; s=socket.socket(); s.settimeout(0.5); sys.exit(0 if s.connect_ex(('127.0.0.1',\(port)))==0 else 1)"; }
        if open; then echo @@busy; exit 0; fi
        printf %s '\(b64)' | base64 -d > $D/inspector.py
        : > $D/\(token).jsonl; rm -f $D/\(token).jsonl.ready
        T=$(command -v timeout >/dev/null 2>&1 && echo "timeout 3600" || echo "")
        nohup $T python3 $D/inspector.py \(port) \(token) $D/\(token).jsonl >/dev/null 2>$D/\(token).err </dev/null &
        P=$!; echo $P > $D/\(token).pid
        # The program writes .ready once it listens (a file check is cheap; starting python per probe is not).
        for i in $(seq 1 300); do [ -e $D/\(token).jsonl.ready ] && { echo @@started; exit 0; }; kill -0 $P 2>/dev/null || break; sleep 0.2; done
        echo @@failed; tail -c 600 $D/\(token).err 2>/dev/null
        """
    }

    /// Prints `@@running` or `@@stopped`, then the log lines after `skip`.
    public static func readCommand(token: String, skip: Int) -> String? {
        guard valid(token: token) else { return nil }
        return """
        D=\(dir); P=$(cat $D/\(token).pid 2>/dev/null)
        if [ -n "$P" ] && kill -0 "$P" 2>/dev/null; then echo @@running; else echo @@stopped; fi
        tail -n +\(skip + 1) $D/\(token).jsonl 2>/dev/null
        """
    }

    public static func stopCommand(token: String) -> String? {
        guard valid(token: token) else { return nil }
        return "D=\(dir); P=$(cat $D/\(token).pid 2>/dev/null); [ -n \"$P\" ] && kill \"$P\" 2>/dev/null; pkill -f \"inspector.py [0-9]* \(token)\" 2>/dev/null; rm -f $D/\(token).pid $D/\(token).jsonl $D/\(token).jsonl.ready $D/\(token).err; echo @@stopped"
    }

    public struct Read: Sendable { public var running: Bool; public var requests: [Request] }

    public static func parse(_ output: String, firstID: Int) -> Read {
        var r = Read(running: output.contains("@@running"), requests: [])
        var id = firstID
        for line in output.split(separator: "\n") where line.hasPrefix("{") {
            guard let j = try? JSONValue.parse(String(line)) else { continue }
            let b64 = j["b"]?.stringValue ?? ""
            let data = Data(base64Encoded: b64) ?? Data()
            let headers = (j["h"]?.arrayValue ?? []).compactMap { p -> (String, String)? in
                guard let a = p.arrayValue, a.count == 2, let k = a[0].stringValue, let v = a[1].stringValue else { return nil }
                return (k, v)
            }
            r.requests.append(Request(id: id, time: Date(timeIntervalSince1970: j["t"]?.doubleValue ?? 0), method: j["m"]?.stringValue ?? "",
                                      path: j["p"]?.stringValue ?? "/", query: j["q"]?.stringValue ?? "", headers: headers,
                                      body: String(data: data, encoding: .utf8), bodyBase64: b64, size: j["n"]?.intValue ?? data.count))
            id += 1
        }
        return r
    }

    /// Body as pretty JSON when it is JSON, else as it came.
    public static func pretty(_ body: String) -> String {
        guard let d = body.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d),
              let p = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return body }
        return String(decoding: p, as: UTF8.self)
    }

    static let skipHeaders: Set<String> = ["host", "content-length", "connection", "accept-encoding", "transfer-encoding"]

    /// Sends the request again to a URL on the server (e.g. http://127.0.0.1:3000/hooks). Prints `replay-code <status>`
    /// (curl reads a `-w` value that starts with `@` from a file, so the marker can't be `@@…`).
    public static func replayCommand(_ r: Request, to url: String) -> String? {
        guard let u = URL(string: url), let scheme = u.scheme, ["http", "https"].contains(scheme), u.host != nil,
              r.method.allSatisfy(\.isLetter), !r.method.isEmpty else { return nil }
        let headers = r.headers.filter { !skipHeaders.contains($0.0.lowercased()) }
            .map { "-H \(ShellQuote.quote("\($0.0): \($0.1)"))" }.joined(separator: " ")
        return "printf %s \(ShellQuote.quote(r.bodyBase64)) | base64 -d | curl -sS -m 20 -o /dev/null -w 'replay-code %{http_code}\\n' -X \(r.method) \(headers) --data-binary @- \(ShellQuote.quote(url))"
    }

    public static func replayCode(_ output: String) -> Int? {
        output.split(separator: "\n").first { $0.hasPrefix("replay-code ") }.flatMap { Int($0.dropFirst(12)) }
    }
}
