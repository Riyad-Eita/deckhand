import DeckhandCore
import DeckhandSSH
#if !targetEnvironment(macCatalyst)
import FileProvider
#endif
import Foundation
import Observation

/// Servers in the iOS Files app: one File Provider domain per server the user turns on. The extension gets the
/// server's address, pinned host key and top folder (app group file) and its login (app group keychain, this
/// device only). Turning a server off removes all of that again.
@MainActor
@Observable
final class FilesAppSharing {
    static let shared = FilesAppSharing()

    /// Ids of the shared servers.
    private(set) var sharedIDs: Set<String> = []
    private(set) var working: Set<UUID> = []
    var lastError: String?

    static var isAvailable: Bool {
        #if targetEnvironment(macCatalyst)
        false
        #else
        container != nil
        #endif
    }

    private static var container: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: FilesDomain.appGroup)
    }

    private init() { reload() }

    private func reload() {
        sharedIDs = Set((Self.container.map(FilesDomain.load) ?? []).map(\.id))
    }

    func isShared(_ server: Server) -> Bool { sharedIDs.contains(server.id.uuidString) }

    /// Why a server can't be shown in the Files app, or nil.
    static func unsupported(_ server: Server) -> String? {
        if server.jumpHostID != nil { return String(localized: "Servers behind a jump host can't be shown in the Files app yet.") }
        return nil
    }

    func set(_ server: Server, shared on: Bool) async {
        working.insert(server.id)
        defer { working.remove(server.id) }
        lastError = nil
        do {
            if on { try await share(server) } else { try await unshare(id: server.id.uuidString) }
        } catch {
            lastError = error.localizedDescription
        }
        reload()
    }

    private func share(_ server: Server) async throws {
        guard let container = Self.container else { return }
        // Connecting pins the host key (asking on first connect) and tells the top folder.
        let connection = try await Connections.shared.connection(for: server)
        let home = try await connection.run(FilesDomain.homeCommand, timeout: .seconds(20)).stdout
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let hostKey = server.pinnedHostKey, let secret = Keychain.get(server.secretAccount) else {
            throw SSHError.unsupportedKey(String(localized: "No password or key saved for this server."))
        }
        let id = server.id.uuidString
        let endpoint = DemoHosts.endpoint(host: server.host, port: server.port, username: server.username)
        let entry = FilesDomain.SharedServer(
            id: id, name: server.displayName, host: endpoint.host, port: endpoint.port, user: server.username,
            password: server.authKind == .password, hostKey: hostKey, root: FilesDomain.isValidPath(home) ? home : "/")
        SharedKeychain.set(secret, for: FilesDomain.secretAccount(id))
        SharedKeychain.set(server.authKind == .key ? Keychain.get(server.secretAccount + ".passphrase") : nil,
                           for: FilesDomain.secretAccount(id) + ".passphrase")
        var all = FilesDomain.load(from: container).filter { $0.id != id }
        all.append(entry)
        try FilesDomain.save(all, to: container)
        try await Self.addDomain(id: id, name: entry.name)
    }

    private func unshare(id: String) async throws {
        guard let container = Self.container else { return }
        try FilesDomain.save(FilesDomain.load(from: container).filter { $0.id != id }, to: container)
        SharedKeychain.set(nil, for: FilesDomain.secretAccount(id))
        SharedKeychain.set(nil, for: FilesDomain.secretAccount(id) + ".passphrase")
        await Self.removeDomain(id: id)
    }

    /// The Files app location for a server (nothing on the Mac, which has no File Provider extension).
    private static func addDomain(id: String, name: String) async throws {
        #if !targetEnvironment(macCatalyst)
        try await NSFileProviderManager.add(NSFileProviderDomain(identifier: NSFileProviderDomainIdentifier(rawValue: id), displayName: name))
        #endif
    }

    private static func removeDomain(id: String) async {
        #if !targetEnvironment(macCatalyst)
        try? await NSFileProviderManager.remove(NSFileProviderDomain(identifier: NSFileProviderDomainIdentifier(rawValue: id), displayName: ""))
        #endif
    }

    /// Keeps the shared copies in step with the app: removed servers disappear from the Files app, renamed or
    /// re-pinned ones are updated, and so is a changed login (unless reading it would ask for Face ID).
    func refresh(servers: [Server]) async {
        guard let container = Self.container else { return }
        let stored = FilesDomain.load(from: container)
        guard !stored.isEmpty else { return }
        let byID = Dictionary(servers.map { ($0.id.uuidString, $0) }, uniquingKeysWith: { a, _ in a })
        var kept: [FilesDomain.SharedServer] = []
        for var entry in stored {
            guard let server = byID[entry.id], Self.unsupported(server) == nil else {
                try? await unshare(id: entry.id)
                continue
            }
            let renamed = entry.name != server.displayName
            entry.name = server.displayName
            let endpoint = DemoHosts.endpoint(host: server.host, port: server.port, username: server.username)
            entry.host = endpoint.host
            entry.port = endpoint.port
            entry.user = server.username
            entry.password = server.authKind == .password
            if let key = server.pinnedHostKey { entry.hostKey = key }
            if !KeyProtection.shared.enabled, let secret = Keychain.get(server.secretAccount),
               secret != SharedKeychain.get(FilesDomain.secretAccount(entry.id)) {
                SharedKeychain.set(secret, for: FilesDomain.secretAccount(entry.id))
            }
            if renamed { try? await Self.addDomain(id: entry.id, name: entry.name) }
            kept.append(entry)
        }
        try? FilesDomain.save(kept, to: container)
        reload()
    }
}
