import Foundation

/// The only session Polish uses. It connects straight to this Mac and keeps no cookies, cache or credentials.
enum LoopbackURLSession {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        // Empty, not nil: nil follows the system proxy, which would receive the dictated text.
        configuration.connectionProxyDictionary = [:]
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration)
    }()

    /// Reads an HTTP response without following redirects and rejects payloads larger than `maximumBytes`.
    static func perform(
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
