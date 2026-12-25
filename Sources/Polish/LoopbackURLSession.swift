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
}
