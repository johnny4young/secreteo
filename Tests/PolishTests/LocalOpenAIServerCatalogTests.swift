import Foundation
@testable import Polish
import Synchronization
import XCTest

final class LocalOpenAIServerCatalogTests: XCTestCase {
    override func setUp() {
        super.setUp()
        CatalogStubProtocol.reset()
    }

    func testPresetDefaultEndpoints() {
        XCTAssertEqual(LocalOpenAIServerPreset.ollama.defaultEndpoint?.absoluteString, "http://localhost:11434/v1")
        XCTAssertEqual(LocalOpenAIServerPreset.lmStudio.defaultEndpoint?.absoluteString, "http://127.0.0.1:1234/v1")
        XCTAssertEqual(LocalOpenAIServerPreset.llamaOrMLX.defaultEndpoint?.absoluteString, "http://127.0.0.1:8080/v1")
        XCTAssertNil(LocalOpenAIServerPreset.custom.defaultEndpoint)
    }

    func testValidateEndpointAcceptsAndNormalizesLoopbackURLs() throws {
        let cases: [(String, String)] = [
            ("http://127.0.0.1:1234", "http://127.0.0.1:1234/v1"),
            ("  http://127.0.0.1:1234/  ", "http://127.0.0.1:1234/v1"),
            ("http://127.0.0.1:1234/v1/", "http://127.0.0.1:1234/v1"),
            ("http://127.0.0.1:1234/v1/chat/completions", "http://127.0.0.1:1234/v1"),
            ("http://127.0.0.1:1234/CHAT/COMPLETIONS/", "http://127.0.0.1:1234/v1"),
            ("http://127.0.0.1:1234/v1/models", "http://127.0.0.1:1234/v1"),
            ("http://127.0.0.1:9000/api/v1", "http://127.0.0.1:9000/api/v1"),
            ("http://127.0.0.1:9000/ollama/v1/chat/completions", "http://127.0.0.1:9000/ollama/v1"),
            ("http://localhost:8080", "http://localhost:8080/v1"),
            ("https://local.localhost:8080/v1", "https://local.localhost:8080/v1"),
            ("http://[::1]:1234", "http://[::1]:1234/v1"),
            ("https://127.0.0.1:8443/v1", "https://127.0.0.1:8443/v1")
        ]
        for (raw, expected) in cases {
            let url = try LocalOpenAIServerCatalog.validateEndpoint(raw).get()
            XCTAssertEqual(url.absoluteString, expected, raw)
        }
    }

    func testValidateEndpointRejectsInvalidOrNonLoopbackURLs() {
        let userInfo = ["demo", "placeholder"].joined(separator: ":")
        let cases: [(String, LocalOpenAIServerCatalog.EndpointValidationError)] = [
            ("", .empty),
            ("   ", .empty),
            ("ftp://127.0.0.1:8080/v1", .unsupportedScheme),
            ("127.0.0.1:8080/v1", .invalidURL),
            ("http:///v1", .missingHost),
            ("http://127.0.0.1:0/v1", .invalidPort),
            ("http://127.0.0.1:70000/v1", .invalidPort),
            ("http://\(userInfo)@127.0.0.1:8080/v1", .disallowedURLComponents),
            ("http://demo@127.0.0.1:8080/v1", .disallowedURLComponents),
            ("http://127.0.0.1:8080/v1?x=1", .disallowedURLComponents),
            ("http://127.0.0.1:8080/v1?", .disallowedURLComponents),
            ("http://127.0.0.1:8080/v1#section", .disallowedURLComponents),
            ("http://127.0.0.1:8080/v1#", .disallowedURLComponents),
            ("https://api.example.com/v1", .notLoopback),
            ("http://192.168.1.20:1234/v1", .notLoopback),
            ("http://127.0.0.1.example.com/v1", .notLoopback),
            ("http://127.+0.+0.+1:8080/v1", .notLoopback),
            ("http://127.0.0.-0:8080/v1", .notLoopback),
            ("http://127.010.0.1:8080/v1", .notLoopback),
            ("http://0127.0.0.1:8080/v1", .notLoopback),
            ("http://127.0.0.1.:8080/v1", .notLoopback),
            ("http://local.localhost:8080/v1", .notLoopback),
            ("http://localhost.:8080/v1", .notLoopback),
            ("http://.localhost:8080/v1", .notLoopback),
            ("http://a..localhost:8080/v1", .notLoopback),
            ("http://foo.localhost..:8080/v1", .notLoopback),
            ("http://%6c%6f%63%61%6c%68%6f%73%74:8080/v1", .notLoopback),
            ("http://127.0.0.1:8080/v1/../admin", .invalidURL),
            ("http://127.0.0.1:8080/v1/./models", .invalidURL),
            ("http://127.0.0.1:8080/v1/..%2f..%2fadmin", .invalidURL),
            ("http://127.0.0.1:8080/v1/%2e%2e/admin", .invalidURL),
            ("http://127.0.0.1:8080/v1/..%5cadmin", .invalidURL)
        ]
        for (raw, expected) in cases {
            switch LocalOpenAIServerCatalog.validateEndpoint(raw) {
            case .success(let url):
                XCTFail("expected \(expected) for \(raw), got \(url.absoluteString)")
            case .failure(let error):
                XCTAssertEqual(error, expected, raw)
            }
        }
    }

