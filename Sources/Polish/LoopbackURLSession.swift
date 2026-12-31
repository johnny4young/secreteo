import Foundation

/// The only session Polish uses. It connects straight to this Mac and keeps no cookies, cache or credentials.
enum LoopbackURLSession {
    static let defaultResourceTimeout: TimeInterval = 60
    static let pullResourceTimeout: TimeInterval = 3_600

    static let session: URLSession = makeSession(resourceTimeout: defaultResourceTimeout)
    static let pullSession: URLSession = makeSession(resourceTimeout: pullResourceTimeout)

    private static func makeSession(resourceTimeout: TimeInterval) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        // Empty, not nil: nil follows the system proxy, which would receive the dictated text.
        configuration.connectionProxyDictionary = [:]
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = resourceTimeout
        return URLSession(configuration: configuration)
    }

    /// Reads an HTTP response without following redirects, enforces a wall-clock deadline,
    /// and rejects payloads larger than `maximumBytes`.
    static func perform(
        _ request: URLRequest,
        session: URLSession,
        maximumBytes: Int,
        timeout: TimeInterval? = nil
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        let deadline = timeout ?? (request.timeoutInterval > 0 ? request.timeoutInterval : defaultResourceTimeout)
        return try await withThrowingTaskGroup(of: (data: Data, response: HTTPURLResponse).self) { group in
            group.addTask {
                try await readBoundedResponse(request, session: session, maximumBytes: maximumBytes)
            }
            group.addTask {
                try await Task.sleep(for: .seconds(deadline))
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else {
                throw URLError(.timedOut)
            }
            return result
        }
    }

    private static func readBoundedResponse(
        _ request: URLRequest,
        session: URLSession,
        maximumBytes: Int
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        let (bytes, response) = try await session.bytes(
            for: request,
            delegate: DataEgressRedirectBlocker())
        guard let http = response as? HTTPURLResponse else {
            throw DataEgressGatewayError.nonHTTPResponse
        }
        if http.expectedContentLength > Int64(maximumBytes) {
            throw DataEgressGatewayError.responseTooLarge(
                actualBytes: Int(clamping: http.expectedContentLength),
                maximumBytes: maximumBytes)
        }
        var data = Data()
        if http.expectedContentLength > 0 {
            data.reserveCapacity(min(Int(clamping: http.expectedContentLength), maximumBytes))
        }
        for try await byte in bytes {
            try Task.checkCancellation()
            guard data.count < maximumBytes else {
                throw DataEgressGatewayError.responseTooLarge(
                    actualBytes: maximumBytes + 1,
                    maximumBytes: maximumBytes)
            }
            data.append(byte)
        }
        return (data, http)
    }
}
