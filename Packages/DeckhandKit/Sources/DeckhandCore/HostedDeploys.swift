import Foundation

/// Deploys on hosted platforms — Vercel, Netlify, Cloudflare Pages — with the user's own token: projects, recent
/// deployments with their state and preview URL, a new deployment, and the build log where the platform offers one.
public enum HostedDeploys {
    public enum Platform: String, Sendable, CaseIterable, Identifiable, Codable {
        case vercel, netlify, cloudflare
        public var id: String { rawValue }
        public var displayName: String {
            switch self {
            case .vercel: "Vercel"
            case .netlify: "Netlify"
            case .cloudflare: "Cloudflare Pages"
            }
        }
        public var tokenPage: URL {
            switch self {
            case .vercel: URL(string: "https://vercel.com/account/tokens")!
            case .netlify: URL(string: "https://app.netlify.com/user/applications#personal-access-tokens")!
            case .cloudflare: URL(string: "https://dash.cloudflare.com/profile/api-tokens")!
            }
        }
        public var keychainAccount: String { "hosted.\(rawValue)" }
    }

    public struct Project: Sendable, Hashable, Identifiable {
        public var id: String
        public var name: String
        /// The production address, when the platform says.
        public var url: URL?
        /// Cloudflare: the branch production deploys come from.
        public var productionBranch: String?
        public init(id: String, name: String, url: URL? = nil, productionBranch: String? = nil) {
            self.id = id; self.name = name; self.url = url; self.productionBranch = productionBranch
        }
    }

    public struct Deployment: Sendable, Hashable, Identifiable {
        public enum State: String, Sendable { case queued, building, ready, failed, canceled }
        public var id: String
        public var state: State
        /// The deployment's own (preview) address.
        public var url: URL?
        public var production: Bool
        public var branch: String?
        public var message: String?
        public var created: Date?
        /// Where the platform shows this deployment (its dashboard).
        public var dashboard: URL?
        /// The platform's reason when it failed (Netlify).
        public var error: String?

        public var isRunning: Bool { state == .queued || state == .building }
    }

