import Foundation

/// Servers in the iOS Files app: what the app shares with its File Provider extension, and the path rules both use.
/// Only servers the user turns on are shared. Their login goes into the app group's keychain (readable by the
/// extension without Face ID — the user is told), the rest into a JSON file in the app group.
public enum FilesDomain {
    public static let appGroup = "group.de.fs223.deckhand"
    static let fileName = "files-servers.json"

    public struct SharedServer: Codable, Sendable, Hashable, Identifiable {
        public var id: String
        public var name: String
        public var host: String
        public var port: Int
        public var user: String
        /// true: the secret is a password; false: a private key (OpenSSH format).
        public var password: Bool
        /// The pinned host key (`ssh-ed25519 AAAA…`); the extension refuses any other.
        public var hostKey: String?
        /// The folder shown as the top level, absolute (usually the home folder).
        public var root: String

        public init(id: String, name: String, host: String, port: Int, user: String, password: Bool, hostKey: String?, root: String) {
            self.id = id; self.name = name; self.host = host; self.port = port; self.user = user
            self.password = password; self.hostKey = hostKey; self.root = root
        }
    }

    /// Keychain account of a shared server's secret (and `.passphrase` for a key's passphrase).
    public static func secretAccount(_ id: String) -> String { "files.\(id)" }

    public static func storeURL(in container: URL) -> URL { container.appendingPathComponent(fileName) }

    public static func load(from container: URL) -> [SharedServer] {
        guard let data = try? Data(contentsOf: storeURL(in: container)) else { return [] }
        return (try? JSONDecoder().decode([SharedServer].self, from: data)) ?? []
    }

    public static func save(_ servers: [SharedServer], to container: URL) throws {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]
        try e.encode(servers).write(to: storeURL(in: container), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // MARK: Paths (absolute, normalized; identifiers in the extension are these paths)

    /// An absolute path without `.`/`..` segments, NULs or newlines.
    public static func isValidPath(_ p: String) -> Bool {
        guard p.hasPrefix("/"), !p.contains("\0"), !p.contains("\n") else { return false }
        return !p.split(separator: "/").contains { $0 == "." || $0 == ".." }
    }

    public static func join(_ folder: String, _ name: String) -> String {
        folder == "/" ? "/" + name : (folder.hasSuffix("/") ? folder + name : folder + "/" + name)
    }

    public static func parent(_ path: String) -> String {
        guard let i = path.lastIndex(of: "/"), path != "/" else { return "/" }
        let p = String(path[..<i])
        return p.isEmpty ? "/" : p
    }

    public static func name(_ path: String) -> String { path.split(separator: "/").last.map(String.init) ?? "/" }

    /// The name for a version that couldn't be saved over a newer one: `notes (conflict).txt`, then
    /// `notes (conflict 2).txt` … (`attempt` counts from 1). Hidden files and names without an extension keep it whole.
    public static func conflictName(_ name: String, attempt: Int = 1) -> String {
        let tag = attempt <= 1 ? " (conflict)" : " (conflict \(attempt))"
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return name + tag }
        return String(name[..<dot]) + tag + String(name[dot...])
    }

    /// `path` is `root` or inside it.
    public static func isInside(_ path: String, root: String) -> Bool {
        path == root || path.hasPrefix(root == "/" ? "/" : root + "/")
    }

    /// One entry, in the same record format as a folder listing.
    public static func infoCommand(_ path: String) -> String? {
        guard isValidPath(path), path != "/" else { return path == "/" ? RemoteFiles.listCommand("/") : nil }
        let parent = ShellQuote.quote(parent(path)), name = ShellQuote.quote("./" + name(path))
        return "cd -- \(parent) && pwd -P && { [ -w . ] && echo rw || echo ro; } && "
            + "find \(name) -maxdepth 0 -printf '%y/%Y/%s/%T@/%m/%f/%l\\0' 2>/dev/null"
    }

    public static func parseInfo(_ output: String) -> RemoteFile? { RemoteFiles.parse(output)?.entries.first }

    /// Changes when the file does: size and modification time.
    public static func version(_ f: RemoteFile) -> String { "\(f.size)-\(Int(f.modified.timeIntervalSince1970 * 1000))" }

    /// Moves or renames, never over an existing item. Prints `@@exists` when the target is taken.
    public static func moveCommand(from: String, to: String) -> String? {
        guard isValidPath(from), isValidPath(to), from != "/", !RemoteFiles.isProtected(from) else { return nil }
        let t = ShellQuote.quote(to)
        return "if [ -e \(t) ] || [ -L \(t) ]; then echo '@@exists'; else mv -- \(ShellQuote.quote(from)) \(t) && echo '@@ok'; fi"
    }

    /// The absolute home folder (the default top level).
    public static let homeCommand = "cd ~ && pwd -P"
}
