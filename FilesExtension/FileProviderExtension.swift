import DeckhandCore
import DeckhandSSH
import FileProvider
import UniformTypeIdentifiers

/// One server in the Files app (a File Provider domain per server the user turned on). Identifiers are absolute
/// paths on the server; the top level is the server's shared root folder. Every operation goes over the server's
/// own SSH login: listings and changes as commands, file contents streamed over SFTP.
final class FileProviderExtension: NSObject, NSFileProviderReplicatedExtension {
    private let domain: NSFileProviderDomain
    private let remote: RemoteSession

    required init(domain: NSFileProviderDomain) {
        self.domain = domain
        let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: FilesDomain.appGroup)
        let server = container.flatMap { c in FilesDomain.load(from: c).first { $0.id == domain.identifier.rawValue } }
        remote = RemoteSession(server: server)
        super.init()
    }

    func invalidate() {
        let remote = remote
        Task { await remote.close() }
    }

    // MARK: Items

    func item(for identifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest,
              completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) -> Progress {
        nonisolated(unsafe) let completionHandler = completionHandler
        let remote = remote
        return run(completion: { completionHandler(nil, $0) }) {
            completionHandler(try await remote.item(identifier), nil)
        }
    }

    func fetchContents(for itemIdentifier: NSFileProviderItemIdentifier, version requestedVersion: NSFileProviderItemVersion?,
                       request: NSFileProviderRequest,
                       completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void) -> Progress {
        nonisolated(unsafe) let completionHandler = completionHandler
        let remote = remote
        nonisolated(unsafe) let domain = domain
        nonisolated(unsafe) let progress = Progress(totalUnitCount: 100)
        let task = Task {
            do {
                let item = try await remote.item(itemIdentifier)
                let dir = try NSFileProviderManager(for: domain)?.temporaryDirectoryURL() ?? FileManager.default.temporaryDirectory
                let url = dir.appendingPathComponent(UUID().uuidString)
                let total = max(item.size, 1)
                try await remote.download(item.path, to: url) { done in progress.completedUnitCount = min(100, done * 100 / total) }
                progress.completedUnitCount = 100
                completionHandler(url, item, nil)
            } catch { completionHandler(nil, nil, Self.map(error)) }
        }
        progress.cancellationHandler = { task.cancel() }
        return progress
    }

    func createItem(basedOn itemTemplate: NSFileProviderItem, fields: NSFileProviderItemFields, contents url: URL?,
                    options: NSFileProviderCreateItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        nonisolated(unsafe) let completionHandler = completionHandler
        let remote = remote
        let parent = itemTemplate.parentItemIdentifier, name = itemTemplate.filename
        let isFolder = itemTemplate.contentType == .folder
        let isLink = itemTemplate.contentType == .symbolicLink
        return run(completion: { completionHandler(nil, [], false, $0) }) {
            if isLink { throw NSError(domain: NSCocoaErrorDomain, code: NSFeatureUnsupportedError) }
            let item = try await remote.create(name: name, in: parent, folder: isFolder, contents: url,
                                               replace: options.contains(.mayAlreadyExist))
            completionHandler(item, [], false, nil)
        }
    }

    func modifyItem(_ item: NSFileProviderItem, baseVersion version: NSFileProviderItemVersion,
                    changedFields: NSFileProviderItemFields, contents newContents: URL?,
                    options: NSFileProviderModifyItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        nonisolated(unsafe) let completionHandler = completionHandler
        let remote = remote
        let id = item.itemIdentifier, parent = item.parentItemIdentifier, name = item.filename
        let moves = changedFields.contains(.filename) || changedFields.contains(.parentItemIdentifier)
        let contents = changedFields.contains(.contents) ? newContents : nil
        let base = version.contentVersion
        return run(completion: { completionHandler(nil, [], false, $0) }) {
            var current = try await remote.path(id)
            if moves { current = try await remote.move(current, toParent: parent, name: name) }
            if let contents {
                // Changed on the server since this edit started: keep both, never overwrite the newer one.
                let now = try await remote.item(at: current)
                if now.itemVersion.contentVersion != base {
                    try await remote.saveConflictCopy(contents, next: current)
                    completionHandler(now, [], false, nil)
                    return
                }
                try await remote.upload(contents, to: current)
            }
            // Tags, favorite rank and last-used dates stay on this device.
            completionHandler(try await remote.item(at: current), [], false, nil)
        }
    }

    func deleteItem(identifier: NSFileProviderItemIdentifier, baseVersion version: NSFileProviderItemVersion,
                    options: NSFileProviderDeleteItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (Error?) -> Void) -> Progress {
        nonisolated(unsafe) let completionHandler = completionHandler
        let remote = remote
        return run(completion: { completionHandler($0) }) {
            try await remote.delete(identifier)
            completionHandler(nil)
        }
    }

    func enumerator(for containerItemIdentifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest) throws -> NSFileProviderEnumerator {
        if containerItemIdentifier == .workingSet || containerItemIdentifier == .trashContainer { return EmptyEnumerator() }
        return FolderEnumerator(container: containerItemIdentifier, remote: remote)
    }

    // MARK: Helpers

    private func run(completion: @escaping @Sendable (Error) -> Void, _ body: @escaping @Sendable () async throws -> Void) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        let task = Task {
            do { try await body() } catch { completion(Self.map(error)) }
            progress.completedUnitCount = 1
        }
        progress.cancellationHandler = { task.cancel() }
        return progress
    }

    static func map(_ error: Error) -> Error {
        if error is NSFileProviderError || (error as NSError).domain == NSCocoaErrorDomain { return error }
        switch error {
        case RemoteSession.Failure.notShared: return NSFileProviderError(.notAuthenticated)
        case RemoteSession.Failure.missing: return NSFileProviderError(.noSuchItem)
        case RemoteSession.Failure.exists: return NSFileProviderError(.filenameCollision)
        case RemoteSession.Failure.refused(let m): return NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError, userInfo: [NSLocalizedDescriptionKey: m])
        default: return NSFileProviderError(.serverUnreachable)
        }
    }
}

