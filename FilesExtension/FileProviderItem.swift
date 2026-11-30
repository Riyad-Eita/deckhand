import DeckhandCore
import FileProvider
import UniformTypeIdentifiers

/// A file or folder on the server as the Files app sees it.
final class FileProviderItem: NSObject, NSFileProviderItem, @unchecked Sendable {
    let itemIdentifier: NSFileProviderItemIdentifier
    let parentItemIdentifier: NSFileProviderItemIdentifier
    let filename: String
    let contentType: UTType
    let capabilities: NSFileProviderItemCapabilities
    let itemVersion: NSFileProviderItemVersion
    let documentSize: NSNumber?
    let contentModificationDate: Date?
    let size: Int64
    /// The absolute path on the server.
    let path: String

    init(file: RemoteFile, path: String, identifier: NSFileProviderItemIdentifier, parent: NSFileProviderItemIdentifier, isRoot: Bool, parentWritable: Bool) {
        itemIdentifier = identifier
        parentItemIdentifier = parent
        filename = file.name
        self.path = path
        let folder = file.opensAsFolder
        contentType = folder ? .folder : (UTType(filenameExtension: (file.name as NSString).pathExtension) ?? .data)
        var caps: NSFileProviderItemCapabilities = folder ? [.allowsContentEnumerating, .allowsReading, .allowsAddingSubItems] : [.allowsReading, .allowsWriting]
        if !isRoot && parentWritable { caps.formUnion([.allowsRenaming, .allowsReparenting, .allowsDeleting]) }
        capabilities = caps
        size = folder ? 0 : file.size
        documentSize = folder ? nil : NSNumber(value: file.size)
        contentModificationDate = file.modified == .distantPast ? nil : file.modified
        let version = Data(FilesDomain.version(file).utf8)
        itemVersion = NSFileProviderItemVersion(contentVersion: version, metadataVersion: version + Data(file.name.utf8))
    }
}