    public struct Failure: LocalizedError, Sendable, Equatable {
        public var message: String
        public init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    public struct Client: Sendable {
        public var platform: Platform
        var token: String
        /// Vercel: a team's id (projects of that team); Cloudflare: the account id (found from the token when empty).
        public var scope: String
        var send: CloudSend

        public init(platform: Platform, token: String, scope: String = "", send: @escaping CloudSend) {
            self.platform = platform; self.token = token; self.scope = scope; self.send = send
        }

        var base: String {
            switch platform {
            case .vercel: "https://api.vercel.com"
            case .netlify: "https://api.netlify.com/api/v1"
            case .cloudflare: "https://api.cloudflare.com/client/v4"
            }
        }

        func request(_ path: String, method: String = "GET", json: JSONValue? = nil, form: [String: String]? = nil) -> URLRequest {
            var p = path
            if platform == .vercel, !scope.isEmpty { p += (p.contains("?") ? "&" : "?") + "teamId=" + (scope.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+#"))) ?? "") }
            var r = URLRequest(url: URL(string: base + p)!, timeoutInterval: 30)
            r.httpMethod = method
            r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            r.setValue("Deckhand", forHTTPHeaderField: "User-Agent")
            if let json { r.setValue("application/json", forHTTPHeaderField: "Content-Type"); r.httpBody = Data(json.jsonString().utf8) }
            if let form {
                let boundary = "deckhand-\(UUID().uuidString)"
                r.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
                var body = ""
                for (k, v) in form.sorted(by: { $0.key < $1.key }) {
                    body += "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(k)\"\r\n\r\n\(v)\r\n"
                }
                r.httpBody = Data((body + "--\(boundary)--\r\n").utf8)
            }
            return r
        }

        func call(_ r: URLRequest) async throws -> JSONValue {
            let (data, status) = try await send(r)
            let json = (try? JSONValue.parse(data)) ?? .null
            guard (200..<300).contains(status) else {
                let detail = json["error"]?["message"]?.stringValue ?? json["message"]?.stringValue
                    ?? json["errors"]?.arrayValue?.first?["message"]?.stringValue
                if status == 401 || status == 403 {
                    throw Failure(String(localized: "\(platform.displayName) didn't accept the token.") + (detail.map { " (\($0))" } ?? ""))
                }
                if status == 429 { throw Failure(String(localized: "\(platform.displayName) is rate limiting. Try again in a minute.")) }
                throw Failure(detail ?? String(localized: "\(platform.displayName) answered with status \(status)."))
            }
            return json
        }

        /// Checks the token; for Cloudflare it also finds the account id. Returns the client to keep.
        public func connect() async throws -> Client {
            switch platform {
            case .vercel: _ = try await call(request("/v2/user")); return self
            case .netlify: _ = try await call(request("/user")); return self
            case .cloudflare:
                if !scope.isEmpty { _ = try await call(request("/accounts/\(scope)/pages/projects")); return self }
                let accounts = try await call(request("/accounts"))["result"]?.arrayValue ?? []
                guard let id = accounts.first?["id"]?.stringValue else {
                    throw Failure(String(localized: "The token can't see any Cloudflare account. Give it Account → Cloudflare Pages access."))
                }
                var c = self; c.scope = id
                return c
            }
        }

        public func projects() async throws -> [Project] {
            switch platform {
            case .vercel: return HostedDeploys.parseVercelProjects(try await call(request("/v10/projects?limit=100")))
            case .netlify: return HostedDeploys.parseNetlifySites(try await call(request("/sites?per_page=100")))
            case .cloudflare: return HostedDeploys.parseCloudflareProjects(try await call(request("/accounts/\(scope)/pages/projects")))
            }
        }

        public func deployments(_ p: Project) async throws -> [Deployment] {
            switch platform {
            case .vercel: return HostedDeploys.parseVercelDeployments(try await call(request("/v7/deployments?projectId=\(enc(p.id))&limit=20")), team: scope)
            case .netlify: return HostedDeploys.parseNetlifyDeploys(try await call(request("/sites/\(enc(p.id))/deploys?per_page=20")))
            case .cloudflare: return HostedDeploys.parseCloudflareDeployments(try await call(request("/accounts/\(scope)/pages/projects/\(enc(p.name))/deployments")), account: scope, project: p.name)
            }
        }

        /// Starts a new deployment: Vercel redeploys `from` (the newest production one when nil), Netlify starts a
        /// build, Cloudflare builds the production branch again.
        public func deploy(_ p: Project, from: Deployment?) async throws {
            switch platform {
            case .vercel:
                guard let source = from else { throw Failure(String(localized: "Deploy once from Git or the CLI first; then it can be redeployed from here.")) }
                var body: [String: JSONValue] = ["name": .string(p.name), "deploymentId": .string(source.id)]
                if source.production { body["target"] = "production" }
                _ = try await call(request("/v13/deployments", method: "POST", json: .object(body)))
            case .netlify:
                _ = try await call(request("/sites/\(enc(p.id))/builds", method: "POST", json: .object([:])))
            case .cloudflare:
                _ = try await call(request("/accounts/\(scope)/pages/projects/\(enc(p.name))/deployments", method: "POST",
                                           form: p.productionBranch.map { ["branch": $0] } ?? [:]))
            }
        }

        /// The build log, or nil when the platform has none over its API (Netlify: see the dashboard).
        public func log(_ p: Project, _ d: Deployment) async throws -> [String]? {
            switch platform {
            case .vercel:
                return HostedDeploys.parseVercelEvents(try await call(request("/v3/deployments/\(enc(d.id))/events?limit=-1")))
            case .netlify:
                return nil
            case .cloudflare:
                let j = try await call(request("/accounts/\(scope)/pages/projects/\(enc(p.name))/deployments/\(enc(d.id))/history/logs"))
                return ((j["result"] ?? j)["data"]?.arrayValue ?? []).compactMap { $0["line"]?.stringValue }
            }
        }

        func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))) ?? s }
    }

    // MARK: Parsing

    static func https(_ host: String?) -> URL? {
        guard let h = host, !h.isEmpty else { return nil }
        return URL(string: h.hasPrefix("http") ? h : "https://" + h)
    }

    static func date(_ v: JSONValue?) -> Date? {
        if let ms = v?.doubleValue { return Date(timeIntervalSince1970: ms / 1000) }
        guard let s = v?.stringValue else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }

    static func parseVercelProjects(_ j: JSONValue) -> [Project] {
        (j["projects"]?.arrayValue ?? []).compactMap { p in
            guard let id = p["id"]?.stringValue, let name = p["name"]?.stringValue else { return nil }
            let alias = p["targets"]?["production"]?["alias"]?.arrayValue?.first?.stringValue
            return Project(id: id, name: name, url: https(alias))
        }
    }

    static func vercelState(_ s: String?) -> Deployment.State {
        switch s {
        case "READY": .ready
        case "ERROR", "DELETED": .failed
        case "CANCELED": .canceled
        case "BUILDING": .building
        default: .queued   // QUEUED, INITIALIZING, BLOCKED
        }
    }

    static func parseVercelDeployments(_ j: JSONValue, team: String) -> [Deployment] {
        (j["deployments"]?.arrayValue ?? []).compactMap { d in
            guard let id = d["uid"]?.stringValue ?? d["id"]?.stringValue else { return nil }
            let meta = d["meta"]?.objectValue ?? [:]
            func metaValue(_ suffix: String) -> String? {
                meta.first { $0.key.hasSuffix(suffix) && $0.value.stringValue?.isEmpty == false }?.value.stringValue
            }
            return Deployment(id: id, state: vercelState(d["readyState"]?.stringValue ?? d["state"]?.stringValue), url: https(d["url"]?.stringValue),
                              production: d["target"]?.stringValue == "production", branch: metaValue("CommitRef"),
                              message: metaValue("CommitMessage").map { firstLine($0) }, created: date(d["created"] ?? d["createdAt"]),
                              dashboard: d["inspectorUrl"]?.stringValue.flatMap(URL.init(string:)), error: nil)
        }
    }

    static func parseVercelEvents(_ j: JSONValue) -> [String] {
        (j.arrayValue ?? []).compactMap { e in
            guard ["stdout", "stderr", "command", "fatal", "exit"].contains(e["type"]?.stringValue ?? "") else { return nil }
            return e["text"]?.stringValue ?? e["payload"]?["text"]?.stringValue
        }
    }

    static func parseNetlifySites(_ j: JSONValue) -> [Project] {
        (j.arrayValue ?? []).compactMap { s in
            guard let id = s["id"]?.stringValue ?? s["site_id"]?.stringValue, let name = s["name"]?.stringValue else { return nil }
            return Project(id: id, name: name, url: https(s["ssl_url"]?.stringValue ?? s["url"]?.stringValue))
        }
    }

    static func netlifyState(_ s: String?) -> Deployment.State {
        switch s {
        case "ready": .ready
        case "error", "rejected": .failed
        case "new", "pending_review", "accepted", "enqueued": .queued
        default: .building   // building, uploading, uploaded, preparing, prepared, processing, processed, retrying
        }
    }

    static func parseNetlifyDeploys(_ j: JSONValue) -> [Deployment] {
        (j.arrayValue ?? []).compactMap { d in
            guard let id = d["id"]?.stringValue else { return nil }
            let error = d["error_message"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
            let admin = d["admin_url"]?.stringValue.map { $0 + "/deploys/" + id }
            return Deployment(id: id, state: d["state"]?.stringValue == "error" && error?.lowercased().contains("canceled") == true ? .canceled : netlifyState(d["state"]?.stringValue),
                              url: https(d["deploy_ssl_url"]?.stringValue ?? d["deploy_url"]?.stringValue),
                              production: d["context"]?.stringValue == "production", branch: d["branch"]?.stringValue,
                              message: d["title"]?.stringValue.map { firstLine($0) }, created: date(d["created_at"]),
                              dashboard: admin.flatMap(URL.init(string:)), error: error)
        }
    }

    static func parseCloudflareProjects(_ j: JSONValue) -> [Project] {
        (j["result"]?.arrayValue ?? []).compactMap { p in
            guard let name = p["name"]?.stringValue else { return nil }
            let domain = p["domains"]?.arrayValue?.first?.stringValue ?? p["subdomain"]?.stringValue
            return Project(id: p["id"]?.stringValue ?? name, name: name, url: https(domain),
                           productionBranch: p["production_branch"]?.stringValue ?? p["source"]?["config"]?["production_branch"]?.stringValue)
        }
    }

    static func cloudflareState(_ stage: JSONValue?) -> Deployment.State {
        let name = stage?["name"]?.stringValue, status = stage?["status"]?.stringValue
        switch status {
        case "failure": return .failed
        case "canceled": return .canceled
        case "success": return name == "deploy" ? .ready : .building
        case "skipped": return .canceled
        default: return name == "queued" ? .queued : .building
        }
    }

    static func parseCloudflareDeployments(_ j: JSONValue, account: String, project: String) -> [Deployment] {
        (j["result"]?.arrayValue ?? []).compactMap { d in
            guard let id = d["id"]?.stringValue else { return nil }
            let meta = d["deployment_trigger"]?["metadata"]
            return Deployment(id: id, state: cloudflareState(d["latest_stage"]), url: https(d["url"]?.stringValue),
                              production: d["environment"]?.stringValue == "production", branch: meta?["branch"]?.stringValue,
                              message: meta?["commit_message"]?.stringValue.map { firstLine($0) }, created: date(d["created_on"]),
                              dashboard: URL(string: "https://dash.cloudflare.com/\(account)/pages/view/\(project)/\(id)"), error: nil)
        }
    }

    static func firstLine(_ s: String) -> String {
        String(s.split(separator: "\n", omittingEmptySubsequences: true).first ?? "").trimmingCharacters(in: .whitespaces)
    }
}
