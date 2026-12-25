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
            XCTAssertEqual(EgressStubProtocol.requestedURLs.withLock { $0 }, [try XCTUnwrap(request.url)])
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
        XCTAssertEqual(EgressStubProtocol.requestedURLs.withLock { $0 }, [try XCTUnwrap(request.url)])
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

    private func polishRequest(endpoint: URL) throws -> (URLRequest, DataEgressRequest) {
        let request = try OpenAICompatibleChatCodec.urlRequest(
            endpoint: endpoint, model: "qwen-local", apiKey: "ollama",
            system: DictationPolishPrompt.instructions, user: "<dictation>\nhola\n</dictation>",
            temperature: 0, maxTokens: 64)
        let url = try XCTUnwrap(request.url)
        let metadata = DataEgressRequest(
            destination: DataEgressDestination(url: url),
            providerDisclosure: DataEgressProviderDisclosure(providerID: url.host ?? "", modelID: "qwen-local"))
        return (request, metadata)
    }
}

/// Answers every request in-process, so even a followed redirect could not leave the test.
private final class EgressStubProtocol: URLProtocol {
    enum Reply: Sendable {
        case http(status: Int, headers: [String: String], body: Data)
        case nonHTTP
        case redirect(to: URL)
    }

    static let redirectStatus = 302
    static let requestedURLs = Mutex<[URL]>([])
    private static let reply = Mutex<Reply>(.http(status: 200, headers: [:], body: Data()))

    static func reset(reply next: Reply = .http(status: 200, headers: [:], body: Data())) {
        requestedURLs.withLock { $0.removeAll() }
        reply.withLock { $0 = next }
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let alreadyRedirected = Self.requestedURLs.withLock { urls in
            urls.append(url)
            return urls.count > 1
        }
        switch Self.reply.withLock({ $0 }) {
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