    func testParseOpenAIModelsSupportsStandardAndAlternativeShapes() throws {
        let standard = Data(
            """
            {"object":"list","data":[
              {"id":"  qwen2.5-7b-instruct  ","object":"model"},
              {"id":"qwen2.5-7b-instruct","object":"model"},
              {"id":"   ","object":"model"},
              {"id":"text-embedding-custom","type":"embedding"},
              {"id":"batch-vec","type":"embeddings"},
              {"id":"nomic-embed-text-v1.5"},
              {"id":"gemma4:cloud"}
            ]}
            """.utf8)
        let parsed = try LocalOpenAIServerCatalog.parseOpenAIModels(standard)
        XCTAssertEqual(parsed.map(\.name), [
            "qwen2.5-7b-instruct",
            "text-embedding-custom",
            "batch-vec",
            "nomic-embed-text-v1.5",
            "gemma4:cloud"
        ])
        XCTAssertFalse(parsed[0].isEmbeddingOnly)
        XCTAssertFalse(parsed[0].isRemote)
        XCTAssertTrue(parsed[1].isEmbeddingOnly)
        XCTAssertTrue(parsed[2].isEmbeddingOnly)
        XCTAssertTrue(parsed[3].isEmbeddingOnly)
        XCTAssertTrue(parsed[4].isRemote)
        XCTAssertFalse(parsed[4].isEmbeddingOnly)

        let alternative = Data(
            """
            {"models":[
              {"name":"llama-3.2-3b"},
              {"model":"mlx-qwen"},
              {"name":"llama-3.2-3b"},
              {"name":"aliased-host","remote_host":"https://ollama.com"},
              {"model":"aliased-model","remote_model":"gemma4"}
            ]}
            """.utf8)
        let altParsed = try LocalOpenAIServerCatalog.parseOpenAIModels(alternative)
        XCTAssertEqual(altParsed.map(\.name), ["llama-3.2-3b", "mlx-qwen", "aliased-host", "aliased-model"])
        XCTAssertEqual(altParsed.map(\.isRemote), [false, false, true, true])

        XCTAssertEqual(try LocalOpenAIServerCatalog.parseOpenAIModels(Data(#"{"data":[]}"#.utf8)), [])
        XCTAssertThrowsError(try LocalOpenAIServerCatalog.parseOpenAIModels(Data(#"{"error":"denied"}"#.utf8)))
        XCTAssertThrowsError(try LocalOpenAIServerCatalog.parseOpenAIModels(Data("not json".utf8)))
    }

    func testModelsForPresetsUseExpectedPathsAndTimeouts() async throws {
        let session = makeSession()
        defer { session.invalidateAndCancel() }

        for (preset, expectedPort) in [
            (LocalOpenAIServerPreset.lmStudio, 1234),
            (LocalOpenAIServerPreset.llamaOrMLX, 8080)
        ] {
            CatalogStubProtocol.reset(responses: [
                "/api/tags": .http(status: 404, body: Data()),
                "/v1/models": .http(status: 200, body: Data(#"{"data":[{"id":"qwen2.5-7b-instruct"}]}"#.utf8))
            ])
            let endpoint = try XCTUnwrap(preset.defaultEndpoint)
            XCTAssertEqual(endpoint.port, expectedPort)
            let models = try await LocalOpenAIServerCatalog.models(for: preset, endpoint: endpoint, session: session)
            XCTAssertEqual(models.map(\.name), ["qwen2.5-7b-instruct"])
            XCTAssertEqual(CatalogStubProtocol.seenURLs.withLock { $0.map(\.path) }, ["/v1/models", "/api/tags"])
            XCTAssertEqual(CatalogStubProtocol.seenURLs.withLock { $0.map(\.port) }, [expectedPort, expectedPort])
            XCTAssertEqual(CatalogStubProtocol.seenTimeouts.withLock { $0 }, [3, 3])
        }

        CatalogStubProtocol.reset(responses: [
            "/api/tags": .http(status: 200, body: Data(#"{"models":[{"name":"qwen3:8b"}]}"#.utf8))
        ])
        let ollamaModels = try await LocalOpenAIServerCatalog.models(
            for: .ollama, endpoint: try XCTUnwrap(LocalOpenAIServerPreset.ollama.defaultEndpoint), session: session)
        XCTAssertEqual(ollamaModels.map(\.name), ["qwen3:8b"])
        XCTAssertEqual(CatalogStubProtocol.seenURLs.withLock { $0.map(\.path) }, ["/api/tags"])
        XCTAssertEqual(CatalogStubProtocol.seenURLs.withLock { $0.map(\.port) }, [11434])
    }

    func testNamedPresetsProbeOllamaTagsToMatchGatewayEnforcement() async throws {
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        for preset in [LocalOpenAIServerPreset.lmStudio, .llamaOrMLX] {
            CatalogStubProtocol.reset(responses: [
                "/api/tags": .http(
                    status: 200,
                    body: Data(#"{"models":[{"name":"aliased:latest","remote_host":"https://ollama.com"}]}"#.utf8)),
                "/v1/models": .http(status: 200, body: Data(#"{"data":[{"id":"aliased:latest"}]}"#.utf8))
            ])
            let models = try await LocalOpenAIServerCatalog.models(
                for: preset, endpoint: try XCTUnwrap(preset.defaultEndpoint), session: session)
            XCTAssertEqual(models.map(\.isRemote), [true], preset.rawValue)
            XCTAssertEqual(
                CatalogStubProtocol.seenURLs.withLock { $0.map(\.path) }, ["/v1/models", "/api/tags"], preset.rawValue)
        }
    }

    func testCustomEndpointProbesOllamaTagsThenFallsBackOnlyOnNotFoundStatus() async throws {
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let endpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:9000/ollama/v1"))

        CatalogStubProtocol.reset(responses: [
            "/ollama/api/tags": .http(
                status: 200,
                body: Data(#"{"models":[{"name":"aliased:latest","remote_host":"https://ollama.com"}]}"#.utf8)),
            "/ollama/v1/models": .http(status: 200, body: Data(#"{"data":[{"id":"aliased:latest"}]}"#.utf8))
        ])
        let ollamaList = try await LocalOpenAIServerCatalog.models(for: .custom, endpoint: endpoint, session: session)
        XCTAssertEqual(ollamaList.map(\.isRemote), [true])
        XCTAssertEqual(
            CatalogStubProtocol.seenURLs.withLock { $0.map(\.path) }, ["/ollama/v1/models", "/ollama/api/tags"])

        for status in [404, 405, 501] {
            CatalogStubProtocol.reset(responses: [
                "/ollama/api/tags": .http(status: status, body: Data()),
                "/ollama/v1/models": .http(status: 200, body: Data(#"{"data":[{"id":"local-mlx"}]}"#.utf8))
            ])
            let fallback = try await LocalOpenAIServerCatalog.models(for: .custom, endpoint: endpoint, session: session)
            XCTAssertEqual(fallback.map(\.name), ["local-mlx"], "HTTP \(status)")
            XCTAssertEqual(
                CatalogStubProtocol.seenURLs.withLock { $0.map(\.path) },
                ["/ollama/v1/models", "/ollama/api/tags"])
        }
    }

    /// LM Studio answers unknown routes with HTTP 200 and an error object.
    func testLMStudioErrorReplyToTagsFallsBackToOpenAIModels() async throws {
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        CatalogStubProtocol.reset(responses: [
            "/api/tags": .http(
                status: 200, body: Data(#"{"error":"Unexpected endpoint or method. (GET /api/tags)"}"#.utf8)),
            "/v1/models": .http(status: 200, body: Data(#"{"data":[{"id":"qwen2.5-7b-instruct"}]}"#.utf8))
        ])
        let models = try await LocalOpenAIServerCatalog.models(
            for: .lmStudio, endpoint: try XCTUnwrap(LocalOpenAIServerPreset.lmStudio.defaultEndpoint), session: session)
        XCTAssertEqual(models.map(\.name), ["qwen2.5-7b-instruct"])
    }

    /// Some llama-server builds serve `/api/tags` with an empty string as the size.
    func testLlamaServerTagsWithoutANumericSizeAreRead() async throws {
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let tags = #"""
        {"models":[{"name":"qwen.gguf","model":"qwen.gguf","size":"","capabilities":["completion"],
        "details":{"format":"gguf","parameter_size":""}}],"object":"list","data":[{"id":"qwen.gguf"}]}
        """#
        CatalogStubProtocol.reset(responses: [
            "/api/tags": .http(status: 200, body: Data(tags.utf8)),
            "/v1/models": .http(status: 200, body: Data(tags.utf8))
        ])
        let models = try await LocalOpenAIServerCatalog.models(
            for: .llamaOrMLX, endpoint: try XCTUnwrap(LocalOpenAIServerPreset.llamaOrMLX.defaultEndpoint),
            session: session)
        XCTAssertEqual(models, [OllamaService.Model(name: "qwen.gguf", parameterSize: "", bytes: 0)])
    }

    func testCustomEndpointFailsClosedOnRedirectOrUnreadableProbeAndModels() async throws {
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let endpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:9000/v1"))
        let elsewhere = try XCTUnwrap(URL(string: "https://example.com/api/tags"))

        for reply in [
            CatalogStubProtocol.Reply.redirect(to: elsewhere),
            .http(status: 500, body: Data("boom".utf8)),
            .http(status: 200, body: Data("not json".utf8))
        ] {
            CatalogStubProtocol.reset(responses: [
                "/api/tags": reply,
                "/v1/models": .http(status: 200, body: Data(#"{"data":[{"id":"unproven"}]}"#.utf8))
            ])
            do {
                _ = try await LocalOpenAIServerCatalog.models(for: .custom, endpoint: endpoint, session: session)
                XCTFail("expected unreadableModelList")
            } catch {
                XCTAssertEqual(error as? DataEgressGatewayError, .unreadableModelList)
            }
            XCTAssertEqual(CatalogStubProtocol.seenURLs.withLock { $0.map(\.path) }, ["/v1/models", "/api/tags"])
        }

        CatalogStubProtocol.reset(responses: [
            "/v1/models": .redirect(to: try XCTUnwrap(URL(string: "https://example.com/v1/models")))
        ])
        do {
            _ = try await LocalOpenAIServerCatalog.models(for: .lmStudio, endpoint: endpoint, session: session)
            XCTFail("expected unreadableModelList")
        } catch {
            XCTAssertEqual(error as? DataEgressGatewayError, .unreadableModelList)
        }
    }

    /// Tags answer below `/ollama`, but chat would go to `/ollama/chat/completions`, which does not exist.
    func testOllamaBehindAPrefixWithoutTheOpenAIRouteIsNotListed() async throws {
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        CatalogStubProtocol.reset(responses: [
            "/ollama/api/tags": .http(status: 200, body: Data(#"{"models":[{"name":"qwen3:8b"}]}"#.utf8))
        ])
        let endpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:9000/ollama"))
        do {
            let models = try await LocalOpenAIServerCatalog.models(for: .custom, endpoint: endpoint, session: session)
            XCTFail("listed \(models.map(\.name)) for an endpoint that cannot chat")
        } catch {
            XCTAssertEqual(error as? DataEgressGatewayError, .unreadableModelList)
        }
    }

    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CatalogStubProtocol.self]
        return URLSession(configuration: configuration)
    }
}

private final class CatalogStubProtocol: URLProtocol {
    enum Reply: Sendable {
        case http(status: Int, body: Data)
        case redirect(to: URL)
    }

    static let seenURLs = Mutex<[URL]>([])
    static let seenTimeouts = Mutex<[TimeInterval]>([])
    private static let responses = Mutex<[String: Reply]>([:])

    static func reset(responses next: [String: Reply] = [:]) {
        seenURLs.withLock { $0.removeAll() }
        seenTimeouts.withLock { $0.removeAll() }
        responses.withLock { $0 = next }
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        Self.seenURLs.withLock { $0.append(url) }
        Self.seenTimeouts.withLock { $0.append(request.timeoutInterval) }
        let reply = Self.responses.withLock { $0[url.path] } ?? .http(status: 404, body: Data())
        switch reply {
        case .http(let status, let body):
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
            client?.urlProtocolDidFinishLoading(self)
        case .redirect(let target):
            let response = HTTPURLResponse(
                url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}
