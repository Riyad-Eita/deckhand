import Foundation

/// Other platforms connected on a server the way GitHub is: the token is checked from the app, then handed to the
/// server over stdin (never in a command line) and kept there in private files the tools already read.
/// - GitLab: a git credential helper for gitlab.com (and `glab` when it's installed), so git push/pull just work.
/// - Docker Hub: `docker login --password-stdin`.
/// - Vercel and Cloudflare: `VERCEL_TOKEN` / `CLOUDFLARE_API_TOKEN` in a private env file every login shell loads,
///   for their CLIs and the agents.
public enum PlatformLogins {
    public enum Platform: String, CaseIterable, Sendable, Identifiable {
        case gitlab, dockerHub, vercel, cloudflare
        public var id: String { rawValue }
        public var displayName: String {
            switch self {
            case .gitlab: "GitLab"
            case .dockerHub: "Docker Hub"
            case .vercel: "Vercel"
            case .cloudflare: "Cloudflare"
            }
        }
        public var tokenPage: URL {
            switch self {
            case .gitlab: URL(string: "https://gitlab.com/-/user_settings/personal_access_tokens")!
            case .dockerHub: URL(string: "https://app.docker.com/settings/personal-access-tokens")!
            case .vercel: URL(string: "https://vercel.com/account/tokens")!
            case .cloudflare: URL(string: "https://dash.cloudflare.com/profile/api-tokens")!
            }
        }
        /// Docker Hub logs in with a user name and a token.
        public var needsUser: Bool { self == .dockerHub }
    }

    static let dir = "$HOME/.config/deckhand"
    static let envFile = "$HOME/.config/deckhand/platforms.env"

