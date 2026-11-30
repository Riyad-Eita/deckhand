import Foundation
import Testing
@testable import DeckhandCore

/// The examples from AWS's "Signature Version 4 for Amazon S3" documentation.
struct S3SignatureTests {
    let creds = AWSSigV4.Credentials(accessKeyID: "AKIAIOSFODNN7EXAMPLE", secretAccessKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", region: "us-east-1")
    var date: Date {
        var c = DateComponents(); c.year = 2013; c.month = 5; c.day = 24; c.timeZone = TimeZone(identifier: "UTC")
        return Calendar(identifier: .gregorian).date(from: c)!
    }

    @Test func getObjectWithHeaders() {
        var r = URLRequest(url: URL(string: "https://examplebucket.s3.amazonaws.com/test.txt")!)
        r.setValue("bytes=0-9", forHTTPHeaderField: "Range")
        r.setValue("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", forHTTPHeaderField: "x-amz-content-sha256")
        AWSSigV4.sign(&r, credentials: creds, service: "s3", date: date)
        #expect(r.value(forHTTPHeaderField: "Authorization")?.hasSuffix("Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41") == true,
                "\(r.value(forHTTPHeaderField: "Authorization") ?? "")")
    }

    @Test func presignedURL() {
        let url = AWSSigV4.presign(URL(string: "https://examplebucket.s3.amazonaws.com/test.txt")!, credentials: creds, service: "s3", expires: 86400, date: date)
        #expect(url?.absoluteString.hasSuffix("X-Amz-Signature=aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404") == true, "\(url?.absoluteString ?? "")")
    }
}
