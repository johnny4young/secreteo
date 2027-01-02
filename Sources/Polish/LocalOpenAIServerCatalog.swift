import Foundation

/// Supported local loopback OpenAI-compatible server presets for Polish and Rewrite.
public enum LocalOpenAIServerPreset: String, CaseIterable, Sendable, Identifiable {
    case ollama
    case lmStudio
    case llamaOrMLX
    case custom

    public var id: String { rawValue }

    public var defaultEndpoint: URL? {
        switch self {
        case .ollama: OllamaService.openAIEndpoint
        case .lmStudio: URL(string: "http://127.0.0.1:1234/v1")
        case .llamaOrMLX: URL(string: "http://127.0.0.1:8080/v1")
        case .custom: nil
        }
    }
}

/// Validates loopback OpenAI-compatible endpoints and discovers available models without leaving this Mac.
public enum LocalOpenAIServerCatalog {
    public enum EndpointValidationError: Error, Equatable, Sendable {
        case empty
        case invalidURL
        case unsupportedScheme
        case missingHost
        case invalidPort
        case disallowedURLComponents
        case notLoopback
    }

    enum OllamaTagsProbeResult: Sendable, Equatable {
        case ollamaModels([OllamaService.Model])
        case notOllama
    }

    /// As long as Ollama's own list gets. A server that is not running refuses at once.
    private static let listTimeout: TimeInterval = 3
    private static let notOllamaStatuses: Set<Int> = [404, 405, 501]

