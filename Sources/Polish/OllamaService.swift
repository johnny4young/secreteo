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

    public enum ModelsResult: Sendable, Equatable {
        case models([Model])
        case unreachable
        case invalidResponse
    }

    public static func baseURL(fromOpenAIEndpoint endpoint: URL) -> URL {
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            return endpoint
        }
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        if path.lowercased().hasSuffix("/v1") {
            path.removeLast(3)
        }
        components.path = path
        components.query = nil
        components.fragment = nil
        return components.url ?? endpoint
    }

    /// Matches Ollama's cloud tag convention (`:cloud` or `:<tag>-cloud`), ignoring host ports.
    public static func isRemoteModelName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let colon = trimmed.lastIndex(of: ":") else { return false }
        let tag = trimmed[trimmed.index(after: colon)...]
        guard !tag.contains("/") else { return false }
        return tag == "cloud" || tag.hasSuffix("-cloud")
    }

    public static func matchingModel(named name: String, in models: [Model]) -> Model? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let exact = models.first(where: { $0.name == trimmed }) { return exact }
        guard !trimmed.contains(":") else { return nil }
        return models.first { $0.name == "\(trimmed):latest" }
    }

    public static func isRemoteModel(_ name: String, in models: [Model]) -> Bool {
        isRemoteModelName(name) || matchingModel(named: name, in: models)?.isRemote == true
    }

    public static func fetchModels(
        baseURL: URL = Self.baseURL,
        timeout: TimeInterval = 1,
        session: URLSession = .shared
    ) async -> ModelsResult {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/tags"))
        request.timeoutInterval = timeout
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (bytes, response) = try await session.bytes(
                for: request,
                delegate: DataEgressRedirectBlocker())
            guard let http = response as? HTTPURLResponse,
                  http.statusCode == 200
            else { return .invalidResponse }
            let maximumBytes = URLSessionDataEgressGateway.maximumResponseBytes
            guard http.expectedContentLength <= Int64(maximumBytes) else { return .invalidResponse }
            var data = Data()
            if http.expectedContentLength > 0 {
                data.reserveCapacity(min(Int(clamping: http.expectedContentLength), maximumBytes))
            }
            for try await byte in bytes {
                guard data.count < maximumBytes else { return .invalidResponse }
                data.append(byte)
            }
            guard let parsed = parseModelsStrict(data) else { return .invalidResponse }
            return .models(parsed)
        } catch let error as URLError where unreachableCodes.contains(error.code) {
            return .unreachable
        } catch {
            return .invalidResponse
        }
    }

    /// The models the user has pulled, or nil when Ollama does not answer.
    public static func models(session: URLSession = .shared) async -> [Model]? {
        guard case .models(let models) = await fetchModels(baseURL: Self.baseURL, timeout: 3, session: session)
        else { return nil }
        return models
    }

    private static let unreachableCodes: Set<URLError.Code> = [
        .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .notConnectedToInternet, .timedOut
    ]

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

    static func parseModelsStrict(_ data: Data) -> [Model]? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let tags = try? decoder.decode(Tags.self, from: data) else { return nil }
        return tags.models.map { entry in
            let hasRemoteHost = !(entry.remoteHost?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            let hasRemoteModel = !(entry.remoteModel?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            return Model(
                name: entry.name,
                parameterSize: entry.details?.parameterSize ?? "",
                bytes: entry.size ?? 0,
                isRemote: hasRemoteHost || hasRemoteModel || isRemoteModelName(entry.name))
        }
    }

    static func parseModels(_ data: Data) -> [Model] {
        parseModelsStrict(data) ?? []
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
