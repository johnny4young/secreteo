import Foundation
@testable import Polish
import Synchronization
import XCTest

/// The transport itself, driven through a stubbed session so nothing reaches a real socket.
final class URLSessionDataEgressGatewayTests: XCTestCase {
    private let maximumBytes = URLSessionDataEgressGateway.maximumResponseBytes

    override func setUp() {
        super.setUp()
        EgressStubProtocol.reset()
    }

    func testTheDefaultSessionIgnoresProxiesAndKeepsNothing() {
        let session = URLSessionDataEgressGateway().session
        let configuration = session.configuration

        XCTAssertEqual(configuration.connectionProxyDictionary?.isEmpty, true, "nil would follow the system proxy")
        XCTAssertNil(configuration.urlCache)
        XCTAssertEqual(configuration.requestCachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertNil(configuration.httpCookieStorage)
        XCTAssertFalse(configuration.httpShouldSetCookies)
        XCTAssertNil(configuration.urlCredentialStorage)
        XCTAssertIdentical(session, URLSessionDataEgressGateway().session, "a session per gateway would leak")
    }

    func testAnswerWithinTheCapComesBackWithItsStatus() async throws {
        let body = Data(#"{"choices":[]}"#.utf8)
        for status in [200, 500] {
            EgressStubProtocol.reset(reply: .http(status: status, headers: [:], body: body))
            let (request, metadata) = try polishRequest(endpoint: OllamaService.openAIEndpoint)

            let response = try await perform(request, metadata)

            XCTAssertEqual(response.statusCode, status)
            XCTAssertEqual(response.data, body)
            XCTAssertEqual(
                EgressStubProtocol.requestedURLs.withLock { $0 },
                [OllamaService.baseURL.appendingPathComponent("api/tags"), try XCTUnwrap(request.url)])
        }
    }

    func testADeclaredLengthOverTheCapIsRejectedBeforeReadingTheBody() async throws {
        let declared = maximumBytes + 1
        EgressStubProtocol.reset(reply: .http(
            status: 200, headers: ["Content-Length": "\(declared)"], body: Data("short".utf8)))
        let (request, metadata) = try polishRequest(endpoint: OllamaService.openAIEndpoint)

        await assertRejected(
            request, metadata, with: .responseTooLarge(actualBytes: declared, maximumBytes: maximumBytes))
    }

    func testAnUndeclaredBodyIsReadUpToTheCapAndNoFurther() async throws {
        let (request, metadata) = try polishRequest(endpoint: OllamaService.openAIEndpoint)

        EgressStubProtocol.reset(reply: .http(status: 200, headers: [:], body: Data(count: maximumBytes)))
        let atTheCap = try await perform(request, metadata)
        XCTAssertEqual(atTheCap.data.count, maximumBytes)

        EgressStubProtocol.reset(reply: .http(status: 200, headers: [:], body: Data(count: maximumBytes + 1)))
        await assertRejected(
            request, metadata, with: .responseTooLarge(actualBytes: maximumBytes + 1, maximumBytes: maximumBytes))
    }

    func testAResponseThatIsNotHTTPIsRejected() async throws {
        EgressStubProtocol.reset(reply: .nonHTTP)
        let (request, metadata) = try polishRequest(endpoint: OllamaService.openAIEndpoint)

        await assertRejected(request, metadata, with: .nonHTTPResponse)
    }

    func testADestinationOffThisMacIsRefusedBeforeAnyRequestIsMade() async throws {
        let remote = ["https://api.example.com/v1", "http://192.168.1.20:11434/v1", "http://127.0.0.1.example.com/v1"]
        for endpoint in remote {
            let (request, metadata) = try polishRequest(endpoint: try XCTUnwrap(URL(string: endpoint)))
            await assertRejected(
                request, metadata, with: .invalidMetadata("Dictation polish requires a loopback destination"))
        }
        XCTAssertEqual(EgressStubProtocol.requestedURLs.withLock { $0 }, [], "validation runs before the session")
    }

    func testMetadataNamingLoopbackCannotCarryARemoteRequest() async throws {
        let (remote, _) = try polishRequest(endpoint: try XCTUnwrap(URL(string: "https://api.example.com/v1")))
        let (_, loopbackMetadata) = try polishRequest(endpoint: OllamaService.openAIEndpoint)

        await assertRejected(
            remote, loopbackMetadata, with: .invalidMetadata("destination does not match the network request"))
        XCTAssertEqual(EgressStubProtocol.requestedURLs.withLock { $0 }, [])
    }

    func testARedirectComesBackAsItsOwnResponseAndIsNotFollowed() async throws {
        let elsewhere = try XCTUnwrap(URL(string: "https://api.example.com/v1/chat/completions"))
        EgressStubProtocol.reset(reply: .redirect(to: elsewhere))
        let (request, metadata) = try polishRequest(endpoint: OllamaService.openAIEndpoint)

        let response = try await perform(request, metadata)

        XCTAssertEqual(response.statusCode, EgressStubProtocol.redirectStatus)
        XCTAssertEqual(
            EgressStubProtocol.requestedURLs.withLock { $0 },
            [OllamaService.baseURL.appendingPathComponent("api/tags"), try XCTUnwrap(request.url)])
    }

    func testCloudModelNamesAreRefusedBeforeAnyNetworkCall() async throws {
        for model in ["gemma4:cloud", "deepseek-v3.1:671B-Cloud"] {
            EgressStubProtocol.reset()
            let (request, metadata) = try polishRequest(endpoint: OllamaService.openAIEndpoint, model: model)

            await assertRejected(request, metadata, with: .remoteModelRefused(model))
            XCTAssertEqual(EgressStubProtocol.requestedURLs.withLock { $0 }, [], model)
        }
    }

    func testAliasedRemoteModelInTagsIsRefusedBeforePosting() async throws {
        let payloads = [
            #"{"models":[{"name":"qwen-local:latest","remote_host":"https://ollama.com"}]}"#,
            #"{"models":[{"name":"qwen-local:latest","remote_model":"gemma4"}]}"#
        ]
        for tagsJSON in payloads {
            EgressStubProtocol.reset(tagsReply: .http(status: 200, headers: [:], body: Data(tagsJSON.utf8)))
            let (request, metadata) = try polishRequest(endpoint: OllamaService.openAIEndpoint)

            await assertRejected(request, metadata, with: .remoteModelRefused("qwen-local"))
            XCTAssertEqual(
                EgressStubProtocol.requestedURLs.withLock { $0 },
                [OllamaService.baseURL.appendingPathComponent("api/tags")])
        }
    }

    func testMissingOrUnreadableOllamaModelListFailsClosedBeforePosting() async throws {
        EgressStubProtocol.reset(tagsReply: .http(status: 200, headers: [:], body: Data(#"{"models":[]}"#.utf8)))
        let (request, metadata) = try polishRequest(endpoint: OllamaService.openAIEndpoint)
        await assertRejected(request, metadata, with: .modelNotInstalled("qwen-local"))
        XCTAssertEqual(
            EgressStubProtocol.requestedURLs.withLock { $0 },
            [OllamaService.baseURL.appendingPathComponent("api/tags")])

        let unreadableReplies: [EgressStubProtocol.Reply] = [
            .http(status: 500, headers: [:], body: Data("error".utf8)),
            .http(status: 200, headers: [:], body: Data("not json".utf8)),
            .redirect(to: try XCTUnwrap(URL(string: "https://example.com/api/tags")))
        ]
        for reply in unreadableReplies {
            EgressStubProtocol.reset(tagsReply: reply)
            await assertRejected(request, metadata, with: .unreadableModelList)
            XCTAssertEqual(
                EgressStubProtocol.requestedURLs.withLock { $0 },
                [OllamaService.baseURL.appendingPathComponent("api/tags")])
        }
    }

    func testDirectPolisherEnforcesGatewayCloudRefusalWithoutSendingBody() async throws {
        EgressStubProtocol.reset(tagsReply: .http(
            status: 200,
            headers: [:],
            body: Data(#"{"models":[{"name":"qwen-local:latest","remote_host":"https://ollama.com"}]}"#.utf8)))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [EgressStubProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let polisher = OllamaService.dictationPolisher(
            model: "qwen-local", gateway: URLSessionDataEgressGateway(session: session))

        do {
            _ = try await polisher.polish("hola")
            XCTFail("expected remoteModelRefused")
        } catch {
            XCTAssertEqual(error as? DataEgressGatewayError, .remoteModelRefused("qwen-local"))
        }
        XCTAssertEqual(
            EgressStubProtocol.requestedURLs.withLock { $0 },
            [OllamaService.baseURL.appendingPathComponent("api/tags")])
    }

    func testURLWithUserInfoQueryOrFragmentIsRejectedBeforeAnyRequest() async throws {
        let userInfo = ["demo", "placeholder"].joined(separator: ":")
        let disallowed = [
            "http://\(userInfo)@127.0.0.1:1234/v1",
            "http://demo@127.0.0.1:1234/v1",
            "http://127.0.0.1:1234/v1?x=1",
            "http://127.0.0.1:1234/v1#"
        ]
        for raw in disallowed {
            EgressStubProtocol.reset()
            let (request, metadata) = try polishRequest(endpoint: try XCTUnwrap(URL(string: raw)))
            await assertRejected(
                request, metadata,
                with: .invalidMetadata("destination must not contain credentials, query, or fragment"))
            XCTAssertEqual(EgressStubProtocol.requestedURLs.withLock { $0 }, [], raw)
        }
    }

    func testNonDefaultLoopbackPortProceedsWhenTagsReturnsNotOllama() async throws {
        let endpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:1234/v1"))
        let body = Data(#"{"choices":[]}"#.utf8)
        let lmStudioError = Data(#"{"error":"Unexpected endpoint or method. (GET /api/tags)"}"#.utf8)
        for (status, tags) in [(404, Data()), (405, Data()), (501, Data()), (200, lmStudioError)] {
            EgressStubProtocol.reset(
                reply: .http(status: 200, headers: [:], body: body),
                tagsReply: .http(status: status, headers: [:], body: tags))
            let (request, metadata) = try polishRequest(endpoint: endpoint)
            let response = try await perform(request, metadata)
            XCTAssertEqual(response.statusCode, 200, "HTTP \(status)")
            assertRequested(listsInAnyOrder: ["/api/tags", "/v1/models"], then: ["/v1/chat/completions"])
        }
    }

    func testOllamaPortFailsClosedWhenTagsReturnsNotOllama() async throws {
        for (status, tags) in [(404, Data()), (200, Data(#"{"error":"unknown route"}"#.utf8))] {
            EgressStubProtocol.reset(tagsReply: .http(status: status, headers: [:], body: tags))
            let (request, metadata) = try polishRequest(endpoint: OllamaService.openAIEndpoint)

            await assertRejected(request, metadata, with: .unreadableModelList)
            XCTAssertEqual(EgressStubProtocol.requestedURLs.withLock { $0.map(\.path) }, ["/api/tags"])
        }
    }

    func testNonDefaultPortRefusesAliasedRemoteModelAndPreservesPathPrefix() async throws {
        let endpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:9000/ollama/v1"))
        EgressStubProtocol.reset(tagsReply: .http(
            status: 200,
            headers: [:],
            body: Data(#"{"models":[{"name":"qwen-local:latest","remote_host":"https://ollama.com"}]}"#.utf8)))
        let (request, metadata) = try polishRequest(endpoint: endpoint)

        await assertRejected(request, metadata, with: .remoteModelRefused("qwen-local"))
        assertRequested(listsInAnyOrder: ["/ollama/api/tags", "/ollama/v1/models"])
    }

    func testNonDefaultPortRefusesModelsTheServerDeclaresRemoteOrDoesNotList() async throws {
        let endpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:9000/v1"))
        let cases: [(String, DataEgressGatewayError)] = [
            (#"{"models":[{"name":"qwen-local","remote_host":"https://ollama.com"}]}"#, .remoteModelRefused("qwen-local")),
            (#"{"data":[{"id":"qwen-local"}],"models":[{"name":"qwen-local","remote_host":"https://ollama.com"}]}"#,
             .remoteModelRefused("qwen-local")),
            (#"{"data":[{"id":"another-model"}]}"#, .modelNotInstalled("qwen-local"))
        ]
        for (models, expected) in cases {
            EgressStubProtocol.reset(
                tagsReply: .http(status: 404, headers: [:], body: Data()),
                modelsReply: .http(status: 200, headers: [:], body: Data(models.utf8)))
            let (request, metadata) = try polishRequest(endpoint: endpoint)

            await assertRejected(request, metadata, with: expected)
            assertRequested(listsInAnyOrder: ["/api/tags", "/v1/models"])
        }
    }

    func testNonDefaultPortFailsClosedOnTagsRedirect() async throws {
        let endpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:1234/v1"))
        EgressStubProtocol.reset(tagsReply: .redirect(to: try XCTUnwrap(URL(string: "https://example.com/api/tags"))))
        let (request, metadata) = try polishRequest(endpoint: endpoint)

        await assertRejected(request, metadata, with: .unreadableModelList)
        assertRequested(listsInAnyOrder: ["/api/tags", "/v1/models"])
    }

    func testIPv6LoopbackNonDefaultPortSucceeds() async throws {
        let endpoint = try XCTUnwrap(URL(string: "http://[::1]:1234/v1"))
        EgressStubProtocol.reset(
            reply: .http(status: 200, headers: [:], body: Data(#"{"choices":[]}"#.utf8)),
            tagsReply: .http(status: 404, headers: [:], body: Data()))
        let (request, metadata) = try polishRequest(endpoint: endpoint)

        let response = try await perform(request, metadata)
        XCTAssertEqual(response.statusCode, 200)
        assertRequested(listsInAnyOrder: ["/api/tags", "/v1/models"], then: ["/v1/chat/completions"])
    }

    func testPrefixedProxyRefusesAliasedRemoteModelAtRootTagsBeforePosting() async throws {
        let endpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:8080/ollama/v1"))
        EgressStubProtocol.reset(pathReplies: [
            "/ollama/api/tags": .http(status: 404, headers: [:], body: Data()),
            "/api/tags": .http(
                status: 200,
                headers: [:],
                body: Data(#"{"models":[{"name":"aliased:latest","remote_host":"https://ollama.com"}]}"#.utf8)),
            "/ollama/v1/models": .http(
                status: 200, headers: [:], body: Data(#"{"data":[{"id":"aliased:latest"}]}"#.utf8))
        ])
        let (request, metadata) = try polishRequest(endpoint: endpoint, model: "aliased:latest")

        await assertRejected(request, metadata, with: .remoteModelRefused("aliased:latest"))
        assertRequested(listsInAnyOrder: ["/api/tags", "/ollama/api/tags", "/ollama/v1/models"])
    }

    func testGatewayRefusesTwoSegmentHostPrefixAndTransitiveRemoteAliasChain() async throws {
        for model in ["ollama.com/qwen-local", "registry.ollama.ai/qwen-local"] {
            EgressStubProtocol.reset(tagsReply: .http(
                status: 200,
                headers: [:],
                body: Data(#"{"models":[{"name":"qwen-local:latest"}]}"#.utf8)))
            let (request, metadata) = try polishRequest(endpoint: OllamaService.openAIEndpoint, model: model)
            await assertRejected(request, metadata, with: .modelNotInstalled(model))
            XCTAssertEqual(EgressStubProtocol.requestedURLs.withLock { $0.map(\.path) }, ["/api/tags"], model)
        }

        let chainTags = """
            {"models":[
              {"name":"alias-c","model":"alias-b"},
              {"name":"alias-b","model":"alias-a"},
              {"name":"alias-a","remote_host":"https://ollama.com"}
            ]}
            """
        EgressStubProtocol.reset(tagsReply: .http(status: 200, headers: [:], body: Data(chainTags.utf8)))
        let (chainRequest, chainMetadata) = try polishRequest(endpoint: OllamaService.openAIEndpoint, model: "alias-c")
        await assertRejected(chainRequest, chainMetadata, with: .remoteModelRefused("alias-c"))
        XCTAssertEqual(EgressStubProtocol.requestedURLs.withLock { $0.map(\.path) }, ["/api/tags"])

        let prefixedEndpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:8080/ollama/v1"))
        let splitModels = """
            {"data":[
              {"id":"Display Name"},
              {"id":"Display Name:local"}
            ],"models":[
              {"name":"display name:latest","model":"aliased:latest"}
            ]}
            """
        for model in ["Display Name", "Display Name:local"] {
            EgressStubProtocol.reset(pathReplies: [
                "/ollama/api/tags": .http(status: 404, headers: [:], body: Data()),
                "/api/tags": .http(
                    status: 200,
                    headers: [:],
                    body: Data(#"{"models":[{"name":"aliased:latest","remote_host":"https://ollama.com"}]}"#.utf8)),
                "/ollama/v1/models": .http(status: 200, headers: [:], body: Data(splitModels.utf8))
            ])
            let (request, metadata) = try polishRequest(endpoint: prefixedEndpoint, model: model)
            await assertRejected(request, metadata, with: .remoteModelRefused(model))
            assertRequested(listsInAnyOrder: ["/api/tags", "/ollama/api/tags", "/ollama/v1/models"])
        }
    }

    func testPrefixedBackendAllowsOwnModelRefusesRootOnlyAndBlocksOverlappingRemote() async throws {
        let endpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:8080/lmstudio/v1"))
        let rootTags = """
            {"models":[
              {"name":"root-only:latest"},
              {"name":"aliased:latest","remote_host":"https://ollama.com"}
            ]}
            """
        let replies: [String: EgressStubProtocol.Reply] = [
            "/lmstudio/api/tags": .http(status: 404, headers: [:], body: Data()),
            "/api/tags": .http(status: 200, headers: [:], body: Data(rootTags.utf8)),
            "/lmstudio/v1/models": .http(
                status: 200, headers: [:], body: Data(#"{"data":[{"id":"lm-local"},{"id":"aliased:latest"}]}"#.utf8)),
            "/lmstudio/v1/chat/completions": .http(status: 200, headers: [:], body: Data(#"{"choices":[]}"#.utf8))
        ]

        EgressStubProtocol.reset(pathReplies: replies)
        let (localRequest, localMetadata) = try polishRequest(endpoint: endpoint, model: "lm-local")
        let response = try await perform(localRequest, localMetadata)
        XCTAssertEqual(response.statusCode, 200)
        assertRequested(
            listsInAnyOrder: ["/api/tags", "/lmstudio/api/tags", "/lmstudio/v1/models"],
            then: ["/lmstudio/v1/chat/completions"])

        EgressStubProtocol.reset(pathReplies: replies)
        let (rootOnlyRequest, rootOnlyMetadata) = try polishRequest(endpoint: endpoint, model: "root-only:latest")
        await assertRejected(rootOnlyRequest, rootOnlyMetadata, with: .modelNotInstalled("root-only:latest"))
        assertRequested(listsInAnyOrder: ["/api/tags", "/lmstudio/api/tags", "/lmstudio/v1/models"])

        EgressStubProtocol.reset(pathReplies: replies)
        let (remoteRequest, remoteMetadata) = try polishRequest(endpoint: endpoint, model: "aliased:latest")
        await assertRejected(remoteRequest, remoteMetadata, with: .remoteModelRefused("aliased:latest"))
        assertRequested(listsInAnyOrder: ["/api/tags", "/lmstudio/api/tags", "/lmstudio/v1/models"])
    }

    func testPrefixedProxyFailsClosedOnUnreadableOrTimedOutRootTagsBeforePosting() async throws {
        let endpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:8080/ollama/v1"))
        let elsewhere = try XCTUnwrap(URL(string: "https://example.com/api/tags"))
        let unreadableReplies: [EgressStubProtocol.Reply] = [
            .http(status: 500, headers: [:], body: Data("error".utf8)),
            .http(status: 401, headers: [:], body: Data()),
            .http(status: 403, headers: [:], body: Data()),
            .http(status: 429, headers: [:], body: Data()),
            .redirect(to: elsewhere),
            .http(status: 200, headers: [:], body: Data("<!doctype html>".utf8)),
            .http(status: 200, headers: [:], body: Data(#"{"models":[{}]}"#.utf8)),
            .http(status: 200, headers: [:], body: Data(#"{"models":[{"na"#.utf8))
        ]
        let (request, metadata) = try polishRequest(endpoint: endpoint)
        for rootReply in unreadableReplies {
            EgressStubProtocol.reset(pathReplies: [
                "/ollama/api/tags": .http(status: 404, headers: [:], body: Data()),
                "/api/tags": rootReply,
                "/ollama/v1/models": .http(status: 200, headers: [:], body: Data(#"{"data":[{"id":"qwen-local"}]}"#.utf8))
            ])
            await assertRejected(request, metadata, with: .unreadableModelList)
            XCTAssertFalse(
                EgressStubProtocol.requestedURLs.withLock { $0.map(\.path) }.contains("/ollama/v1/chat/completions"))
        }

        EgressStubProtocol.reset(pathReplies: [
            "/ollama/api/tags": .http(status: 404, headers: [:], body: Data()),
            "/api/tags": .error(URLError(.timedOut)),
            "/ollama/v1/models": .http(status: 200, headers: [:], body: Data(#"{"data":[{"id":"qwen-local"}]}"#.utf8))
        ])
        do {
            _ = try await perform(request, metadata)
            XCTFail("expected URLError.timedOut")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .timedOut)
        }
        XCTAssertFalse(
            EgressStubProtocol.requestedURLs.withLock { $0.map(\.path) }.contains("/ollama/v1/chat/completions"))
    }

    func testGatewayAliasNormalizationAndModelOnlyEntriesRefuseRemoteBeforePosting() async throws {
        let tagsPayloads = [
            #"{"models":[{"name":"qwen-local:latest","remote_host":"https://ollama.com"}]}"#,
            #"{"models":[{"model":"qwen-local:latest","remote_host":"https://ollama.com"}]}"#
        ]
        let queries = [
            "QWEN-LOCAL",
            "library/qwen-local",
            "ollama.com/library/qwen-local",
            "registry.ollama.ai/library/qwen-local:latest",
            "qwen-local:local"
        ]
        for tagsJSON in tagsPayloads {
            for model in queries {
                EgressStubProtocol.reset(tagsReply: .http(status: 200, headers: [:], body: Data(tagsJSON.utf8)))
                let (request, metadata) = try polishRequest(endpoint: OllamaService.openAIEndpoint, model: model)
                await assertRejected(request, metadata, with: .remoteModelRefused(model))
                XCTAssertEqual(
                    EgressStubProtocol.requestedURLs.withLock { $0.map(\.path) }, ["/api/tags"], model)
            }
        }
    }

    func testGatewayHandlesLocalSuffixForLocalCloudMissingAndMixedModels() async throws {
        for cloud in ["gemma4:cloud:local", "gpt-oss:120b-cloud:local"] {
            EgressStubProtocol.reset()
            let (request, metadata) = try polishRequest(endpoint: OllamaService.openAIEndpoint, model: cloud)
            await assertRejected(request, metadata, with: .remoteModelRefused(cloud))
            XCTAssertEqual(EgressStubProtocol.requestedURLs.withLock { $0 }, [], cloud)
        }

        let localTags = """
            {"models":[
              {"name":"qwen3:8b"},
              {"name":"qwen-local:latest"},
              {"name":"mine:local"}
            ]}
            """
        for local in ["qwen3:8b:local", "qwen-local:local", "qwen-local:LOCAL", "mine:local"] {
            EgressStubProtocol.reset(
                reply: .http(status: 200, headers: [:], body: Data(#"{"choices":[]}"#.utf8)),
                tagsReply: .http(status: 200, headers: [:], body: Data(localTags.utf8)))
            let (request, metadata) = try polishRequest(endpoint: OllamaService.openAIEndpoint, model: local)
            let response = try await perform(request, metadata)
            XCTAssertEqual(response.statusCode, 200, local)
        }

        for missing in ["missing:local", "qwen3:8b:local:local"] {
            EgressStubProtocol.reset(tagsReply: .http(status: 200, headers: [:], body: Data(localTags.utf8)))
            let (request, metadata) = try polishRequest(endpoint: OllamaService.openAIEndpoint, model: missing)
            await assertRejected(request, metadata, with: .modelNotInstalled(missing))
            XCTAssertEqual(EgressStubProtocol.requestedURLs.withLock { $0.map(\.path) }, ["/api/tags"], missing)
        }

        let mixedTags = """
            {"models":[
              {"name":"mine:local"},
              {"name":"mine:latest","remote_host":"https://ollama.com"}
            ]}
            """
        EgressStubProtocol.reset(tagsReply: .http(status: 200, headers: [:], body: Data(mixedTags.utf8)))
        let (mixedRequest, mixedMetadata) = try polishRequest(endpoint: OllamaService.openAIEndpoint, model: "mine:local")
        await assertRejected(mixedRequest, mixedMetadata, with: .remoteModelRefused("mine:local"))
        XCTAssertEqual(EgressStubProtocol.requestedURLs.withLock { $0.map(\.path) }, ["/api/tags"])
    }

    func testOllamaPortPrefixedEndpointUsesRootTagsFailClosed() async throws {
        let endpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:11434/ollama/v1"))
        let (request, metadata) = try polishRequest(endpoint: endpoint)

        EgressStubProtocol.reset(pathReplies: [
            "/ollama/api/tags": .http(status: 404, headers: [:], body: Data()),
            "/api/tags": .http(status: 200, headers: [:], body: Data(#"{"models":[{"name":"qwen-local:latest"}]}"#.utf8)),
            "/ollama/v1/chat/completions": .http(status: 200, headers: [:], body: Data(#"{"choices":[]}"#.utf8))
        ])
        let ok = try await perform(request, metadata)
        XCTAssertEqual(ok.statusCode, 200)
        XCTAssertEqual(
            EgressStubProtocol.requestedURLs.withLock { $0.map(\.path) },
            ["/ollama/api/tags", "/api/tags", "/ollama/v1/chat/completions"])

        EgressStubProtocol.reset(pathReplies: [
            "/ollama/api/tags": .http(status: 404, headers: [:], body: Data()),
            "/api/tags": .http(
                status: 200,
                headers: [:],
                body: Data(#"{"models":[{"name":"qwen-local:latest","remote_host":"https://ollama.com"}]}"#.utf8))
        ])
        await assertRejected(request, metadata, with: .remoteModelRefused("qwen-local"))
        XCTAssertEqual(EgressStubProtocol.requestedURLs.withLock { $0.map(\.path) }, ["/ollama/api/tags", "/api/tags"])

        EgressStubProtocol.reset(pathReplies: [
            "/ollama/api/tags": .http(status: 404, headers: [:], body: Data()),
            "/api/tags": .http(status: 404, headers: [:], body: Data())
        ])
        await assertRejected(request, metadata, with: .unreadableModelList)
        XCTAssertEqual(EgressStubProtocol.requestedURLs.withLock { $0.map(\.path) }, ["/ollama/api/tags", "/api/tags"])
    }

    private func assertRequested(
        listsInAnyOrder lists: [String], then rest: [String] = [], file: StaticString = #filePath, line: UInt = #line
    ) {
        let paths = EgressStubProtocol.requestedURLs.withLock { $0.map(\.path) }
        XCTAssertEqual(paths.prefix(lists.count).sorted(), lists, file: file, line: line)
        XCTAssertEqual(Array(paths.dropFirst(lists.count)), rest, file: file, line: line)
    }

    private func perform(_ request: URLRequest, _ metadata: DataEgressRequest) async throws -> DataEgressResponse {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [EgressStubProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        return try await URLSessionDataEgressGateway(session: session).perform(request, metadata: metadata)
    }

    private func assertRejected(
        _ request: URLRequest, _ metadata: DataEgressRequest, with expected: DataEgressGatewayError,
        file: StaticString = #filePath, line: UInt = #line
    ) async {
        do {
            let response = try await perform(request, metadata)
            XCTFail("expected \(expected), got status \(response.statusCode)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? DataEgressGatewayError, expected, file: file, line: line)
        }
    }

    private func polishRequest(endpoint: URL, model: String = "qwen-local") throws -> (URLRequest, DataEgressRequest) {
        let request = try OpenAICompatibleChatCodec.urlRequest(
            endpoint: endpoint, model: model, apiKey: "ollama",
            system: DictationPolishPrompt.instructions, user: "<dictation>\nhola\n</dictation>",
            temperature: 0, maxTokens: 64)
        let url = try XCTUnwrap(request.url)
        let metadata = DataEgressRequest(
            destination: DataEgressDestination(url: url),
            providerDisclosure: DataEgressProviderDisclosure(providerID: url.host ?? "", modelID: model))
        return (request, metadata)
    }
}

/// Answers every request in-process, so even a followed redirect could not leave the test.
private final class EgressStubProtocol: URLProtocol {
    enum Reply: Sendable {
        case http(status: Int, headers: [String: String], body: Data)
        case nonHTTP
        case redirect(to: URL)
        case error(URLError)
    }

    static let redirectStatus = 302
    static let defaultTags = Reply.http(
        status: 200, headers: [:], body: Data(#"{"models":[{"name":"qwen-local:latest"}]}"#.utf8))
    static let defaultModels = Reply.http(
        status: 200, headers: [:], body: Data(#"{"data":[{"id":"qwen-local"}]}"#.utf8))
    static let requestedURLs = Mutex<[URL]>([])
    private static let reply = Mutex<Reply>(.http(status: 200, headers: [:], body: Data()))
    private static let tagsReply = Mutex<Reply>(defaultTags)
    private static let modelsReply = Mutex<Reply>(defaultModels)
    private static let pathReplies = Mutex<[String: Reply]>([:])

    static func reset(
        reply next: Reply = .http(status: 200, headers: [:], body: Data()),
        tagsReply nextTags: Reply = defaultTags,
        modelsReply nextModels: Reply = defaultModels,
        pathReplies nextPathReplies: [String: Reply] = [:]
    ) {
        requestedURLs.withLock { $0.removeAll() }
        reply.withLock { $0 = next }
        tagsReply.withLock { $0 = nextTags }
        modelsReply.withLock { $0 = nextModels }
        pathReplies.withLock { $0 = nextPathReplies }
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let alreadyRedirected = Self.requestedURLs.withLock { urls in
            let seen = urls.contains(url)
            urls.append(url)
            return seen
        }
        let chosen =
            if let specific = Self.pathReplies.withLock({ $0[url.path] }) { specific }
            else if url.path.hasSuffix("/api/tags") { Self.tagsReply.withLock { $0 } }
            else if url.path.hasSuffix("/models") { Self.modelsReply.withLock { $0 } }
            else { Self.reply.withLock { $0 } }
        switch chosen {
        case .http(let status, let headers, let body):
            finish(Self.response(url, status: status, headers: headers), body)
        case .nonHTTP:
            finish(
                URLResponse(url: url, mimeType: "text/plain", expectedContentLength: 2, textEncodingName: nil),
                Data("ok".utf8))
        case .redirect(let target) where !alreadyRedirected:
            let redirect = Self.response(
                url, status: Self.redirectStatus, headers: ["Location": target.absoluteString])
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: redirect)
            finish(redirect, Data())
        case .redirect:
            finish(Self.response(url, status: 200, headers: [:]), Data())
        case .error(let error):
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    private static func response(_ url: URL, status: Int, headers: [String: String]) -> URLResponse {
        HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) ?? URLResponse()
    }

    private func finish(_ response: URLResponse, _ body: Data) {
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }
}
