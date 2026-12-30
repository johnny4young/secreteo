import Foundation
@testable import Polish
import Synchronization
import XCTest

final class OpenAICompatibleChatCodecTests: XCTestCase {
    func testRequestBodyIsOpenAICompatible() throws {
        let urlRequest = try OpenAICompatibleChatCodec.urlRequest(
            endpoint: URL(string: "http://localhost:11434/v1")!,
            model: "test-model", apiKey: "ollama",
            system: "be terse", user: "¿var vs let?",
            temperature: 0.3, maxTokens: 400)

        XCTAssertEqual(urlRequest.url?.absoluteString, "http://localhost:11434/v1/chat/completions")
        XCTAssertEqual(urlRequest.value(forHTTPHeaderField: "Authorization"), "Bearer ollama")
        XCTAssertFalse(urlRequest.httpShouldHandleCookies)
        XCTAssertEqual(urlRequest.cachePolicy, .reloadIgnoringLocalCacheData)

        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(urlRequest.httpBody)) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "test-model")
        XCTAssertEqual(body["max_tokens"] as? Int, 400)
        let messages = try XCTUnwrap(body["messages"] as? [[String: String]])
        XCTAssertEqual(messages.count, 2)
        XCTAssertEqual(messages[0]["role"], "system")
        XCTAssertEqual(messages[0]["content"], "be terse")
        XCTAssertEqual(messages[1]["role"], "user")
        XCTAssertEqual(messages[1]["content"], "¿var vs let?")
    }

    func testMaxTokensIsOmittedWhenNil() throws {
        let urlRequest = try OpenAICompatibleChatCodec.urlRequest(
            endpoint: URL(string: "http://localhost:11434/v1")!,
            model: "m", apiKey: "k",
            system: "s", user: "u", temperature: 0.3, maxTokens: nil)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(urlRequest.httpBody)) as? [String: Any])
        XCTAssertNil(body["max_tokens"])
        XCTAssertNil(body["reasoning_effort"])
    }

    func testDisableThinkingSetsReasoningEffortNone() throws {
        let urlRequest = try OpenAICompatibleChatCodec.urlRequest(
            endpoint: URL(string: "http://localhost:11434/v1")!,
            model: "qwen3.5:4b", apiKey: "ollama",
            system: "s", user: "u", temperature: 0.0, maxTokens: 200,
            disableThinking: true)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(urlRequest.httpBody)) as? [String: Any])
        XCTAssertEqual(body["reasoning_effort"] as? String, "none")
    }

    func testParsesChatContentAndRejectsOtherShapes() throws {
        let payload = """
            {"choices": [{"message": {"content": "Hola."}}]}
            """
        XCTAssertEqual(
            try OpenAICompatibleChatCodec.parseContent(Data(payload.utf8)), "Hola.")
        XCTAssertThrowsError(
            try OpenAICompatibleChatCodec.parseContent(Data("{\"error\": \"nope\"}".utf8)))
    }

    func testReasoningOnlyChatResponseNamesTheCause() {
        for field in ["reasoning", "reasoning_content"] {
            let payload = #"{"choices": [{"message": {"content": null, "\#(field)": "draft"}}]}"#
            XCTAssertThrowsError(try OpenAICompatibleChatCodec.parseContent(Data(payload.utf8))) {
                XCTAssertTrue($0.localizedDescription.contains("only its reasoning"), field)
            }
        }
        let separate = #"{"choices": [{"message": {"content": "Hola.", "reasoning": "draft"}}]}"#
        XCTAssertEqual(try OpenAICompatibleChatCodec.parseContent(Data(separate.utf8)), "Hola.")
        let empty = #"{"choices": [{"message": {"content": null, "reasoning": ""}}]}"#
        XCTAssertThrowsError(try OpenAICompatibleChatCodec.parseContent(Data(empty.utf8))) {
            XCTAssertTrue($0.localizedDescription.contains("not a chat completion"))
        }
    }

    func testEmptyContentBesideReasoningIsReasoningOnly() {
        let payload = #"{"choices": [{"message": {"content": " \n", "reasoning": "draft"}}]}"#
        XCTAssertThrowsError(try OpenAICompatibleChatCodec.parseContent(Data(payload.utf8))) {
            XCTAssertTrue($0.localizedDescription.contains("only its reasoning"))
        }
        let noReasoning = #"{"choices": [{"message": {"content": ""}}]}"#
        XCTAssertEqual(try OpenAICompatibleChatCodec.parseContent(Data(noReasoning.utf8)), "")
    }

    func testStructuredReasoningFieldDoesNotHideTheContent() throws {
        let payload = #"{"choices": [{"message": {"content": "Hola.", "reasoning": {"summary": ["draft"]}}}]}"#
        XCTAssertEqual(try OpenAICompatibleChatCodec.parseContent(Data(payload.utf8)), "Hola.")
        let only = #"{"choices": [{"message": {"content": null, "reasoning_content": [{"text": "draft"}]}}]}"#
        XCTAssertThrowsError(try OpenAICompatibleChatCodec.parseContent(Data(only.utf8))) {
            XCTAssertTrue($0.localizedDescription.contains("only its reasoning"))
        }
    }

    func testAFailedStatusNamesItsCode() {
        XCTAssertThrowsError(try OpenAICompatibleChatCodec.responseContent(data: Data("down".utf8), statusCode: 503)) {
            XCTAssertEqual($0 as? PolishProviderError, .providerFailed("HTTP 503: down"))
        }
    }
}

