import Foundation
import Testing
@testable import DeckhandCore

@Suite struct MoreProvidersTests {
    @Test func geminiAndMistralSpeakTheOpenAIAPI() throws {
        for kind in [ProviderKind.gemini, .mistral] {
            let config = ProviderConfig(kind: kind, model: kind.suggestedModels[0], apiKey: "k")
            #expect(Providers.make(config) is OpenAIChatProvider)
            #expect(config.baseURL.scheme == "https")
            #expect(ModelList.request(config).url?.absoluteString == config.baseURL.absoluteString + "/models")
        }
        #expect(ProviderKind.gemini.defaultBaseURL.absoluteString == "https://generativelanguage.googleapis.com/v1beta/openai")
        // Gemini lists "models/…" ids; the chat endpoint wants them bare. Embedding models are left out.
        let g = #"{"object":"list","data":[{"id":"models/gemini-pro-latest","object":"model"},{"id":"models/text-embedding-004","object":"model"}]}"#
        #expect(try ModelList.parse(Data(g.utf8), kind: .gemini).map(\.id) == ["gemini-pro-latest"])
        let m = #"{"data":[{"id":"mistral-large-latest","created":2},{"id":"mistral-embed","created":1}]}"#
        #expect(try ModelList.parse(Data(m.utf8), kind: .mistral).map(\.id) == ["mistral-large-latest"])
        #expect(RunKey.cli(for: .gemini) == .gemini && RunKey.cli(for: .mistral) == nil)   // a Gemini key runs on the server through Gemini CLI
    }

    @Test func discoveryParsesAndScansTheSubnet() async throws {
        #expect(LocalModelDiscovery.subnetHosts(around: "192.168.1.23").count == 253)
        #expect(!LocalModelDiscovery.subnetHosts(around: "192.168.1.23").contains("192.168.1.23"))
        #expect(LocalModelDiscovery.subnetHosts(around: "8.8.8.8").isEmpty)
        #expect(LocalModelDiscovery.parse(Data(#"{"models":[{"name":"llama3.3:70b"},{"name":"qwen3:8b"}]}"#.utf8), kind: .ollama) == ["llama3.3:70b", "qwen3:8b"])
        #expect(LocalModelDiscovery.parse(Data(#"{"data":[{"id":"qwen3-8b"}]}"#.utf8), kind: .lmStudio) == ["qwen3-8b"])
        #expect(LocalModelDiscovery.parse(Data("<html>".utf8), kind: .ollama) == nil)
        // A stubbed network: Ollama on .5, LM Studio on .9, nothing elsewhere.
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubLAN.self]
        let found = await LocalModelDiscovery.scan(hosts: ["10.0.0.5", "10.0.0.6", "10.0.0.9"], session: URLSession(configuration: config))
        #expect(found.map(\.id) == ["ollama@10.0.0.5", "lmStudio@10.0.0.9"])
        #expect(found[0].baseURL == "http://10.0.0.5:11434/v1" && found[0].models == ["llama3.3:70b"])
    }
}

final class StubLAN: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let body: String? = switch (url.host, url.port) {
        case ("10.0.0.5", 11434): #"{"models":[{"name":"llama3.3:70b"}]}"#
        case ("10.0.0.9", 1234): #"{"data":[{"id":"qwen3-8b"}]}"#
        default: nil
        }
        if let body {
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
        }
    }
    override func stopLoading() {}
}

/// Opt-in: DECKHAND_NET_TEST=1. The OpenAI-compatible endpoints exist (they answer without a key with an auth error, not a 404).
@Suite(.enabled(if: ProcessInfo.processInfo.environment["DECKHAND_NET_TEST"] != nil))
struct MoreProvidersLiveTests {
    @Test(arguments: [ProviderKind.gemini, .mistral])
    func endpointsExist(kind: ProviderKind) async throws {
        var r = URLRequest(url: kind.defaultBaseURL.appending(path: "chat/completions"))
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("Bearer not-a-key", forHTTPHeaderField: "Authorization")
        r.httpBody = Data(#"{"model":"x","messages":[{"role":"user","content":"hi"}]}"#.utf8)
        let (_, resp) = try await URLSession.shared.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        #expect([400, 401, 403].contains(code), "\(kind): \(code)")
    }
}
