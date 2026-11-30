import Foundation
import Testing
@testable import DeckhandCore

private actor FakeS3 {
    var sent: [URLRequest] = []
    let answer: @Sendable (URLRequest) -> (Int, String)
    init(_ answer: @escaping @Sendable (URLRequest) -> (Int, String)) { self.answer = answer }
    func send(_ r: URLRequest) -> (Data, Int) { sent.append(r); let (s, b) = answer(r); return (Data(b.utf8), s) }
}

struct ObjectStorageTests {
    let r2 = ObjectStorage.Account(name: "Assets", provider: .r2, location: "0123456789abcdef0123456789abcdef", keyID: "key-id", secret: "secret-value")

    @Test func endpointsAndValidation() {
        #expect(r2.endpoint?.absoluteString == "https://0123456789abcdef0123456789abcdef.r2.cloudflarestorage.com" && r2.signingRegion == "auto" && r2.isValid)
        let aws = ObjectStorage.Account(name: "Backups", provider: .aws, location: "eu-central-1", keyID: "AKIAEXAMPLE", secret: "secret-value")
        #expect(aws.endpoint?.absoluteString == "https://s3.eu-central-1.amazonaws.com" && aws.isValid)
        let b2 = ObjectStorage.Account(name: "B2", provider: .b2, location: "us-west-004", keyID: "0041234", secret: "secret-value")
        #expect(b2.endpoint?.absoluteString == "https://s3.us-west-004.backblazeb2.com" && b2.signingRegion == "us-west-004")
        let minio = ObjectStorage.Account(name: "MinIO", provider: .other, location: "https://minio.example.com:9000", keyID: "minio", secret: "minio-secret")
        #expect(minio.signingRegion == "us-east-1" && minio.isValid)
        #expect(!ObjectStorage.Account(name: "x", provider: .aws, location: "eu central", keyID: "AKIA", secret: "secret-value").isValid)
        #expect(!ObjectStorage.Account(name: "x", provider: .r2, location: "not/an/id", keyID: "key-id", secret: "secret-value").isValid)
        #expect(!ObjectStorage.Account(name: "x", provider: .other, location: "ftp://x", keyID: "key-id", secret: "secret-value").isValid)
    }

    @Test func listsFoldersAndFiles() async throws {
        let fake = FakeS3 { r in
            if r.url!.path == "/" {
                return (200, "<ListAllMyBucketsResult><Buckets><Bucket><Name>assets</Name><CreationDate>2026-01-01T00:00:00.000Z</CreationDate></Bucket><Bucket><Name>logs</Name></Bucket></Buckets><Owner><DisplayName>me</DisplayName></Owner></ListAllMyBucketsResult>")
            }
            return (200, """
            <?xml version="1.0" encoding="UTF-8"?>
            <ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/"><Name>assets</Name><Prefix>img/</Prefix>
            <Contents><Key>img/</Key><Size>0</Size></Contents>
            <Contents><Key>img/logo &amp; mark.png</Key><LastModified>2026-11-30T10:00:00.000Z</LastModified><Size>20480</Size></Contents>
            <CommonPrefixes><Prefix>img/icons/</Prefix></CommonPrefixes>
            <IsTruncated>true</IsTruncated><NextContinuationToken>tok/2==</NextContinuationToken></ListBucketResult>
            """)
        }
        let c = ObjectStorage.Client(r2) { await fake.send($0) }
        #expect(try await c.buckets() == ["assets", "logs"])
        let (l, _) = try await c.list(bucket: "assets", prefix: "img/", after: "tok/1")
        #expect(l.folders == ["img/icons/"])
        #expect(l.objects.map(\.name) == ["logo & mark.png"] && l.objects[0].size == 20480 && l.objects[0].modified != nil)
        #expect(l.next == "tok/2==")
        let list = await fake.sent[1]
        #expect(list.url!.absoluteString.contains("continuation-token=tok%2F1") && list.url!.absoluteString.contains("prefix=img%2F"))
        #expect(list.value(forHTTPHeaderField: "Authorization")?.contains("/auto/s3/aws4_request") == true)
        #expect(list.value(forHTTPHeaderField: "x-amz-content-sha256") == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    @Test func uploadDeleteAndKeysWithSpaces() async throws {
        let fake = FakeS3 { _ in (200, "") }
        let c = ObjectStorage.Client(r2) { await fake.send($0) }
        try await c.upload(bucket: "assets", key: "docs/Rechnung März.pdf", data: Data("pdf".utf8), contentType: "application/pdf")
        try await c.delete(bucket: "assets", key: "docs/Rechnung März.pdf")
        let sent = await fake.sent
        #expect(sent[0].httpMethod == "PUT" && sent[0].url!.absoluteString.hasSuffix("/assets/docs/Rechnung%20M%C3%A4rz.pdf"))
        #expect(sent[0].value(forHTTPHeaderField: "Content-Type") == "application/pdf" && sent[0].httpBody == Data("pdf".utf8))
        #expect(sent[1].httpMethod == "DELETE")
    }

    @Test func followsTheBucketsRegion() async throws {
        let aws = ObjectStorage.Account(name: "Backups", provider: .aws, location: "eu-central-1", keyID: "AKIAEXAMPLE", secret: "secret-value")
        let fake = FakeS3 { r in
            if r.url!.host == "s3.eu-central-1.amazonaws.com" {
                return (301, "<Error><Code>PermanentRedirect</Code><Message>Use the endpoint</Message><Endpoint>backups.s3.us-west-2.amazonaws.com</Endpoint></Error>")
            }
            return (200, "<ListBucketResult><IsTruncated>false</IsTruncated></ListBucketResult>")
        }
        let (l, c) = try await ObjectStorage.Client(aws) { await fake.send($0) }.list(bucket: "backups", prefix: "")
        #expect(l.objects.isEmpty && c.regionOverride == "us-west-2")
        let second = await fake.sent[1]
        #expect(second.url!.host == "s3.us-west-2.amazonaws.com" && second.value(forHTTPHeaderField: "Authorization")?.contains("/us-west-2/s3/") == true)
    }

    @Test func errorsAndShareLinks() async throws {
        let fake = FakeS3 { _ in (403, "<Error><Code>SignatureDoesNotMatch</Code><Message>The request signature we calculated does not match</Message></Error>") }
        do {
            _ = try await ObjectStorage.Client(r2) { await fake.send($0) }.buckets()
            Issue.record("expected failure")
        } catch {
            #expect(error.localizedDescription.contains("didn't accept the key"))
        }
        let link = ObjectStorage.Client(r2) { _ in (Data(), 200) }.shareLink(bucket: "assets", key: "a b.txt", expires: 3600)
        let s = try #require(link?.absoluteString)
        #expect(s.hasPrefix("https://0123456789abcdef0123456789abcdef.r2.cloudflarestorage.com/assets/a%20b.txt?"))
        #expect(s.contains("X-Amz-Expires=3600") && s.contains("X-Amz-Signature=") && s.contains("X-Amz-Credential=key-id%2F"))
    }
}