    /// A token as the tools take it: no spaces, quotes or line breaks.
    public static func validToken(_ t: String) -> Bool {
        t.count >= 16 && t.count <= 400 && t.range(of: #"^[A-Za-z0-9_\-.:=+/]+$"#, options: .regularExpression) != nil
    }

    public static func validUser(_ u: String) -> Bool {
        u.range(of: "^[a-z0-9][a-z0-9_.-]{1,62}$", options: .regularExpression) != nil
    }

    // MARK: Checking the token (from the app)

    public static func checkRequest(_ p: Platform, token: String, user: String = "") -> URLRequest {
        var r: URLRequest
        switch p {
        case .gitlab:
            r = URLRequest(url: URL(string: "https://gitlab.com/api/v4/user")!)
            r.setValue(token, forHTTPHeaderField: "PRIVATE-TOKEN")
        case .dockerHub:
            r = URLRequest(url: URL(string: "https://hub.docker.com/v2/users/login")!)
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = Data(JSONValue.object(["username": .string(user), "password": .string(token)]).jsonString().utf8)
        case .vercel:
            r = URLRequest(url: URL(string: "https://api.vercel.com/v2/user")!)
            r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        case .cloudflare:
            r = URLRequest(url: URL(string: "https://api.cloudflare.com/client/v4/user/tokens/verify")!)
            r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        r.timeoutInterval = 20
        return r
    }

    /// The account name the platform reports, or nil when it refused the token.
    public static func checkAnswer(_ p: Platform, status: Int, data: Data) -> String? {
        guard (200..<300).contains(status), let j = try? JSONValue.parse(data) else { return nil }
        switch p {
        case .gitlab: return j["username"]?.stringValue
        case .dockerHub: return j["token"]?.stringValue != nil ? "" : nil
        case .vercel: return j["user"]?["username"]?.stringValue ?? j["user"]?["email"]?.stringValue
        case .cloudflare: return j["result"]?["status"]?.stringValue == "active" ? "" : nil
        }
    }

    // MARK: On the server

    /// Reads the token from the first stdin line and stores it. Prints `@@ok` or `@@failed <why>`.
    public static func saveCommand(_ p: Platform, user: String = "") -> String? {
        let head = "umask 077; mkdir -p \(dir); chmod 700 \(dir); IFS= read -r T"
        switch p {
        case .gitlab:
            return head + """

            printf '%s' "$T" > \(dir)/gitlab-token; T=
            cat > \(dir)/git-credential-gitlab <<'EOF'
            #!/bin/sh
            [ "$1" = get ] || exit 0
            echo username=oauth2
            printf 'password=%s\\n' "$(cat "$HOME/.config/deckhand/gitlab-token")"
            EOF
            chmod 700 \(dir)/git-credential-gitlab
            git config --global --replace-all credential.https://gitlab.com.helper "!$HOME/.config/deckhand/git-credential-gitlab" && echo '@@git'
            if command -v glab >/dev/null 2>&1; then glab auth login --hostname gitlab.com --stdin < \(dir)/gitlab-token >/dev/null 2>&1 && echo '@@glab'; fi
            echo '@@ok'
            """
        case .dockerHub:
            guard validUser(user) else { return nil }
            return head + """

            command -v docker >/dev/null 2>&1 || { echo '@@failed docker is not installed'; exit 0; }
            if printf '%s\\n' "$T" | docker login --username \(user) --password-stdin >/dev/null 2>"\(dir)/docker.err"; then echo '@@ok'; else echo "@@failed $(tail -n 1 "\(dir)/docker.err")"; fi
            T=; rm -f "\(dir)/docker.err"
            """
        case .vercel, .cloudflare:
            let name = p == .vercel ? "VERCEL_TOKEN" : "CLOUDFLARE_API_TOKEN"
            return head + """

            F=\(envFile); touch "$F"; chmod 600 "$F"
            grep -v '^export \(name)=' "$F" > "$F.tmp" 2>/dev/null; printf 'export \(name)=%s\\n' "$T" >> "$F.tmp"; mv "$F.tmp" "$F"; T=
            L='[ -f "$HOME/.config/deckhand/platforms.env" ] && . "$HOME/.config/deckhand/platforms.env"'
            for rc in "$HOME/.profile" "$HOME/.bashrc" "$HOME/.zshrc"; do
              [ -f "$rc" ] || [ "$rc" = "$HOME/.profile" ] || continue
              grep -qF 'deckhand/platforms.env' "$rc" 2>/dev/null || printf '\\n%s\\n' "$L" >> "$rc"
            done
            echo '@@ok'
            """
        }
    }

    public static func removeCommand(_ p: Platform) -> String {
        switch p {
        case .gitlab:
            return "git config --global --unset-all credential.https://gitlab.com.helper 2>/dev/null; command -v glab >/dev/null 2>&1 && glab auth logout --hostname gitlab.com >/dev/null 2>&1; rm -f \(dir)/gitlab-token \(dir)/git-credential-gitlab; echo '@@ok'"
        case .dockerHub:
            return "command -v docker >/dev/null 2>&1 && docker logout >/dev/null 2>&1; echo '@@ok'"
        case .vercel, .cloudflare:
            let name = p == .vercel ? "VERCEL_TOKEN" : "CLOUDFLARE_API_TOKEN"
            return "F=\(envFile); [ -f \"$F\" ] && { grep -v '^export \(name)=' \"$F\" > \"$F.tmp\"; mv \"$F.tmp\" \"$F\"; chmod 600 \"$F\"; }; echo '@@ok'"
        }
    }

    /// One line per platform: `@@<platform> yes|no`.
    public static let statusCommand = """
    D=\(dir)
    if [ -s "$D/gitlab-token" ] && git config --global --get credential.https://gitlab.com.helper >/dev/null 2>&1; then echo '@@gitlab yes'; else echo '@@gitlab no'; fi
    if grep -q 'index.docker.io' "$HOME/.docker/config.json" 2>/dev/null; then echo '@@dockerHub yes'; else echo '@@dockerHub no'; fi
    if grep -q '^export VERCEL_TOKEN=' "\(envFile)" 2>/dev/null; then echo '@@vercel yes'; else echo '@@vercel no'; fi
    if grep -q '^export CLOUDFLARE_API_TOKEN=' "\(envFile)" 2>/dev/null; then echo '@@cloudflare yes'; else echo '@@cloudflare no'; fi
    """

    public static func parseStatus(_ output: String) -> Set<Platform> {
        Set(output.split(separator: "\n").compactMap { line -> Platform? in
            let f = line.split(separator: " ")
            guard f.count == 2, f[0].hasPrefix("@@"), f[1] == "yes" else { return nil }
            return Platform(rawValue: String(f[0].dropFirst(2)))
        })
    }
}
