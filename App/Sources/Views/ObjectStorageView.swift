import DeckhandCore
import SwiftUI
import UniformTypeIdentifiers

/// Storage accounts (keys included) in this device's Keychain.
enum StorageAccounts {
    private static let account = "objectstorage.accounts"

    static var all: [ObjectStorage.Account] {
        #if DEBUG
        if StorageDemo.enabled { return [StorageDemo.account] }
        #endif
        guard let raw = Keychain.get(account), let list = try? JSONDecoder().decode([ObjectStorage.Account].self, from: Data(raw.utf8)) else { return [] }
        return list
    }

    static func save(_ list: [ObjectStorage.Account]) {
        let data = try? JSONEncoder().encode(list)
        Keychain.set(list.isEmpty ? nil : data.map { String(decoding: $0, as: UTF8.self) }, for: account)
    }

    static func client(_ a: ObjectStorage.Account) -> ObjectStorage.Client {
        #if DEBUG
        if StorageDemo.enabled { return ObjectStorage.Client(a, send: StorageDemo.answer) }
        #endif
        return ObjectStorage.Client(a, send: CloudClient.urlSession)
    }
}

/// Tools → Object storage: S3, R2, B2 and other S3 accounts.
struct ObjectStorageView: View {
    @State private var accounts = StorageAccounts.all
    @State private var adding = false

    var body: some View {
        List {
            Section {
                if accounts.isEmpty { Text("No storage connected yet.").foregroundStyle(.secondary) }
                ForEach(accounts) { a in
                    NavigationLink { BucketsView(account: a) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(a.name)
                            Text(a.provider.displayName).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("storage.account.\(a.name)")
                }
                .onDelete { idx in
                    accounts.remove(atOffsets: idx)
                    StorageAccounts.save(accounts)
                }
                Button { adding = true } label: { Label("Add storage", systemImage: "plus") }
                    .accessibilityIdentifier("storage.add")
            } footer: {
                Text("Amazon S3, Cloudflare R2, Backblaze B2 or any S3-compatible service. Keys stay in this device's Keychain and only go to the storage.")
            }
        }
        .navigationTitle("Object storage")
        .navigationBarTitleDisplayMode(.inline)
        .appSheet(isPresented: $adding) {
            AddStorageSheet { a in accounts.append(a); StorageAccounts.save(accounts) }
        }
    }
}

private struct AddStorageSheet: View {
    let add: (ObjectStorage.Account) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var provider: ObjectStorage.Provider = .aws
    @State private var name = ""
    @State private var location = ""
    @State private var region = ""
    @State private var keyID = ""
    @State private var secret = ""
    @State private var checking = false
    @State private var error: String?

    private var account: ObjectStorage.Account {
        ObjectStorage.Account(name: name.isEmpty ? provider.displayName : name, provider: provider,
                              location: location.trimmingCharacters(in: .whitespaces), region: region.trimmingCharacters(in: .whitespaces),
                              keyID: keyID.trimmingCharacters(in: .whitespaces), secret: secret.trimmingCharacters(in: .whitespaces))
    }

    var body: some View {
        NavigationStack {
            Form {
                if let error { ProblemView(message: error, compact: true) }
                Section {
                    Picker("Service", selection: $provider) {
                        ForEach(ObjectStorage.Provider.allCases) { Text($0.displayName).tag($0) }
                    }
                    TextField("Name (optional)", text: $name)
                    switch provider {
                    case .aws: TextField("Region, e.g. eu-central-1", text: $location)
                    case .r2: TextField("Account ID", text: $location)
                    case .b2: TextField("Region, e.g. us-west-004", text: $location)
                    case .other:
                        TextField("Endpoint, e.g. https://minio.example.com", text: $location).keyboardType(.URL)
                        TextField("Region (optional)", text: $region)
                    }
                }
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                Section {
                    TextField("Access key ID", text: $keyID).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("storage.keyID")
                    SecureField("Secret access key", text: $secret).accessibilityIdentifier("storage.secret")
                } footer: {
                    switch provider {
                    case .aws: Text("An IAM user's access key with S3 permissions for the buckets you want to see.")
                    case .r2: Text("R2 → Manage API tokens → Create API token. The account ID is on the R2 overview page.")
                    case .b2: Text("Application keys → Add a new application key. The region is in the bucket's S3 endpoint (s3.<region>.backblazeb2.com).")
                    case .other: Text("Any service that speaks the S3 API, such as MinIO or Wasabi.")
                    }
                }
            }
            .navigationTitle("Add storage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button { Task { await check() } } label: { if checking { ProgressView() } else { Text("Add") } }
                        .disabled(checking || !account.isValid)
                        .accessibilityIdentifier("storage.save")
                }
            }
        }
    }

