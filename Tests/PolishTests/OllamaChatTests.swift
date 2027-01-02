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
        XCTAssertEqual(body["chat_template_kwargs"] as? [String: Bool], ["enable_thinking": false])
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

    func testAFailedStatusNamesItsCodeWithoutReflectedBody() {
        let reflected = "reflected private dictation"
        XCTAssertThrowsError(
            try OpenAICompatibleChatCodec.responseContent(data: Data(reflected.utf8), statusCode: 503)
        ) { error in
            XCTAssertEqual(error as? PolishProviderError, .providerFailed("HTTP 503"))
            XCTAssertFalse(error.localizedDescription.contains(reflected))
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
        for remote in [
            "gemma4:cloud/",
            "gemma4:cloud//",
            " gemma4:cloud\n",
            "gemma4:cloud /",
            "deepseek-v3.1:671B-Cloud/",
            "registry.local:5000/org/gemma4:cloud/",
            "gemma4:cloud:local",
            "gpt-oss:120b-cloud:local",
            "gemma4:cloud:LOCAL",
            "gemma4:cloud:local/"
        ] {
            XCTAssertTrue(OllamaService.isRemoteModelName(remote), remote)
        }
        for local in [
            "registry.local:5000/my-cloud",
            "registry.local:5000/my-cloud/",
            "registry.local:5000/my-cloud:local",
            "gemma4:cloud/extra",
            "mine:local",
            "qwen3:8b:local",
            "qwen3:8b/"
        ] {
            XCTAssertFalse(OllamaService.isRemoteModelName(local), local)
        }
    }

    func testParseModelsSupportsModelAliasesPropagatesRemoteAndRejectsNamelessEntries() throws {
        let json = """
            {"models":[
              {"model":"local-only:latest"},
              {"model":"remote-only:latest","remote_host":"https://ollama.com"},
              {"name":"Display Name","model":"aliased-model:latest","remote_host":"https://ollama.com"},
              {"name":"Friendly","model":"gemma4:cloud"},
              {"name":"dup-local:latest"},
              {"name":"registry.ollama.ai/library/DUP-LOCAL:latest","remote_host":"https://ollama.com"},
              {"name":"mine:local"},
              {"name":"mine:latest","remote_host":"https://ollama.com"}
            ]}
            """
        let models = try OllamaService.parseModels(Data(json.utf8))
        XCTAssertEqual(models.map(\.name), [
            "local-only:latest",
            "remote-only:latest",
            "Display Name",
            "Friendly",
            "dup-local:latest",
            "registry.ollama.ai/library/DUP-LOCAL:latest",
            "mine:local",
            "mine:latest"
        ])
        XCTAssertEqual(models.map(\.isRemote), [false, true, true, true, true, true, true, true])
        XCTAssertEqual(OllamaService.model(named: "aliased-model", in: models)?.isRemote, true)
        XCTAssertEqual(OllamaService.model(named: "local-only", in: models)?.isRemote, false)

        for invalid in [
            #"{"models":[{"name":7}]}"#,
            #"{"models":[{}]}"#,
            #"{"models":[{"name":"   "}]}"#,
            #"{"models":[{"id":"qwen"}]}"#,
            #"{"models":[{"remote_host":"https://ollama.com"}]}"#,
            #"{"models":[{"name":"library/"}]}"#,
            #"{"models":[{"name":"library/","remote_host":"https://ollama.com"}]}"#,
            #"{"models":[{"name":"registry.ollama.ai/library/"}]}"#,
            #"{"models":[{"name":"ollama.com/"}]}"#
        ] {
            XCTAssertThrowsError(try OllamaService.parseModels(Data(invalid.utf8)), invalid)
        }

        let prefixWithModel = try OllamaService.parseModels(
            Data(#"{"models":[{"name":"library/","model":"qwen:latest"}]}"#.utf8))
        XCTAssertEqual(prefixWithModel.map(\.name), ["qwen:latest"])
        XCTAssertEqual(prefixWithModel.first?.aliases, [])

        let transitive = try OllamaService.parseModels(Data("""
            {"models":[
              {"name":"alias-c","model":"alias-b"},
              {"name":"alias-b","model":"alias-a"},
              {"name":"alias-a","remote_host":"https://ollama.com"}
            ]}
            """.utf8))
        XCTAssertEqual(transitive.map(\.isRemote), [true, true, true])
        XCTAssertEqual(OllamaService.model(named: "alias-c", in: transitive)?.isRemote, true)
    }

    func testModelLookupNormalizesAliasesLocalSuffixAndPrefersRemote() {
        let models: [OllamaService.Model] = [
            .init(name: "qwen-local:latest", parameterSize: "", bytes: 0),
            .init(name: "qwen3:8b", parameterSize: "", bytes: 0),
            .init(name: "llama3.2:latest", parameterSize: "", bytes: 0),
            .init(name: "bare-model", parameterSize: "", bytes: 0),
            .init(name: "hf.co/Org/Model:Q4_K_M", parameterSize: "", bytes: 0),
            .init(name: "notes:latest", parameterSize: "", bytes: 0, isRemote: true),
            .init(name: "mine:local", parameterSize: "", bytes: 0),
            .init(name: "mine:latest", parameterSize: "", bytes: 0, isRemote: true),
            .init(name: "dual:latest", parameterSize: "", bytes: 0),
            .init(name: "registry.ollama.ai/library/DUAL:latest", parameterSize: "", bytes: 0, isRemote: true)
        ]

        for query in [
            "QWEN-LOCAL",
            "  qwen-local  ",
            "library/qwen-local",
            "ollama.com/library/qwen-local",
            "registry.ollama.ai/library/qwen-local:latest",
            "qwen-local:local"
        ] {
            XCTAssertEqual(OllamaService.model(named: query, in: models)?.name, "qwen-local:latest", query)
        }

        XCTAssertEqual(OllamaService.model(named: "qwen3:8b:local", in: models)?.name, "qwen3:8b")
        XCTAssertEqual(OllamaService.model(named: "llama3.2:LOCAL", in: models)?.name, "llama3.2:latest")
        XCTAssertEqual(OllamaService.model(named: "bare-model:latest", in: models)?.name, "bare-model")
        XCTAssertEqual(OllamaService.model(named: "hf.co/org/model:q4_k_m", in: models)?.name, "hf.co/Org/Model:Q4_K_M")
        XCTAssertEqual(OllamaService.model(named: "notes:local", in: models)?.isRemote, true)
        XCTAssertEqual(OllamaService.model(named: "mine:local", in: models)?.isRemote, true)
        XCTAssertEqual(OllamaService.model(named: "dual", in: models)?.isRemote, true)

        for unmatched in [
            "ollama.com/qwen-local",
            "registry.ollama.ai/qwen-local",
            "registry.ollama.ai/ollama.com/qwen-local",
            "https://registry.ollama.ai/library/notes",
            "qwen3:8b:local:local"
        ] {
            XCTAssertNil(OllamaService.model(named: unmatched, in: models), unmatched)
        }

        let literalLocal = [OllamaService.Model(name: "mine:local", parameterSize: "", bytes: 0)]
        XCTAssertEqual(OllamaService.model(named: "mine:local", in: literalLocal)?.name, "mine:local")
    }

    func testWithoutLocalSuffixRejectsEmptyOrSlashTerminatedNames() {
        for invalid in [
            "foo:local/",
            "foo:local///",
            "localhost:local/",
            "localhost:local/model",
            ":local",
            "library/:local"
        ] {
            XCTAssertNil(OllamaService.withoutLocalSuffix(invalid), invalid)
        }
        XCTAssertEqual(OllamaService.withoutLocalSuffix("qwen3:8b:local"), "qwen3:8b")
        XCTAssertEqual(OllamaService.withoutLocalSuffix("  qwen-local:LOCAL  "), "qwen-local")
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

    func testEmbeddingOnlyModelsAreFlaggedFromCapabilitiesOrElseByName() throws {
        let json = """
            {"models":[
              {"name":"qwen3.5:4b","capabilities":["completion","tools","thinking"]},
              {"name":"qwen3-embedding:0.6b","capabilities":["tools","thinking","embedding"]},
              {"name":"paraphrase-multilingual:latest","capabilities":["embedding"]},
              {"name":"embedded-chat:latest","capabilities":["completion","embedding"]},
              {"name":"nomic-embed-text:latest"},
              {"name":"bge-m3:latest"},
              {"name":"all-minilm:22m"},
              {"name":"llama3.2:3b"}
            ]}
            """
        let models = try OllamaService.parseModels(Data(json.utf8))
        XCTAssertEqual(models.map(\.isEmbeddingOnly), [false, true, true, false, true, true, true, false])
    }

    func testRecommendedModelsScaleWithPhysicalMemory() {
        let gib: UInt64 = 1_024 * 1_024 * 1_024
        let names = [8, 16, 24, 36].map { OllamaService.recommendedModels(physicalMemory: $0 * gib).map(\.name) }
        XCTAssertEqual(names, [
            ["qwen3.5:2b", "gemma4:e2b"],
            ["qwen3.5:4b", "gemma4:e4b"],
            ["qwen3.5:4b", "gemma4:e4b"],
            ["qwen3.5:9b", "ministral-3:8b", "gemma4:e4b"]
        ])
    }

    func testInstallationStateOffersTheAppOnlyWhenThereIsOne() {
        let home = URL(fileURLWithPath: "/scratch")
        func state(_ installed: String...) -> OllamaService.InstallationState {
            OllamaService.installationState(homeDirectory: home) { installed.contains($0) }
        }
        XCTAssertEqual(state(), .notInstalled)
        XCTAssertEqual(state("/opt/homebrew/bin/ollama"), .installedNotRunning(app: nil))
        XCTAssertEqual(
            state("/scratch/Applications/Ollama.app"),
            .installedNotRunning(app: home.appendingPathComponent("Applications/Ollama.app")))
    }

    func testThinkingIsAskedOncePerModelAndNeverForACloudTag() async {
        let session = OllamaStubProtocol.session(#"{"capabilities":["completion","thinking"]}"#)
        defer { session.invalidateAndCancel() }

        let cloud = await OllamaService.supportsThinking(model: "gemma4:cloud", session: session)
        XCTAssertFalse(cloud)
        XCTAssertEqual(OllamaStubProtocol.requestedPaths.withLock { $0 }, [])

        for _ in 0..<2 {
            let thinks = await OllamaService.supportsThinking(model: "thinking-once:4b", session: session)
            XCTAssertTrue(thinks)
        }
        XCTAssertEqual(OllamaStubProtocol.requestedPaths.withLock { $0 }, ["/api/show"])
    }

    func testAnUnansweredThinkingQuestionIsAskedAgain() async {
        let session = OllamaStubProtocol.session("{}")
        defer { session.invalidateAndCancel() }

        let unknown = await OllamaService.supportsThinking(model: "thinking-later:4b", session: session)
        XCTAssertFalse(unknown)
        OllamaStubProtocol.body.withLock { $0 = #"{"capabilities":["thinking"]}"# }
        let known = await OllamaService.supportsThinking(model: "thinking-later:4b", session: session)
        XCTAssertTrue(known)
    }

    func testPullProgressAddsUpLayersWhicheverComesFirst() async throws {
        let session = OllamaStubProtocol.session("""
            {"status":"pulling manifest"}
            {"status":"pulling a","digest":"a","total":100}
            {"status":"pulling a","digest":"a","completed":100,"total":100}
            {"status":"pulling b","digest":"b","completed":400,"total":900}
            {"status":"pulling b","digest":"b","completed":900,"total":900}
            {"status":"success"}
            """)
        defer { session.invalidateAndCancel() }

        let seen = Mutex<[OllamaService.PullProgress]>([])
        try await OllamaService.pull(model: "qwen3.5:4b", expectedBytes: 1_000, session: session) { progress in
            seen.withLock { $0.append(progress) }
        }
        let events = seen.withLock { $0 }
        XCTAssertEqual(
            events.map(\.status), ["pulling manifest", "pulling a", "pulling a", "pulling b", "pulling b", "success"])
        XCTAssertEqual(events.map(\.fraction), [nil, 0, 0.1, 0.5, 1, 1])
    }

    func testPullFailsOnACloudTagAnErrorOrAStreamCutShort() async {
        let cases = [
            ("gemma4:cloud", #"{"status":"success"}"#),
            ("missing:latest", #"{"error":"pull model manifest: file does not exist"}"#),
            ("qwen3.5:4b", #"{"status":"downloading","completed":50,"total":100}"#)
        ]
        for (model, stream) in cases {
            let session = OllamaStubProtocol.session(stream)
            defer { session.invalidateAndCancel() }
            do {
                try await OllamaService.pull(model: model, expectedBytes: 100, session: session) { _ in }
                XCTFail("\(model) must not look installed")
            } catch {}
        }
    }
}

/// Answers every request with `body` and records the path it was asked for.
private final class OllamaStubProtocol: URLProtocol {
    static let body = Mutex("")
    static let requestedPaths = Mutex<[String]>([])

    static func session(_ body: String) -> URLSession {
        Self.body.withLock { $0 = body }
        requestedPaths.withLock { $0 = [] }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Self.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        Self.requestedPaths.withLock { $0.append(url.path) }
        let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: ok, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.body.withLock { $0 }.utf8))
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
