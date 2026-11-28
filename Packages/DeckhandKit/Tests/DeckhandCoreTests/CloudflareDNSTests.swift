import Foundation
import Testing
@testable import DeckhandCore

@Suite struct CloudflareDNSTests {
    @Test func requestsAndAnswers() throws {
        let r = CloudflareDNS.zonesRequest(token: "t")
        #expect(r.url?.absoluteString == "https://api.cloudflare.com/client/v4/zones?per_page=50")
        #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer t")
        let create = CloudflareDNS.createRequest(zone: "z1", record: .init(type: "A", name: "app.example.com", content: "203.0.113.10", proxied: true), token: "t")
        #expect(create.httpMethod == "POST" && create.url?.path == "/client/v4/zones/z1/dns_records")
        let body = try JSONValue.parse(create.httpBody!)
        #expect(body["proxied"] == true && body["ttl"] == 1)
        let txt = try JSONValue.parse(CloudflareDNS.createRequest(zone: "z1", record: .init(type: "TXT", name: "x", content: "v=spf1", proxied: true), token: "t").httpBody!)
        #expect(txt["proxied"] == nil)
        #expect(CloudflareDNS.deleteRequest(zone: "z1", record: "r9", token: "t").httpMethod == "DELETE")

        let zones = #"{"success":true,"errors":[],"result":[{"id":"z1","name":"example.com","status":"active"}]}"#
        #expect(try CloudflareDNS.parseZones(Data(zones.utf8)).map(\.name) == ["example.com"])
        let recs = #"{"success":true,"result":[{"id":"b","type":"CNAME","name":"www.example.com","content":"example.com","ttl":1,"proxied":true},{"id":"a","type":"A","name":"example.com","content":"203.0.113.10","ttl":300,"proxied":false}]}"#
        #expect(try CloudflareDNS.parseRecords(Data(recs.utf8)).map(\.id) == ["a", "b"])
        let bad = #"{"success":false,"errors":[{"code":10000,"message":"Authentication error"}]}"#
        #expect(throws: CloudflareDNS.APIError.self) { try CloudflareDNS.parseZones(Data(bad.utf8)) }
        do { _ = try CloudflareDNS.parseZones(Data(bad.utf8)) } catch { #expect(error.localizedDescription.contains("DNS → Edit")) }
    }

    @Test func validation() {
        func v(_ type: String, _ name: String, _ content: String, proxied: Bool = false, ttl: Int = 1) -> String? {
            CloudflareDNS.validate(.init(type: type, name: name, content: content, ttl: ttl, proxied: proxied), zone: "example.com")
        }
        #expect(v("A", "app", "203.0.113.10") == nil)
        #expect(v("A", "app", "203.0.113.300") != nil)
        #expect(v("AAAA", "app", "2001:db8::1") == nil && v("AAAA", "app", "203.0.113.1") != nil)
        #expect(v("CNAME", "www", "example.com") == nil && v("CNAME", "www", "not a host") != nil)
        #expect(v("CNAME", "@", "other.net") != nil && v("CNAME", "@", "other.net", proxied: true) == nil)
        #expect(v("TXT", "x", "v=spf1 -all", proxied: true) != nil)
        #expect(v("A", "app", "203.0.113.10", ttl: 30) != nil && v("A", "app", "203.0.113.10", ttl: 300) == nil)
        #expect(v("A", "", "203.0.113.10") != nil)
        #expect(CloudflareDNS.fullName("www", zone: "example.com") == "www.example.com")
        #expect(CloudflareDNS.fullName("@", zone: "example.com") == "example.com")
        #expect(CloudflareDNS.fullName("api.example.com", zone: "example.com") == "api.example.com")
    }
}