    /// Kept only once the storage answers. A key limited to one bucket can't list buckets; that's fine too.
    private func check() async {
        checking = true
        defer { checking = false }
        do {
            _ = try await StorageAccounts.client(account).buckets()
            add(account); dismiss()
        } catch let e as ObjectStorage.Failure where e.message.contains("isn't allowed") {
            add(account); dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// An account's buckets (or one opened by name, for keys limited to a bucket).
private struct BucketsView: View {
    let account: ObjectStorage.Account
    @State private var buckets: [String]?
    @State private var error: String?
    @State private var named = ""

    var body: some View {
        List {
            if let error { ProblemView(message: error, compact: true) }
            if let buckets {
                Section("Buckets") {
                    if buckets.isEmpty { Text("No buckets.").foregroundStyle(.secondary) }
                    ForEach(buckets, id: \.self) { b in
                        NavigationLink { BucketBrowser(client: StorageAccounts.client(account), bucket: b, prefix: "") } label: {
                            Label(b, systemImage: "archivebox")
                        }
                        .accessibilityIdentifier("storage.bucket.\(b)")
                    }
                }
            } else if error == nil {
                HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
            }
            Section {
                TextField("Bucket name", text: $named).textInputAutocapitalization(.never).autocorrectionDisabled()
                NavigationLink("Open") { BucketBrowser(client: StorageAccounts.client(account), bucket: named.trimmingCharacters(in: .whitespaces), prefix: "") }
                    .disabled(named.trimmingCharacters(in: .whitespaces).isEmpty)
            } header: { Text("Open a bucket by name") } footer: { Text("For keys that may only see one bucket.") }
        }
        .navigationTitle(account.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do { buckets = try await StorageAccounts.client(account).buckets(); error = nil }
        catch { self.error = error.localizedDescription; if buckets == nil { buckets = [] } }
    }
}

/// One folder of a bucket: subfolders, files, upload; per file download, share link and delete.
private struct BucketBrowser: View {
    @State var client: ObjectStorage.Client
    let bucket: String
    let prefix: String
    @State private var listing: ObjectStorage.Listing?
    @State private var error: String?
    @State private var importing = false
    @State private var busy: String?
    @State private var sharing: ShareItem?
    @State private var deleting: ObjectStorage.Object?
    @State private var linkFor: ObjectStorage.Object?

    struct ShareItem: Identifiable { let id = UUID(); let item: Any }

    var body: some View {
        List { rows }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { importing = true } label: { Image(systemName: "arrow.up.doc") }
                    .accessibilityLabel("Upload a file")
                    .disabled(busy != nil)
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { result in
            if case .success(let url) = result { Task { await upload(url) } }
        }
        .task { await load() }
        .refreshable { await load() }
        .sheet(item: $sharing) { ShareSheet(items: [$0.item]) }
        .confirmationDialog("Delete \(deleting?.name ?? "")?", isPresented: deletingShown,
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) { if let o = deleting { Task { await delete(o) } } }
        } message: { Text("It is removed from the bucket for good, unless the bucket keeps versions.") }
        .confirmationDialog("Share link for \(linkFor?.name ?? "")", isPresented: linkShown,
                            titleVisibility: .visible) {
            Button("Valid for 1 hour") { share(3600) }
            Button("Valid for 1 day") { share(86_400) }
            Button("Valid for 7 days") { share(604_800) }
        } message: { Text("Anyone with the link can download this file until it expires. The link is made on this device.") }
    }

    @ViewBuilder private var rows: some View {
            if let error { ProblemView(message: error, compact: true) }
            if let busy { HStack { ProgressView(); Text(busy).foregroundStyle(.secondary) } }
            if let listing {
                if listing.folders.isEmpty && listing.objects.isEmpty { Text("This folder is empty.").foregroundStyle(.secondary) }
                ForEach(listing.folders, id: \.self) { f in
                    NavigationLink { BucketBrowser(client: client, bucket: bucket, prefix: f) } label: {
                        Label(String(f.dropFirst(prefix.count).dropLast()), systemImage: "folder")
                    }
                }
                ForEach(listing.objects) { o in
                    Menu {
                        Button { Task { await download(o) } } label: { Label("Download", systemImage: "arrow.down.circle") }
                        Button { linkFor = o } label: { Label("Share link…", systemImage: "link") }
                            .accessibilityIdentifier("storage.share")
                        Button(role: .destructive) { deleting = o } label: { Label("Delete", systemImage: "trash") }
                    } label: { ObjectRow(object: o) }
                    .tint(.primary)
                    .accessibilityIdentifier("storage.object.\(o.name)")
                }
                if let next = listing.next {
                    Button("Load more") { Task { await load(after: next) } }
                }
            } else if error == nil {
                HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
            }
            }

    private var title: String { prefix.isEmpty ? bucket : String(prefix.dropLast().split(separator: "/").last ?? "") }
    private var deletingShown: Binding<Bool> { Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }) }
    private var linkShown: Binding<Bool> { Binding(get: { linkFor != nil }, set: { if !$0 { linkFor = nil } }) }

    private func load(after: String? = nil) async {
        do {
            let (l, c) = try await client.list(bucket: bucket, prefix: prefix, after: after)
            client = c
            if after != nil, var current = listing {
                current.folders += l.folders; current.objects += l.objects; current.next = l.next
                listing = current
            } else {
                listing = l
            }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func share(_ seconds: Int) {
        guard let o = linkFor, let url = client.shareLink(bucket: bucket, key: o.key, expires: seconds) else { return }
        UIPasteboard.general.url = url
        sharing = ShareItem(item: url)
        linkFor = nil
    }

    private func download(_ o: ObjectStorage.Object) async {
        busy = String(localized: "Downloading \(o.name)…")
        defer { busy = nil }
        do {
            let data = try await client.download(bucket: bucket, key: o.key)
            let dir = FileManager.default.temporaryDirectory.appending(path: "storage/\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appending(path: o.name)
            try data.write(to: file)
            sharing = ShareItem(item: file)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func upload(_ url: URL) async {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        busy = String(localized: "Uploading \(url.lastPathComponent)…")
        defer { busy = nil }
        do {
            let data = try Data(contentsOf: url)
            guard data.count <= 200_000_000 else { throw ObjectStorage.Failure(String(localized: "Files up to 200 MB can be uploaded from here.")) }
            let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            try await client.upload(bucket: bucket, key: prefix + url.lastPathComponent, data: data, contentType: type)
            await load()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func delete(_ o: ObjectStorage.Object) async {
        do { try await client.delete(bucket: bucket, key: o.key); await load() } catch { self.error = error.localizedDescription }
    }
}

private struct ObjectRow: View {
    let object: ObjectStorage.Object
    private var detail: String {
        var parts = [ByteCountFormatter.string(fromByteCount: object.size, countStyle: .file)]
        if let m = object.modified { parts.append(m.formatted(date: .abbreviated, time: .shortened)) }
        return parts.joined(separator: " · ")
    }
    var body: some View {
        HStack {
            Image(systemName: "doc").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(object.name).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .contentShape(Rectangle())
    }
}

#if DEBUG
/// DECKHAND_SEED_STORAGE=1: an R2 account with two buckets and a few files (no network).
enum StorageDemo {
    static var enabled: Bool { ProcessInfo.processInfo.environment["DECKHAND_SEED_STORAGE"] == "1" }
    static let account = ObjectStorage.Account(name: "Assets", provider: .r2, location: "0123456789abcdef0123456789abcdef", keyID: "demo-key", secret: "demo-secret")

    @Sendable static func answer(_ r: URLRequest) async throws -> (Data, Int) {
        let path = r.url?.path ?? "/"
        let query = r.url?.query ?? ""
        let body: String
        if r.httpMethod == "PUT" || r.httpMethod == "DELETE" {
            body = ""
        } else if path == "/" {
            body = "<ListAllMyBucketsResult><Buckets><Bucket><Name>shop-assets</Name></Bucket><Bucket><Name>backups</Name></Bucket></Buckets></ListAllMyBucketsResult>"
        } else if query.contains("list-type") {
            body = query.contains("prefix=img%2F")
                ? "<ListBucketResult><Contents><Key>img/hero.jpg</Key><Size>482113</Size><LastModified>2026-11-28T09:12:00.000Z</LastModified></Contents><Contents><Key>img/logo.svg</Key><Size>3120</Size><LastModified>2026-11-02T14:00:00.000Z</LastModified></Contents><IsTruncated>false</IsTruncated></ListBucketResult>"
                : "<ListBucketResult><CommonPrefixes><Prefix>img/</Prefix></CommonPrefixes><CommonPrefixes><Prefix>downloads/</Prefix></CommonPrefixes><Contents><Key>price-list.pdf</Key><Size>184320</Size><LastModified>2026-11-29T16:40:00.000Z</LastModified></Contents><Contents><Key>robots.txt</Key><Size>68</Size><LastModified>2026-10-01T08:00:00.000Z</LastModified></Contents><IsTruncated>false</IsTruncated></ListBucketResult>"
        } else {
            body = "demo file"
        }
        return (Data(body.utf8), 200)
    }
}
#endif