    public static func validateEndpoint(_ raw: String) -> Result<URL, EndpointValidationError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.empty) }
        guard var components = URLComponents(string: trimmed) else { return .failure(.invalidURL) }
        guard let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return .failure(.unsupportedScheme)
        }
        guard let encodedHost = components.percentEncodedHost,
              !encodedHost.isEmpty,
              !encodedHost.contains("%"),
              let host = components.host,
              !host.isEmpty
        else {
            return .failure(components.host?.isEmpty == false ? .notLoopback : .missingHost)
        }
        if components.rangeOfPort != nil {
            guard let port = components.port, (1...65535).contains(port) else {
                return .failure(.invalidPort)
            }
        }
        guard components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil
        else { return .failure(.disallowedURLComponents) }
        guard DataEgressDestination.scope(forHost: host) == .localDevice else { return .failure(.notLoopback) }
        let name = host.lowercased()
        // App Transport Security blocks plain HTTP to every localhost name but this one.
        guard scheme == "https" || !(name.hasSuffix(".localhost") || name.hasSuffix(".")) else {
            return .failure(.notLoopback)
        }
        guard hasSafePath(components.percentEncodedPath) else { return .failure(.invalidURL) }
        if !host.contains(":") { components.host = host.lowercased() }
        components.path = normalizedBasePath(components.path)
        guard let normalized = components.url else { return .failure(.invalidURL) }
        return .success(normalized)
    }

    /// Discovers models on a loopback server. `.ollama` always queries `OllamaService.baseURL`.
    public static func models(
        for preset: LocalOpenAIServerPreset,
        endpoint: URL
    ) async throws -> [OllamaService.Model] {
        try await models(for: preset, endpoint: endpoint, session: LoopbackURLSession.session)
    }

    static func models(
        for preset: LocalOpenAIServerPreset,
        endpoint: URL,
        session: URLSession
    ) async throws -> [OllamaService.Model] {
        if preset == .ollama {
            return try await OllamaService.models(baseURL: OllamaService.baseURL, session: session)
        }
        guard DataEgressDestination(url: endpoint).scope == .localDevice else {
            throw DataEgressGatewayError.invalidMetadata("local server discovery requires a loopback destination")
        }
        return try await listedModels(at: endpoint, session: session)
    }

    /// What the server lists. Settings and the gateway share it, so both judge a model the same way.
    static func listedModels(at endpoint: URL, session: URLSession) async throws -> [OllamaService.Model] {
        guard let service = ollamaServiceBaseURL(for: endpoint) else {
            throw DataEgressGatewayError.unreadableModelList
        }
        if endpoint.port == OllamaService.baseURL.port {
            // Ollama's own port must prove the model is local.
            guard case .ollamaModels(let tagged) = try await probeOllamaTags(at: service, session: session) else {
                throw DataEgressGatewayError.unreadableModelList
            }
            return tagged
        }
        // Together, so a slow server spends one time limit, not two. Both must answer: Polish sends chat below the first.
        async let openAIModels = fetchOpenAIModels(endpoint: endpoint, session: session)
        async let ollamaTags = probeOllamaTags(at: service, session: session)
        async let parentModels = probeParentTags(of: service, session: session)
        let listed = try await openAIModels
        switch try await ollamaTags {
        case .ollamaModels(let tagged): return OllamaService.markingRemote(tagged, from: listed)
        case .notOllama: return OllamaService.markingRemote(listed, from: try await parentModels)
        }
    }

    /// A proxy can mount only `/v1` under its prefix and leave Ollama's list at a parent path. A parent can also
    /// belong to another server, so its list only says which models are remote.
    private static func probeParentTags(of service: URL, session: URLSession) async throws -> [OllamaService.Model] {
        try await withThrowingTaskGroup(of: OllamaTagsProbeResult.self) { group in
            for parent in parentURLs(of: service) {
                group.addTask { try await probeOllamaTags(at: parent, session: session) }
            }
            var models: [OllamaService.Model] = []
            for try await case .ollamaModels(let tagged) in group { models += tagged }
            return models
        }
    }

    /// `/ai` and the root for `/ai/ollama`, and nothing for the root.
    private static func parentURLs(of service: URL) -> [URL] {
        guard var components = URLComponents(url: service, resolvingAgainstBaseURL: false) else { return [] }
        var parents: [URL] = []
        while let slash = components.path.lastIndex(of: "/") {
            components.path = trimTrailingSlashes(String(components.path[..<slash]))
            if let url = components.url { parents.append(url) }
        }
        return parents
    }

    static func openAIBaseURL(forChat url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.path = strippingTrailingSegment("/chat/completions", from: trimTrailingSlashes(components.path))
        return components.url
    }

    /// Preserves any non-root path prefix while stripping trailing `/chat/completions` and `/v1` segments.
    private static func ollamaServiceBaseURL(for endpoint: URL) -> URL? {
        guard let base = openAIBaseURL(forChat: endpoint),
              var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        else { return nil }
        components.path = strippingTrailingSegment("/v1", from: components.path)
        return components.url
    }

    private static func probeOllamaTags(at baseURL: URL, session: URLSession) async throws -> OllamaTagsProbeResult {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/tags"))
        request.timeoutInterval = listTimeout
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let data: Data
        let http: HTTPURLResponse
        do {
            (data, http) = try await LoopbackURLSession.perform(
                request, session: session, maximumBytes: URLSessionDataEgressGateway.maximumResponseBytes)
        } catch is DataEgressGatewayError {
            throw DataEgressGatewayError.unreadableModelList
        }
        if notOllamaStatuses.contains(http.statusCode) { return .notOllama }
        guard http.statusCode == 200 else { throw DataEgressGatewayError.unreadableModelList }
        do {
            return .ollamaModels(try OllamaService.parseModels(data))
        } catch {
            // Ollama always sends `models`; LM Studio answers an unknown route with 200 and an error object.
            if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], object["models"] == nil {
                return .notOllama
            }
            throw DataEgressGatewayError.unreadableModelList
        }
    }

    static func parseOpenAIModels(_ data: Data) throws -> [OllamaService.Model] {
        let payload: OpenAIModelsPayload
        do {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            payload = try decoder.decode(OpenAIModelsPayload.self, from: data)
        } catch {
            throw DataEgressGatewayError.unreadableModelList
        }
        guard payload.data != nil || payload.models != nil else {
            throw DataEgressGatewayError.unreadableModelList
        }
        let entries = (payload.data ?? []).map(\.listed) + (payload.models ?? []).map(\.listed)
        // A server can list one model twice and mark only one of the entries.
        let sameName = Dictionary(grouping: entries.filter { !$0.names.isEmpty }, by: { $0.names[0] })
        var seen = Set<String>()
        let models = entries.compactMap { entry -> OllamaService.Model? in
            guard let id = entry.names.first, seen.insert(id).inserted, let same = sameName[id] else { return nil }
            let isRemote = same.contains(where: \.isRemote)
            let kind = entry.type?.lowercased()
            let isEmbeddingOnly = !isRemote && (
                kind == "embedding" || kind == "embeddings" || OllamaService.isEmbeddingModelName(id))
            var model = OllamaService.Model(
                name: id, parameterSize: "", bytes: 0, isRemote: isRemote, isEmbeddingOnly: isEmbeddingOnly)
            model.otherNames = same.flatMap { $0.names.dropFirst() }
            model.needsExactName = true
            return model
        }
        return OllamaService.markingRemote(models)
    }

    private static func fetchOpenAIModels(
        endpoint: URL,
        session: URLSession
    ) async throws -> [OllamaService.Model] {
        var request = URLRequest(url: endpoint.appendingPathComponent("models"))
        request.timeoutInterval = listTimeout
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let data: Data
        let http: HTTPURLResponse
        do {
            (data, http) = try await LoopbackURLSession.perform(
                request, session: session, maximumBytes: URLSessionDataEgressGateway.maximumResponseBytes)
        } catch is DataEgressGatewayError {
            throw DataEgressGatewayError.unreadableModelList
        }
        guard http.statusCode == 200 else { throw DataEgressGatewayError.unreadableModelList }
        return try parseOpenAIModels(data)
    }

    private static func normalizedBasePath(_ rawPath: String) -> String {
        var path = trimTrailingSlashes(rawPath)
        path = strippingTrailingSegment("/chat/completions", from: path)
        path = strippingTrailingSegment("/models", from: path)
        if path.isEmpty { return "/v1" }
        return path.hasPrefix("/") ? path : "/" + path
    }

    private static func trimTrailingSlashes(_ value: String) -> String {
        var result = value
        while result.hasSuffix("/") { result.removeLast() }
        return result
    }

    private static func strippingTrailingSegment(_ segment: String, from path: String) -> String {
        guard path.lowercased().hasSuffix(segment) else { return path }
        return trimTrailingSlashes(String(path.dropLast(segment.count)))
    }

    private struct OpenAIModelsPayload: Decodable {
        let data: [OpenAIModelEntry]?
        let models: [AlternativeModelEntry]?
    }

    private struct OpenAIModelEntry: Decodable {
        let id: String?
        let type: String?
        let remoteHost: String?
        let remoteModel: String?

        var listed: ListedEntry {
            ListedEntry(names: [id], type: type, remoteHost: remoteHost, remoteModel: remoteModel)
        }
    }

    private struct ListedEntry {
        let names: [String]
        let type: String?
        let isRemote: Bool

        init(names: [String?], type: String? = nil, remoteHost: String?, remoteModel: String?) {
            self.names = names.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            self.type = type
            isRemote = remoteHost?.isEmpty == false || remoteModel?.isEmpty == false
                || self.names.contains(where: OllamaService.isRemoteModelName)
        }
    }

    private static func hasSafePath(_ percentEncodedPath: String) -> Bool {
        let lowerEncoded = percentEncodedPath.lowercased()
        guard !lowerEncoded.contains("%2f"),
              !lowerEncoded.contains("%5c"),
              let decoded = percentEncodedPath.removingPercentEncoding,
              !decoded.contains("\\")
        else { return false }
        let segments = decoded.split(separator: "/", omittingEmptySubsequences: false)
        return !segments.contains { $0 == "." || $0 == ".." }
    }

    private struct AlternativeModelEntry: Decodable {
        let name: String?
        let model: String?
        let remoteHost: String?
        let remoteModel: String?

        var listed: ListedEntry {
            ListedEntry(names: [name, model], remoteHost: remoteHost, remoteModel: remoteModel)
        }
    }
}