final class OllamaServiceTests: XCTestCase {
    func testParsesTagsResponse() throws {
        let json = """
            {"models":[
              {"name":"gpt-oss:20b","size":13793000000,"details":{"parameter_size":"20.9B"}},
              {"name":"bare","size":1,"details":{}}
            ]}
            """
        let models = try OllamaService.parseModels(Data(json.utf8))
        XCTAssertEqual(models.count, 2)
        XCTAssertEqual(models.first?.name, "gpt-oss:20b")
        XCTAssertEqual(models.first?.parameterSize, "20.9B")
        XCTAssertEqual(models.first?.bytes, 13_793_000_000)
        XCTAssertEqual(models.last?.parameterSize, "", "missing details degrade to empty")
    }

    func testAnUnreadableListThrows() {
        XCTAssertThrowsError(try OllamaService.parseModels(Data("not json".utf8)))
    }

    func testCloudMetadataOrTagMarksAModelRemote() throws {
        let json = """
            {"models":[
              {"name":"qwen3:8b"},
              {"name":"my-cloud:latest","remote_host":"","remote_model":""},
              {"name":"alias-host:latest","remote_host":"https://ollama.com"},
              {"name":"alias-model:latest","remote_model":"gemma4"},
              {"name":"gemma4:cloud"},
              {"name":"deepseek-v3.1:671B-Cloud"}
            ]}
            """
        let models = try OllamaService.parseModels(Data(json.utf8))
        XCTAssertEqual(models.map(\.isRemote), [false, false, true, true, true, true])
        XCTAssertFalse(OllamaService.isRemoteModelName("registry.local:5000/my-cloud"))
    }

    func testTheServiceIsOnLoopback() {
        XCTAssertEqual(DataEgressDestination(url: OllamaService.openAIEndpoint).scope, .localDevice)
    }

    func testModelsRefusesRedirectsOffLoopback() async {
        OllamaRedirectStubProtocol.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OllamaRedirectStubProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let models = try? await OllamaService.models(session: session)
        XCTAssertNil(models)
        XCTAssertEqual(
            OllamaRedirectStubProtocol.requestedURLs.withLock { $0 },
            [OllamaService.baseURL.appendingPathComponent("api/tags")])
    }

    func testEmbeddingNameFallbackFlagsOnlyEmbeddingModels() {
        for name in ["embeddinggemma:latest", "qwen3-embedding:0.6b", "nomic-embed-text:latest", "bge-m3:latest"] {
            XCTAssertTrue(OllamaService.isEmbeddingModelName(name), name)
        }
        for name in ["qwen3.5:4b", "gemma4:e4b", "ministral-3:8b", "llama3.2:3b"] {
            XCTAssertFalse(OllamaService.isEmbeddingModelName(name), name)
        }
    }

    func testRecommendedModelsScaleWithPhysicalMemory() {
        let gib: UInt64 = 1_024 * 1_024 * 1_024
        XCTAssertEqual(OllamaService.recommendedModels(physicalMemory: 8 * gib).map(\.name),
                       ["qwen3.5:2b", "gemma4:e2b"])
        XCTAssertEqual(OllamaService.recommendedModels(physicalMemory: 16 * gib).map(\.name),
                       ["qwen3.5:4b", "gemma4:e4b"])
        XCTAssertEqual(OllamaService.recommendedModels(physicalMemory: 24 * gib).map(\.name),
                       ["qwen3.5:4b", "gemma4:e4b"])
        XCTAssertEqual(OllamaService.recommendedModels(physicalMemory: 36 * gib).map(\.name),
                       ["qwen3.5:9b", "ministral-3:8b", "gemma4:e4b"])
    }

    func testCapabilitiesEnrichEmbeddingAndThinkingFlags() async throws {
        OllamaCapabilitiesStubProtocol.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OllamaCapabilitiesStubProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let models = try await OllamaService.models(session: session, includeCapabilities: true)
        XCTAssertEqual(models.map(\.name), ["qwen3.5:4b", "embeddinggemma:latest", "ministral-3:8b"])
        XCTAssertEqual(models.map(\.isEmbeddingOnly), [false, true, false])
        XCTAssertEqual(models.map(\.supportsThinking), [true, false, false])
    }