/// The Files app's "Recents"/working set and trash: nothing from the server shows there.
final class EmptyEnumerator: NSObject, NSFileProviderEnumerator {
    func invalidate() {}
    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        observer.finishEnumerating(upTo: nil)
    }
    func enumerateChanges(for observer: NSFileProviderChangeObserver, from anchor: NSFileProviderSyncAnchor) {
        observer.finishEnumeratingChanges(upTo: anchor, moreComing: false)
    }
    func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
        completionHandler(NSFileProviderSyncAnchor(Data("0".utf8)))
    }
}

/// A folder on the server, listed fresh each time the Files app looks.
final class FolderEnumerator: NSObject, NSFileProviderEnumerator {
    private let container: NSFileProviderItemIdentifier
    private let remote: RemoteSession

    init(container: NSFileProviderItemIdentifier, remote: RemoteSession) {
        self.container = container; self.remote = remote
    }

    func invalidate() {}

    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        let remote = remote, container = container
        nonisolated(unsafe) let observer = observer
        Task {
            do {
                let items = try await remote.list(container)
                observer.didEnumerate(items)
                observer.finishEnumerating(upTo: nil)
            } catch { observer.finishEnumeratingWithError(FileProviderExtension.map(error)) }
        }
    }

    func enumerateChanges(for observer: NSFileProviderChangeObserver, from anchor: NSFileProviderSyncAnchor) {
        // No change feed from a plain SSH server: the Files app lists folders again when they're opened.
        observer.finishEnumeratingChanges(upTo: anchor, moreComing: false)
    }

    func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
        completionHandler(NSFileProviderSyncAnchor(Data("0".utf8)))
    }
}
