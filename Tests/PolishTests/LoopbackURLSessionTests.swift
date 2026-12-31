import Foundation
@testable import Polish
import Synchronization
import XCTest

final class LoopbackURLSessionTests: XCTestCase {
    func testSessionsSetBoundedResourceTimeouts() {
        let defaultTimeout = LoopbackURLSession.session.configuration.timeoutIntervalForResource
        let pullTimeout = LoopbackURLSession.pullSession.configuration.timeoutIntervalForResource
        XCTAssertGreaterThan(defaultTimeout, 0)
        XCTAssertLessThanOrEqual(defaultTimeout, 60)
        XCTAssertEqual(defaultTimeout, LoopbackURLSession.defaultResourceTimeout)
        XCTAssertEqual(pullTimeout, LoopbackURLSession.pullResourceTimeout)
        XCTAssertGreaterThan(pullTimeout, defaultTimeout)
    }

    func testPerformEnforcesDeadlineOnSlowDripResponse() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SlowDripURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: URL(string: "http://127.0.0.1:11434/api/tags")!)
        request.timeoutInterval = 0.25

        let start = ContinuousClock.now
        do {
            let (data, _) = try await LoopbackURLSession.perform(request, session: session, maximumBytes: 1_024)
            XCTFail("expected timeout, got \(data.count) bytes")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .timedOut)
        } catch {
            XCTFail("expected URLError.timedOut, got \(error)")
        }
        let elapsed = ContinuousClock.now - start
        XCTAssertLessThan(elapsed, .milliseconds(800))
    }
}

/// Drips one byte every 40 ms for 30 bytes (~1.2 s) so idle request timeouts never fire.
private final class SlowDripURLProtocol: URLProtocol, @unchecked Sendable {
    // `stopped` is synchronized via `Mutex`; `client` is only called on `dripQueue` while not stopped.
    private let stopped = Mutex(false)
    private let dripQueue = DispatchQueue(label: "com.secreteo.tests.slow-drip")

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(
                  url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        sendNextByte(remaining: 30)
    }

    private func sendNextByte(remaining: Int) {
        dripQueue.asyncAfter(deadline: .now() + .milliseconds(40)) { [self] in
            guard !stopped.withLock({ $0 }) else { return }
            if remaining == 0 {
                client?.urlProtocolDidFinishLoading(self)
                return
            }
            client?.urlProtocol(self, didLoad: Data([0x61]))
            sendNextByte(remaining: remaining - 1)
        }
    }

    override func stopLoading() {
        stopped.withLock { $0 = true }
    }
}
