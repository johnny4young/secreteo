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
    func testParsesTagsResponse() {
        let json = """
            {"models":[
              {"name":"gpt-oss:20b","size":13793000000,"details":{"parameter_size":"20.9B"}},
              {"name":"bare","size":1,"details":{}}
            ]}
            """
        let models = OllamaService.parseModels(Data(json.utf8))
        XCTAssertEqual(models.count, 2)
        XCTAssertEqual(models.first?.name, "gpt-oss:20b")
        XCTAssertEqual(models.first?.parameterSize, "20.9B")
        XCTAssertEqual(models.first?.bytes, 13_793_000_000)
        XCTAssertEqual(models.last?.parameterSize, "", "missing details degrade to empty")
    }

    func testEmptyOnGarbage() {
        XCTAssertTrue(OllamaService.parseModels(Data("not json".utf8)).isEmpty)
        XCTAssertNil(OllamaService.parseModelsStrict(Data("not json".utf8)))
    }

    func testParseModelsMarksRemoteHostRemoteModelAndCloudTags() throws {
        let json = """
            {"models":[
              {"name":"qwen3:8b","size":5225376047,"details":{"parameter_size":"8.2B"}},
              {"name":"alias-host:latest","size":0,"remote_host":"https://ollama.com"},
              {"name":"alias-model:latest","size":0,"remote_model":"gemma4:cloud"},
              {"name":"gemma4:cloud","size":0},
              {"name":"deepseek-v3.1:671b-cloud","size":0},
              {"name":"my-cloud","size":1234},
              {"name":"my-cloud:latest","size":1234},
              {"name":"local-whitespace:latest","size":1234,"remote_host":"   ","remote_model":"\\n"}
            ]}
            """
        let models = try XCTUnwrap(OllamaService.parseModelsStrict(Data(json.utf8)))
        let byName = Dictionary(uniqueKeysWithValues: models.map { ($0.name, $0) })

        XCTAssertEqual(byName["qwen3:8b"]?.isRemote, false)
        XCTAssertEqual(byName["alias-host:latest"]?.isRemote, true)
        XCTAssertEqual(byName["alias-model:latest"]?.isRemote, true)
        XCTAssertEqual(byName["gemma4:cloud"]?.isRemote, true)
        XCTAssertEqual(byName["deepseek-v3.1:671b-cloud"]?.isRemote, true)
        XCTAssertEqual(byName["my-cloud"]?.isRemote, false)
        XCTAssertEqual(byName["my-cloud:latest"]?.isRemote, false)
        XCTAssertEqual(byName["local-whitespace:latest"]?.isRemote, false)
        XCTAssertFalse(OllamaService.isRemoteModelName("registry.local:5000/my-cloud"))
        XCTAssertTrue(OllamaService.isRemoteModelName("  Gemma4:CLOUD "))
    }

    func testMatchingModelAndIsRemoteModelResolveExactAndImplicitLatest() {
        let models = [
            OllamaService.Model(name: "llama3.2:latest", parameterSize: "3.2B", bytes: 1, isRemote: false),
            OllamaService.Model(name: "qwen3:8b", parameterSize: "8.2B", bytes: 2, isRemote: false),
            OllamaService.Model(name: "custom-alias:latest", parameterSize: "", bytes: 0, isRemote: true)
        ]

        XCTAssertEqual(OllamaService.matchingModel(named: "llama3.2", in: models)?.name, "llama3.2:latest")
        XCTAssertEqual(OllamaService.matchingModel(named: "  llama3.2:latest ", in: models)?.name, "llama3.2:latest")
        XCTAssertEqual(OllamaService.matchingModel(named: "custom-alias", in: models)?.name, "custom-alias:latest")
        XCTAssertNil(OllamaService.matchingModel(named: "llama3.2:3b", in: models))

        XCTAssertTrue(OllamaService.isRemoteModel("gemma4:cloud", in: models))
        XCTAssertTrue(OllamaService.isRemoteModel("custom-alias", in: models))
        XCTAssertFalse(OllamaService.isRemoteModel("llama3.2", in: models))
        XCTAssertFalse(OllamaService.isRemoteModel("qwen3:8b", in: models))
    }

    func testBaseURLFromOpenAIEndpointStripsV1() {
        XCTAssertEqual(
            OllamaService.baseURL(fromOpenAIEndpoint: URL(string: "http://localhost:11434/v1")!),
            URL(string: "http://localhost:11434")!)
        XCTAssertEqual(
            OllamaService.baseURL(fromOpenAIEndpoint: URL(string: "http://localhost:11434/v1/")!),
            URL(string: "http://localhost:11434")!)
        XCTAssertEqual(
            OllamaService.baseURL(fromOpenAIEndpoint: URL(string: "http://127.0.0.1:22434/v1")!),
            URL(string: "http://127.0.0.1:22434")!)
        XCTAssertEqual(
            OllamaService.baseURL(fromOpenAIEndpoint: URL(string: "http://localhost:11434")!),
            URL(string: "http://localhost:11434")!)
    }

    func testFetchModelsMapsUnreachableInvalidAndValidResponses() async {
        OllamaFetchStubProtocol.mode.withLock { $0 = .urlError(.cannotConnectToHost) }
        let unreachable = await OllamaService.fetchModels(session: makeStubSession())
        XCTAssertEqual(unreachable, .unreachable)

        OllamaFetchStubProtocol.mode.withLock { $0 = .urlError(.timedOut) }
        let timedOut = await OllamaService.fetchModels(session: makeStubSession())
        XCTAssertEqual(timedOut, .unreachable)

        OllamaFetchStubProtocol.mode.withLock { $0 = .http(status: 500, body: Data("err".utf8)) }
        let serverError = await OllamaService.fetchModels(session: makeStubSession())
        XCTAssertEqual(serverError, .invalidResponse)

        OllamaFetchStubProtocol.mode.withLock { $0 = .http(status: 200, body: Data("not json".utf8)) }
        let malformed = await OllamaService.fetchModels(session: makeStubSession())
        XCTAssertEqual(malformed, .invalidResponse)

        let validBody = Data(#"{"models":[{"name":"qwen3:8b","size":10},{"name":"gemma4:cloud","size":0}]}"#.utf8)
        OllamaFetchStubProtocol.mode.withLock { $0 = .http(status: 200, body: validBody) }
        let valid = await OllamaService.fetchModels(session: makeStubSession())
        XCTAssertEqual(
            valid,
            .models([
                OllamaService.Model(name: "qwen3:8b", parameterSize: "", bytes: 10, isRemote: false),
                OllamaService.Model(name: "gemma4:cloud", parameterSize: "", bytes: 0, isRemote: true)
            ]))
    }

    private func makeStubSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OllamaFetchStubProtocol.self]
        return URLSession(configuration: configuration)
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

        let models = await OllamaService.models(session: session)
        XCTAssertNil(models)
        XCTAssertEqual(
            OllamaRedirectStubProtocol.requestedURLs.withLock { $0 },
            [OllamaService.baseURL.appendingPathComponent("api/tags")])
    }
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

private final class OllamaFetchStubProtocol: URLProtocol {
    enum Mode: Sendable {
        case urlError(URLError.Code)
        case http(status: Int, body: Data)
    }

    static let mode = Mutex<Mode>(.urlError(.cannotConnectToHost))

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        switch Self.mode.withLock({ $0 }) {
        case .urlError(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case .http(let status, let body):
            let response = HTTPURLResponse(
                url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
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
