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

    private static let discoveryTimeout: TimeInterval = 0.5
    static let ollamaTagsProbeTimeout: TimeInterval = 3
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
        guard isCanonicalLoopbackHost(host),
              DataEgressDestination.scope(forHost: host) == .localDevice
        else { return .failure(.notLoopback) }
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
        // Probe `/api/tags` on every non-Ollama preset so discovery matches gateway locality enforcement.
        switch try await probeOllamaTags(for: endpoint, timeout: discoveryTimeout, session: session) {
        case .ollamaModels(let listed):
            return listed
        case .notOllama:
            break
        }
        return try await fetchOpenAIModels(endpoint: endpoint, session: session)
    }

    /// Preserves any non-root path prefix while stripping trailing `/chat/completions` and `/v1` segments.
    static func ollamaServiceBaseURL(for endpoint: URL) -> URL? {
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { return nil }
        components.query = nil
        components.fragment = nil
        var path = trimTrailingSlashes(components.path)
        path = strippingTrailingSegment("/chat/completions", from: path)
        path = strippingTrailingSegment("/v1", from: path)
        components.path = path
        return components.url
    }

    static func probeOllamaTags(
        for endpoint: URL,
        timeout: TimeInterval,
        session: URLSession = LoopbackURLSession.session
    ) async throws -> OllamaTagsProbeResult {
        guard let baseURL = ollamaServiceBaseURL(for: endpoint) else {
            throw DataEgressGatewayError.unreadableModelList
        }
        var request = URLRequest(url: baseURL.appendingPathComponent("api/tags"))
        request.timeoutInterval = timeout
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
        var seen = Set<String>()
        var result: [OllamaService.Model] = []
        let candidates = (payload.data ?? []).map { ($0.id, $0.type, false) }
            + (payload.models ?? []).map { entry in
                let aliasedRemote = entry.remoteHost?.isEmpty == false || entry.remoteModel?.isEmpty == false
                return (entry.name ?? entry.model, nil, aliasedRemote)
            }
        for (rawID, rawType, aliasedRemote) in candidates {
            guard let id = rawID?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty,
                  seen.insert(id).inserted
            else { continue }
            let isRemote = aliasedRemote || OllamaService.isRemoteModelName(id)
            let kind = rawType?.lowercased()
            let isEmbeddingOnly = !isRemote && (
                kind == "embedding" || kind == "embeddings" || OllamaService.isEmbeddingModelName(id))
            result.append(OllamaService.Model(
                name: id, parameterSize: "", bytes: 0, isRemote: isRemote, isEmbeddingOnly: isEmbeddingOnly))
        }
        return result
    }

    private static func fetchOpenAIModels(
        endpoint: URL,
        session: URLSession
    ) async throws -> [OllamaService.Model] {
        var request = URLRequest(url: endpoint.appendingPathComponent("models"))
        request.timeoutInterval = discoveryTimeout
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
    }

    private static func isCanonicalLoopbackHost(_ rawHost: String) -> Bool {
        let lower = rawHost.lowercased()
        if lower == "::1" || lower == "[::1]" { return true }
        if isCanonicalLoopbackIPv4(lower) { return true }
        guard !lower.hasSuffix("..") else { return false }
        let dnsHost = lower.hasSuffix(".") ? String(lower.dropLast()) : lower
        if dnsHost == "localhost" { return true }
        guard dnsHost.hasSuffix(".localhost") else { return false }
        return dnsHost.split(separator: ".", omittingEmptySubsequences: false).allSatisfy(isValidDNSLabel)
    }

    private static func isCanonicalLoopbackIPv4(_ host: String) -> Bool {
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4, octets.first == "127" else { return false }
        return octets.allSatisfy { octet in
            guard !octet.isEmpty,
                  octet.allSatisfy({ ("0"..."9").contains($0) }),
                  octet.count == 1 || octet.first != "0",
                  let value = Int(octet)
            else { return false }
            return value >= 0 && value <= 255
        }
    }

    private static func isValidDNSLabel(_ label: Substring) -> Bool {
        guard !label.isEmpty,
              label.count <= 63,
              let first = label.first, let last = label.last,
              first != "-", last != "-"
        else { return false }
        return label.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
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
    }
}