    func testPullStreamsProgressAndRefusesRemoteModels() async throws {
        do {
            try await OllamaService.pull(model: "gemma4:cloud", session: .shared) { _ in }
            XCTFail("remote pull must be refused")
        } catch let error as DataEgressGatewayError {
            XCTAssertEqual(error, .remoteModelRefused("gemma4:cloud"))
        }

        OllamaPullStubProtocol.reset(payload: """
            {"status":"pulling manifest"}
            {"status":"downloading","completed":50,"total":100}
            {"status":"downloading","completed":100,"total":100}
            {"status":"success"}
            """)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OllamaPullStubProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let seen = Mutex<[OllamaService.PullProgress]>([])
        try await OllamaService.pull(model: "qwen3.5:4b", session: session) { progress in
            seen.withLock { $0.append(progress) }
        }
        let events = seen.withLock { $0 }
        XCTAssertEqual(events.map(\.status), ["pulling manifest", "downloading", "downloading", "success"])
        XCTAssertEqual(events[1].fraction, 0.5)
        XCTAssertEqual(events[2].fraction, 1.0)
    }

    func testPullThrowsOnStreamError() async {
        OllamaPullStubProtocol.reset(payload: #"{"error":"pull model manifest: file does not exist"}"# + "\n")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OllamaPullStubProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        do {
            try await OllamaService.pull(model: "missing:latest", session: session) { _ in }
            XCTFail("expected error")
        } catch let error as PolishProviderError {
            XCTAssertTrue(error.localizedDescription.contains("file does not exist"))
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }
}

private final class OllamaCapabilitiesStubProtocol: URLProtocol {
    static func reset() {}
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let body: String
        if url.path == "/api/tags" {
            body = """
                {"models":[
                  {"name":"qwen3.5:4b","size":3400000000,"details":{"parameter_size":"4B"}},
                  {"name":"embeddinggemma:latest","size":621000000,"details":{"parameter_size":"308M"}},
                  {"name":"ministral-3:8b","size":6000000000,"details":{"parameter_size":"8B"}}
                ]}
                """
        } else if url.path == "/api/show" {
            let payload = requestBody(request)
            if payload.contains("qwen3.5:4b") {
                body = #"{"capabilities":["completion","vision","tools","thinking"]}"#
            } else if payload.contains("embeddinggemma") {
                body = #"{"capabilities":["embedding"]}"#
            } else {
                body = #"{"capabilities":["completion","tools"]}"#
            }
        } else {
            body = "{}"
        }
        let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: ok, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private func requestBody(_ request: URLRequest) -> String {
        if let data = request.httpBody { return String(data: data, encoding: .utf8) ?? "" }
        guard let stream = request.httpBodyStream else { return "" }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return String(data: data, encoding: .utf8) ?? ""
    }
}

private final class OllamaPullStubProtocol: URLProtocol {
    static let payload = Mutex("")
    static func reset(payload: String) { Self.payload.withLock { $0 = payload } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: ok, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.payload.withLock { $0 }.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class OllamaRedirectStubProtocol: URLProtocol {
    static let requestedURLs = Mutex<[URL]>([])

    static func reset() { requestedURLs.withLock { $0.removeAll() } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        Self.requestedURLs.withLock { $0.append(url) }
        if url.host == "localhost" {
            let redirect = HTTPURLResponse(
                url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                headerFields: ["Location": "https://example.com/api/tags"])!
            client?.urlProtocol(
                self, wasRedirectedTo: URLRequest(url: URL(string: "https://example.com/api/tags")!),
                redirectResponse: redirect)
            client?.urlProtocol(self, didReceive: redirect, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        } else {
            let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: ok, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(#"{"models":[{"name":"leaked"}]}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

final class ReasoningEnvelopeTests: XCTestCase {
    func testThinkerTagIsNotReasoning() {
        XCTAssertEqual(ReasoningEnvelope.visibleText("<thinker>Visible</thinker>"), "<thinker>Visible</thinker>")
    }

    func testTagsQuotedInsideTheAnswerAreKept() throws {
        for answer in [
            "Wrap the draft in <think> tags before answering.",
            "The model printed <think>a</think> and then </think> literally.",
        ] {
            XCTAssertEqual(ReasoningEnvelope.visibleText(answer), answer)
        }
    }

    func testReasoningBeforeTheAnswerIsRemovedAndUnfinishedReasoningIsNil() {
        XCTAssertEqual(ReasoningEnvelope.visibleText("<think>plan</think>\nHola."), "Hola.")
        XCTAssertEqual(ReasoningEnvelope.visibleText("plan\n</think>\nHola."), "Hola.")
        XCTAssertNil(ReasoningEnvelope.visibleText("<think>plan"))
    }
}
