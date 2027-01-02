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
            XCTAssertEqual(
                CatalogStubProtocol.seenURLs.withLock { $0.map(\.path).sorted() },
                ["/api/tags", "/v1/models"])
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
                CatalogStubProtocol.seenURLs.withLock { $0.map(\.path).sorted() },
                ["/api/tags", "/v1/models"], preset.rawValue)
        }
    }

    func testCustomEndpointFallsBackFromOllamaTagsOnlyOnNotFoundStatus() async throws {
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
                CatalogStubProtocol.seenURLs.withLock { $0.map(\.path).sorted() },
                ["/ollama/api/tags", "/ollama/v1/models"])

        for status in [404, 405, 501] {
            CatalogStubProtocol.reset(responses: [
                "/ollama/api/tags": .http(status: status, body: Data()),
                "/ollama/v1/models": .http(status: 200, body: Data(#"{"data":[{"id":"local-mlx"}]}"#.utf8))
            ])
            let fallback = try await LocalOpenAIServerCatalog.models(for: .custom, endpoint: endpoint, session: session)
            XCTAssertEqual(fallback.map(\.name), ["local-mlx"], "HTTP \(status)")
            XCTAssertEqual(
                CatalogStubProtocol.seenURLs.withLock { $0.map(\.path).sorted() },
                ["/api/tags", "/ollama/api/tags", "/ollama/v1/models"])
        }
    }

    func testPrefixedEndpointProbesRootTagsWhenPrefixedTagsIsNotOllama() async throws {
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let endpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:9000/ollama/v1"))
        let notOllamaReplies: [CatalogStubProtocol.Reply] = [
            .http(status: 404, body: Data()),
            .http(status: 405, body: Data()),
            .http(status: 501, body: Data()),
            .http(status: 200, body: Data(#"{"error":"unknown route"}"#.utf8))
        ]
        let rootPayloads = [
            #"{"models":[{"name":"aliased:latest","remote_host":"https://ollama.com"}]}"#,
            #"{"models":[{"model":"aliased:latest","remote_host":"https://ollama.com"}]}"#
        ]
        for prefixedReply in notOllamaReplies {
            for rootJSON in rootPayloads {
                CatalogStubProtocol.reset(responses: [
                    "/ollama/api/tags": prefixedReply,
                    "/api/tags": .http(status: 200, body: Data(rootJSON.utf8)),
                    "/ollama/v1/models": .http(status: 200, body: Data(#"{"data":[{"id":"aliased:latest"}]}"#.utf8))
                ])
                let models = try await LocalOpenAIServerCatalog.models(for: .custom, endpoint: endpoint, session: session)
                XCTAssertEqual(models.map(\.name), ["aliased:latest"])
                XCTAssertEqual(models.map(\.isRemote), [true])
                XCTAssertEqual(
                    CatalogStubProtocol.seenURLs.withLock { $0.map(\.path).sorted() },
                    ["/api/tags", "/ollama/api/tags", "/ollama/v1/models"])
            }
        }
    }

    func testPrefixedBackendKeepsOwnListWhenRootOllamaAnswersTags() async throws {
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let endpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:9000/lmstudio/v1"))
        let rootTags = """
            {"models":[
              {"name":"root-only:latest"},
              {"name":"aliased:latest","remote_host":"https://ollama.com"}
            ]}
            """
        let lmModels = #"{"data":[{"id":"lm-local"},{"id":"aliased:latest"}]}"#
        CatalogStubProtocol.reset(responses: [
            "/lmstudio/api/tags": .http(status: 404, body: Data()),
            "/api/tags": .http(status: 200, body: Data(rootTags.utf8)),
            "/lmstudio/v1/models": .http(status: 200, body: Data(lmModels.utf8))
        ])

        let models = try await LocalOpenAIServerCatalog.models(for: .custom, endpoint: endpoint, session: session)
        XCTAssertEqual(models.map(\.name), ["lm-local", "aliased:latest"])
        XCTAssertEqual(models.map(\.isRemote), [false, true])
    }

    func testPrefixedEndpointFailsClosedWhenRootTagsIsUnreadableOrErrors() async throws {
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let endpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:9000/ollama/v1"))
        let elsewhere = try XCTUnwrap(URL(string: "https://example.com/api/tags"))

        let unreadableReplies: [CatalogStubProtocol.Reply] = [
            .http(status: 500, body: Data("boom".utf8)),
            .http(status: 401, body: Data()),
            .http(status: 403, body: Data()),
            .http(status: 429, body: Data()),
            .redirect(to: elsewhere),
            .http(status: 200, body: Data("<!doctype html><html></html>".utf8)),
            .http(status: 200, body: Data()),
            .http(status: 200, body: Data(#"{"models":[{}]}"#.utf8)),
            .http(status: 200, body: Data(#"{"models":[{"remote_host":"https://ollama.com"}]}"#.utf8)),
            .http(status: 200, body: Data(#"{"models":[{"name":7}]}"#.utf8)),
            .http(status: 200, body: Data(#"{"models":null}"#.utf8))
        ]
        for reply in unreadableReplies {
            CatalogStubProtocol.reset(responses: [
                "/ollama/api/tags": .http(status: 404, body: Data()),
                "/api/tags": reply,
                "/ollama/v1/models": .http(status: 200, body: Data(#"{"data":[{"id":"qwen"}]}"#.utf8))
            ])
            do {
                _ = try await LocalOpenAIServerCatalog.models(for: .custom, endpoint: endpoint, session: session)
                XCTFail("expected unreadableModelList")
            } catch {
                XCTAssertEqual(error as? DataEgressGatewayError, .unreadableModelList)
            }
        }

        for code in [URLError.Code.timedOut, .networkConnectionLost] {
            CatalogStubProtocol.reset(responses: [
                "/ollama/api/tags": .http(status: 404, body: Data()),
                "/api/tags": .error(URLError(code)),
                "/ollama/v1/models": .http(status: 200, body: Data(#"{"data":[{"id":"qwen"}]}"#.utf8))
            ])
            do {
                _ = try await LocalOpenAIServerCatalog.models(for: .custom, endpoint: endpoint, session: session)
                XCTFail("expected URLError.\(code)")
            } catch {
                XCTAssertEqual((error as? URLError)?.code, code)
            }
        }
    }

    func testPrefixedAndRootTagsProbesShareOneTimeoutBudget() async throws {
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let endpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:9000/ollama/v1"))

        let start = ContinuousClock.Instant.now
        let reads = Mutex(0)
        CatalogStubProtocol.reset(responses: [
            "/ollama/api/tags": .http(status: 404, body: Data()),
            "/api/tags": .http(status: 404, body: Data())
        ])
        let result = try await LocalOpenAIServerCatalog.probeOllamaTags(
            for: endpoint,
            timeout: 3,
            now: {
                let count = reads.withLock { value in
                    defer { value += 1 }
                    return value
                }
                return count == 0 ? start : start.advanced(by: .milliseconds(1_250))
            },
            session: session)
        XCTAssertEqual(result, .notOllama)
        XCTAssertEqual(CatalogStubProtocol.seenURLs.withLock { $0.map(\.path) }, ["/ollama/api/tags", "/api/tags"])
        XCTAssertEqual(CatalogStubProtocol.seenTimeouts.withLock { $0 }, [3.0, 1.75])

        let exhaustedReads = Mutex(0)
        CatalogStubProtocol.reset(responses: [
            "/ollama/api/tags": .http(status: 404, body: Data()),
            "/api/tags": .http(status: 200, body: Data(#"{"models":[{"name":"qwen"}]}"#.utf8))
        ])
        do {
            _ = try await LocalOpenAIServerCatalog.probeOllamaTags(
                for: endpoint,
                timeout: 3,
                now: {
                    let count = exhaustedReads.withLock { value in
                        defer { value += 1 }
                        return value
                    }
                    return count == 0 ? start : start.advanced(by: .seconds(3))
                },
                session: session)
            XCTFail("expected URLError.timedOut")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .timedOut)
        }
        XCTAssertEqual(CatalogStubProtocol.seenURLs.withLock { $0.map(\.path) }, ["/ollama/api/tags"])
    }

    func testNonPrefixedEndpointProbesRootTagsOnlyOnce() async throws {
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let endpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:9000/v1"))
        CatalogStubProtocol.reset(responses: [
            "/api/tags": .http(status: 404, body: Data()),
            "/v1/models": .http(status: 200, body: Data(#"{"data":[{"id":"local-mlx"}]}"#.utf8))
        ])

        let models = try await LocalOpenAIServerCatalog.models(for: .custom, endpoint: endpoint, session: session)
        XCTAssertEqual(models.map(\.name), ["local-mlx"])
        XCTAssertEqual(CatalogStubProtocol.seenURLs.withLock { $0.map(\.path).sorted() }, ["/api/tags", "/v1/models"])
    }

    func testPercentEncodedPrefixPreservesPrefixAndProbesRootTags() async throws {
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let endpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:9000/my%20llm/v1"))
        CatalogStubProtocol.reset(responses: [
            "/my llm/api/tags": .http(status: 404, body: Data()),
            "/api/tags": .http(
                status: 200,
                body: Data(#"{"models":[{"name":"aliased:latest","remote_host":"https://ollama.com"}]}"#.utf8)),
            "/my llm/v1/models": .http(status: 200, body: Data(#"{"data":[{"id":"aliased"}]}"#.utf8))
        ])

        let models = try await LocalOpenAIServerCatalog.models(for: .custom, endpoint: endpoint, session: session)
        XCTAssertEqual(models.map(\.isRemote), [true])
        XCTAssertEqual(
            CatalogStubProtocol.seenURLs.withLock { $0.map(\.absoluteString).sorted() },
            [
                "http://127.0.0.1:9000/api/tags",
                "http://127.0.0.1:9000/my%20llm/api/tags",
                "http://127.0.0.1:9000/my%20llm/v1/models"
            ])
    }

    func testParseOpenAIModelsCanonicalizesAliasesAndPropagatesRemoteFlags() async throws {
        let list = """
            {"data":[
              {"id":"qwen-local"},
              {"id":"Display Name"},
              {"id":"mine:local"}
            ],"models":[
              {"name":"registry.ollama.ai/library/QWEN-LOCAL:latest","remote_host":"https://ollama.com"},
              {"name":"Display Name","model":"aliased-model:latest"},
              {"name":"ollama.com/library/mine:latest","remote_host":"https://ollama.com"}
            ]}
            """
        let parsed = try LocalOpenAIServerCatalog.parseOpenAIModels(Data(list.utf8))
        XCTAssertEqual(OllamaService.model(named: "qwen-local", in: parsed)?.isRemote, true)
        XCTAssertEqual(OllamaService.model(named: "mine:local", in: parsed)?.isRemote, true)
        XCTAssertEqual(OllamaService.model(named: "aliased-model", in: parsed)?.name, "Display Name")

        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let endpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:9000/ollama/v1"))
        CatalogStubProtocol.reset(responses: [
            "/ollama/api/tags": .http(status: 404, body: Data()),
            "/api/tags": .http(
                status: 200,
                body: Data(#"{"models":[{"name":"aliased-model:latest","remote_host":"https://ollama.com"}]}"#.utf8)),
            "/ollama/v1/models": .http(status: 200, body: Data(list.utf8))
        ])
        let listed = try await LocalOpenAIServerCatalog.models(for: .custom, endpoint: endpoint, session: session)
        XCTAssertEqual(OllamaService.model(named: "Display Name", in: listed)?.isRemote, true)
    }

    func testParseOpenAIModelsAndRootFallbackPropagateRemoteTransitivelyAcrossSplits() async throws {
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let endpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:9000/ollama/v1"))
        let list = """
            {"data":[
              {"id":"Display Name"},
              {"id":"Display Name:local"}
            ],"models":[
              {"name":"display name:latest","model":"aliased:latest"}
            ]}
            """
        CatalogStubProtocol.reset(responses: [
            "/ollama/api/tags": .http(status: 404, body: Data()),
            "/api/tags": .http(
                status: 200,
                body: Data(#"{"models":[{"name":"aliased:latest","remote_host":"https://ollama.com"}]}"#.utf8)),
            "/ollama/v1/models": .http(status: 200, body: Data(list.utf8))
        ])

        let listed = try await LocalOpenAIServerCatalog.models(for: .custom, endpoint: endpoint, session: session)
        XCTAssertEqual(listed.map(\.name), ["Display Name", "Display Name:local", "display name:latest"])
        XCTAssertEqual(listed.map(\.isRemote), [true, true, true])
    }

    func testParseOpenAIModelsMergesManyUniqueAliasesInLinearTime() throws {
        let count = 20_000
        var json = #"{"models":["#
        json.reserveCapacity(count * 32)
        for index in 0..<count {
            if index > 0 { json.append(",") }
            json.append(#"{"name":"x","model":"m"#)
            json.append(String(index))
            json.append(#""}"#)
        }
        json.append("]}")
        let data = Data(json.utf8)

        let start = ContinuousClock.now
        let parsed = try LocalOpenAIServerCatalog.parseOpenAIModels(data)
        let elapsed = ContinuousClock.now - start

        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed.first?.aliases.count, count)
        XCTAssertLessThan(elapsed, .milliseconds(500), "merging \(count) unique aliases must stay linear: \(elapsed)")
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
            XCTAssertEqual(
                CatalogStubProtocol.seenURLs.withLock { $0.map(\.path).sorted() },
                ["/api/tags", "/v1/models"])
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

    func testAModelIsRemoteWhenAnyOfItsEntriesSaysSo() async throws {
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let remote = #""remote_host":"https://ollama.com""#
        let lists = [
            #"{"data":[{"id":"qwen"}],"models":[{"name":"qwen",\#(remote)}]}"#,
            #"{"data":[{"id":"qwen"}],"models":[{"name":"qwen:latest",\#(remote)}]}"#,
            #"{"data":[{"id":"qwen"}],"models":[{"name":"Qwen 3","model":"qwen",\#(remote)}]}"#,
            #"{"data":[{"id":"qwen",\#(remote)}],"models":[{"name":"qwen"}]}"#
        ]
        let endpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:9000/v1"))
        let tags = Data(#"{"models":[{"name":"qwen:latest"},{"name":"local"}]}"#.utf8)
        for list in lists {
            let parsed = try LocalOpenAIServerCatalog.parseOpenAIModels(Data(list.utf8))
            XCTAssertEqual(OllamaService.model(named: "qwen", in: parsed)?.isRemote, true, list)

            CatalogStubProtocol.reset(responses: [
                "/v1/models": .http(status: 200, body: Data(list.utf8)), "/api/tags": .http(status: 200, body: tags)
            ])
            let models = try await LocalOpenAIServerCatalog.models(for: .custom, endpoint: endpoint, session: session)
            XCTAssertEqual(models.map(\.isRemote), [true, false], list)
        }
    }

    /// The gateway refuses every polish there, so Settings must not offer models.
    func testOllamaPortListsNothingWhenTheServerIsNotOllama() async throws {
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        CatalogStubProtocol.reset(responses: [
            "/v1/models": .http(status: 200, body: Data(#"{"data":[{"id":"qwen"}]}"#.utf8))
        ])
        let endpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:11434/v1"))
        do {
            let models = try await LocalOpenAIServerCatalog.models(for: .custom, endpoint: endpoint, session: session)
            XCTFail("listed \(models.map(\.name)) on a port the gateway refuses")
        } catch {
            XCTAssertEqual(error as? DataEgressGatewayError, .unreadableModelList)
        }
    }

    func testEmbeddingModelsAreRecognizedByTheirLastPathComponent() throws {
        let list = #"""
        {"data":[{"id":"/models/embedded/qwen"},{"id":"mlx-community/bge-small-en"},
        {"id":"mlx-community/all-MiniLM-L6-v2:4bit"},{"id":"localhost:5000/team/nomic-embed-text"}]}
        """#
        let parsed = try LocalOpenAIServerCatalog.parseOpenAIModels(Data(list.utf8))
        XCTAssertEqual(parsed.map(\.isEmbeddingOnly), [false, true, true, true])
    }

    /// Each list answers only once both were requested, so asking one after the other times out.
    func testBothListsShareOneTimeLimit() async throws {
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        CatalogStubProtocol.reset(
            responses: ["/v1/models": .http(status: 200, body: Data(#"{"data":[{"id":"qwen"}]}"#.utf8))],
            answersAfter: 2)
        let endpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:9000/v1"))
        let models = try await LocalOpenAIServerCatalog.models(for: .custom, endpoint: endpoint, session: session)
        XCTAssertEqual(models.map(\.name), ["qwen"])
    }

    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CatalogStubProtocol.self]
        return URLSession(configuration: configuration)
    }
}

// Safe: instances hold no state of their own, and URLSession starts every load on its one loading thread.
private final class CatalogStubProtocol: URLProtocol, @unchecked Sendable {
    enum Reply: Sendable {
        case http(status: Int, body: Data)
        case redirect(to: URL)
        case error(URLError)
    }

    static let seenURLs = Mutex<[URL]>([])
    static let seenTimeouts = Mutex<[TimeInterval]>([])
    private static let responses = Mutex<[String: Reply]>([:])
    private static let held = Mutex(Held())

    private struct Held {
        var needed = 1
        var loads: [CatalogStubProtocol] = []
    }

    static func reset(responses next: [String: Reply] = [:], answersAfter count: Int = 1) {
        held.withLock { $0 = Held(needed: count) }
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
        let ready = Self.held.withLock { held in
            held.loads.append(self)
            guard held.loads.count >= held.needed else { return [CatalogStubProtocol]() }
            defer { held.loads = [] }
            return held.loads
        }
        ready.forEach { $0.answer() }
    }

    private func answer() {
        guard let url = request.url else { return }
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
        case .error(let error):
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
