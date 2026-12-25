import Foundation

/// Local models through Ollama's OpenAI-compatible endpoint on this Mac. It needs no key,
/// and Polish talks to it only through the loopback gateway.
public enum OllamaService {
    public static let baseURL = URL(string: "http://localhost:11434")!
    public static var openAIEndpoint: URL { baseURL.appendingPathComponent("v1") }

    public struct Model: Sendable, Identifiable, Equatable {
        public let name: String
        public let parameterSize: String
        public let bytes: Int64
        public let isRemote: Bool
        public var id: String { name }

        public init(name: String, parameterSize: String, bytes: Int64, isRemote: Bool = false) {
            self.name = name
            self.parameterSize = parameterSize
            self.bytes = bytes
            self.isRemote = isRemote
        }
    }

    /// Ollama's cloud tag convention (`:cloud` or `:<tag>-cloud`). A colon before a slash is a registry port.
    public static func isRemoteModelName(_ name: String) -> Bool {
        guard let colon = name.lastIndex(of: ":") else { return false }
        let tag = name[name.index(after: colon)...].lowercased()
        return !tag.contains("/") && (tag == "cloud" || tag.hasSuffix("-cloud"))
    }

    /// Ollama reads a name without a tag as `:latest`.
    public static func model(named name: String, in models: [Model]) -> Model? {
        models.first { $0.name == name } ?? models.first { $0.name == "\(name):latest" }
    }

    /// The models Ollama lists, remote ones included. Throws when it does not answer or the list is unreadable.
    public static func models() async throws -> [Model] {
        try await models(session: LoopbackURLSession.session)
    }

    static func models(session: URLSession) async throws -> [Model] {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/tags"))
        request.timeoutInterval = 3
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (bytes, response) = try await session.bytes(
            for: request,
            delegate: DataEgressRedirectBlocker())
        let maximumBytes = URLSessionDataEgressGateway.maximumResponseBytes
        guard let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              http.expectedContentLength <= Int64(maximumBytes)
        else { throw unreadableList }
        var data = Data()
        if http.expectedContentLength > 0 {
            data.reserveCapacity(min(Int(clamping: http.expectedContentLength), maximumBytes))
        }
        for try await byte in bytes {
            guard data.count < maximumBytes else { throw unreadableList }
            data.append(byte)
        }
        return try parseModels(data)
    }

    private static let unreadableList = PolishProviderError.providerFailed("unreadable Ollama model list")

    private struct Tags: Decodable {
        let models: [Entry]
    }
    private struct Entry: Decodable {
        let name: String
        let size: Int64?
        let details: Details?
        let remoteHost: String?
        let remoteModel: String?
    }
    private struct Details: Decodable {
        let parameterSize: String?
    }

    static func parseModels(_ data: Data) throws -> [Model] {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Tags.self, from: data).models.map {
            Model(
                name: $0.name,
                parameterSize: $0.details?.parameterSize ?? "",
                bytes: $0.size ?? 0,
                isRemote: $0.remoteHost?.isEmpty == false || $0.remoteModel?.isEmpty == false
                    || isRemoteModelName($0.name))
        }
    }

    /// Pinned to the fixed loopback service.
    public static func dictationPolisher(
        model: String,
        gateway: any DataEgressGateway
    ) -> OpenAICompatibleDictationPolisher {
        OpenAICompatibleDictationPolisher(
            endpoint: openAIEndpoint,
            model: model,
            apiKey: "ollama",
            gateway: gateway)
    }
}
