import DeckhandCore
import DeckhandSSH
import FileProvider
import Foundation

/// The extension's link to one shared server: one SSH connection, opened on first use and again after a drop.
/// It only ever trusts the host key the app pinned, and never leaves the shared root folder.
actor RemoteSession {
    enum Failure: Error {
        /// The server isn't shared (any more), has no pinned host key, or its login is gone.
        case notShared
        case missing
        case exists
        case refused(String)
    }

    private let server: FilesDomain.SharedServer?
    private var connection: SSHConnection?

    init(server: FilesDomain.SharedServer?) { self.server = server }

    func close() async {
        await connection?.disconnect()
        connection = nil
    }

    // MARK: Identifiers ↔ paths

    private func shared() throws -> FilesDomain.SharedServer {
        guard let server else { throw Failure.notShared }
        return server
    }

    /// The absolute path behind an identifier; the root container is the shared root folder.
    func path(_ id: NSFileProviderItemIdentifier) throws -> String {
        let root = try shared().root
        if id == .rootContainer { return root }
        let p = id.rawValue
        guard FilesDomain.isValidPath(p), FilesDomain.isInside(p, root: root) else { throw Failure.missing }
        return p
    }

    private func identifier(_ path: String, root: String) -> NSFileProviderItemIdentifier {
        path == root ? .rootContainer : NSFileProviderItemIdentifier(path)
    }

    private func makeItem(_ file: RemoteFile, at path: String, parentWritable: Bool) throws -> FileProviderItem {
        let root = try shared().root
        return FileProviderItem(file: file, path: path, identifier: identifier(path, root: root),
                                parent: identifier(FilesDomain.parent(path), root: root),
                                isRoot: path == root, parentWritable: parentWritable)
    }

    // MARK: Reading

    func item(_ id: NSFileProviderItemIdentifier) async throws -> FileProviderItem {
        try await item(at: path(id))
    }

    func item(at path: String) async throws -> FileProviderItem {
        let server = try shared()
        if path == server.root {
            let root = RemoteFile(name: server.name, kind: .folder, opensAsFolder: true, size: 0, modified: .distantPast, mode: "755")
            return FileProviderItem(file: root, path: path, identifier: .rootContainer, parent: .rootContainer, isRoot: true, parentWritable: false)
        }
        let c = try await connected()
        if let command = FilesDomain.infoCommand(path) {
            let r = try await c.run(command, timeout: .seconds(30))
            if let folder = RemoteFiles.parse(r.stdout), let f = folder.entries.first {
                return try makeItem(f, at: path, parentWritable: folder.writable)
            }
        }
        // No GNU find (BusyBox, macOS): look the item up in its folder's listing.
        let folder = try await RemoteFiles.list(FilesDomain.parent(path), shell: c)
        guard let f = folder.entries.first(where: { $0.name == FilesDomain.name(path) }) else { throw Failure.missing }
        return try makeItem(f, at: path, parentWritable: folder.writable)
    }

    func list(_ container: NSFileProviderItemIdentifier) async throws -> [FileProviderItem] {
        let dir = try path(container)
        let folder: RemoteFolder
        do { folder = try await RemoteFiles.list(dir, shell: connected()) } catch let e as ToolError { throw Failure.refused(e.localizedDescription) }
        return try folder.entries.filter { $0.kind != .other }.map {
            try makeItem($0, at: FilesDomain.join(dir, $0.name), parentWritable: folder.writable)
        }
    }

    func download(_ path: String, to url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        try await connected().downloadFile(path, to: url, progress: progress)
    }

    // MARK: Changes

    func upload(_ url: URL, to path: String) async throws {
        try await connected().uploadFile(from: url, to: path)
    }

    /// Saves `url` next to `path` as `<name> (conflict).<ext>`, numbered when that's taken.
    func saveConflictCopy(_ url: URL, next path: String) async throws {
        let dir = FilesDomain.parent(path), name = FilesDomain.name(path)
        let c = try await connected()
        for attempt in 1...20 {
            let target = FilesDomain.join(dir, FilesDomain.conflictName(name, attempt: attempt))
            // Only "not there" makes a name free: a lookup that failed for another reason (connection, permissions)
            // must not lead to writing over a file that exists.
            do { _ = try await item(at: target); continue } catch Failure.missing {}
            try await c.uploadFile(from: url, to: target)
            return
        }
        throw Failure.exists
    }

    func create(name: String, in parent: NSFileProviderItemIdentifier, folder: Bool, contents: URL?, replace: Bool) async throws -> FileProviderItem {
        let dir = try path(parent)
        let clean: String
        do { clean = try RemoteFiles.validName(name) } catch { throw Failure.refused(error.localizedDescription) }
        let target = FilesDomain.join(dir, clean)
        let c = try await connected()
        if let existing = try? await item(at: target) {
            if folder, existing.contentType == .folder { return existing }
            if !replace { throw Failure.exists }
        }
        if folder {
            do { try await RemoteFiles.makeFolder(in: dir, name: clean, shell: c) } catch { throw Failure.refused(error.localizedDescription) }
        } else if let contents {
            try await c.uploadFile(from: contents, to: target)
        } else {
            let empty = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            FileManager.default.createFile(atPath: empty.path, contents: Data())
            defer { try? FileManager.default.removeItem(at: empty) }
            try await c.uploadFile(from: empty, to: target)
        }
        return try await item(at: target)
    }

    /// Moves or renames; returns the new path.
    func move(_ from: String, toParent parent: NSFileProviderItemIdentifier, name: String) async throws -> String {
        let to = FilesDomain.join(try path(parent), name)
        guard to != from else { return from }
        guard let command = FilesDomain.moveCommand(from: from, to: to) else { throw Failure.refused("Deckhand doesn't move \(from).") }
        let r = try await connected().run(command, timeout: .seconds(60))
        if r.stdout.contains("@@exists") { throw Failure.exists }
        guard r.stdout.contains("@@ok") else { throw Failure.refused(r.stderr.isEmpty ? "Couldn't move \(from)" : r.stderr) }
        return to
    }

    func delete(_ id: NSFileProviderItemIdentifier) async throws {
        guard id != .rootContainer else { throw Failure.refused("The top folder can't be deleted.") }
        do { try await RemoteFiles.delete(path(id), shell: connected()) } catch let e as ToolError { throw Failure.refused(e.localizedDescription) }
    }

    // MARK: Connection

    private func connected() async throws -> SSHConnection {
        if let connection, await connection.isConnected { return connection }
        let server = try shared()
        guard let hostKey = server.hostKey, let secret = SharedKeychain.get(FilesDomain.secretAccount(server.id)) else {
            throw Failure.notShared
        }
        let credential: SSHCredential = server.password
            ? .password(secret)
            : .privateKey(secret, passphrase: SharedKeychain.get(FilesDomain.secretAccount(server.id) + ".passphrase"))
        let c = SSHConnection(endpoint: SSHEndpoint(host: server.host, port: server.port, username: server.user), credential: credential)
        // Only the key the app pinned: a changed host key is refused, never trusted from here.
        try await c.connect(pinnedHostKey: hostKey) { _, _ in false }
        connection = c
        return c
    }
}
