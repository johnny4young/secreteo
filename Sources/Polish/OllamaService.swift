import Foundation

/// Local models through Ollama's OpenAI-compatible endpoint on this Mac. It needs no key,
/// and Polish talks to it only through the loopback gateway.
public enum OllamaService {
    public static let baseURL = URL(string: "http://localhost:11434")!
    public static var openAIEndpoint: URL { baseURL.appendingPathComponent("v1") }
    public static let downloadURL = URL(string: "https://ollama.com/download")!
    public static let homebrewInstallCommand = "brew install --cask ollama"

    public enum InstallationState: Sendable, Equatable {
        case notInstalled
        case installedNotRunning
    }

    public struct Model: Sendable, Identifiable, Equatable {
        public let name: String
        public let parameterSize: String
        public let bytes: Int64
        public let isRemote: Bool
        public let isEmbeddingOnly: Bool
        public let supportsThinking: Bool
        public var id: String { name }

        public init(
            name: String,
            parameterSize: String,
            bytes: Int64,
            isRemote: Bool = false,
            isEmbeddingOnly: Bool = false,
            supportsThinking: Bool = false
        ) {
            self.name = name
            self.parameterSize = parameterSize
            self.bytes = bytes
            self.isRemote = isRemote
            self.isEmbeddingOnly = isEmbeddingOnly
            self.supportsThinking = supportsThinking
        }
    }

    public enum RecommendationRole: Sendable, Equatable {
        case primary
        case faster
        case alternative
    }

    public struct RecommendedModel: Sendable, Identifiable, Equatable {
        public let name: String
        public let approximateSize: String
        public let role: RecommendationRole
        public var id: String { name }

        public init(name: String, approximateSize: String, role: RecommendationRole) {
            self.name = name
            self.approximateSize = approximateSize
            self.role = role
        }
    }

    public struct PullProgress: Sendable, Equatable {
        public let status: String
        public let completedBytes: Int64
        public let totalBytes: Int64

        public var fraction: Double? {
            guard totalBytes > 0 else { return nil }
            return min(max(Double(completedBytes) / Double(totalBytes), 0), 1)
        }

        public init(status: String, completedBytes: Int64 = 0, totalBytes: Int64 = 0) {
            self.status = status
            self.completedBytes = completedBytes
            self.totalBytes = totalBytes
        }
    }

    private static let thinkingCache = ThinkingCache()
    private static let gibibyte: UInt64 = 1_024 * 1_024 * 1_024

    /// State-of-the-art local Polish models sized to leave memory for Parakeet on this Mac.
    public static func recommendedModels(
        physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) -> [RecommendedModel] {
        if physicalMemory <= 8 * gibibyte {
            return [
                RecommendedModel(name: "qwen3.5:2b", approximateSize: "~2.7 GB", role: .primary),
                RecommendedModel(name: "gemma4:e2b", approximateSize: "~3.3 GB", role: .alternative)
            ]
        }
        if physicalMemory <= 24 * gibibyte {
            return [
                RecommendedModel(name: "qwen3.5:4b", approximateSize: "~3.4 GB", role: .primary),
                RecommendedModel(name: "gemma4:e4b", approximateSize: "~5.0 GB", role: .alternative)
            ]
        }
        return [
            RecommendedModel(name: "qwen3.5:9b", approximateSize: "~6.6 GB", role: .primary),
            RecommendedModel(name: "ministral-3:8b", approximateSize: "~6.0 GB", role: .faster),
            RecommendedModel(name: "gemma4:e4b", approximateSize: "~5.0 GB", role: .faster)
        ]
    }

    /// Checks standard macOS app and CLI paths without launching a subprocess.
    public static func installationState(
        fileManager: FileManager = .default,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> InstallationState {
        let paths = [
            "/Applications/Ollama.app",
            homeDirectory.appendingPathComponent("Applications/Ollama.app").path,
            "/opt/homebrew/bin/ollama",
            "/usr/local/bin/ollama"
        ]
        return paths.contains { fileManager.fileExists(atPath: $0) } ? .installedNotRunning : .notInstalled
    }

    public static func installedAppURL(
        fileManager: FileManager = .default,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL? {
        let candidates = [
            URL(fileURLWithPath: "/Applications/Ollama.app"),
            homeDirectory.appendingPathComponent("Applications/Ollama.app")
        ]
        return candidates.first { fileManager.fileExists(atPath: $0.path) }
    }

    /// Ollama's cloud tag convention (`:cloud` or `:<tag>-cloud`). A colon before a slash is a registry port.
    public static func isRemoteModelName(_ name: String) -> Bool {
        guard let colon = name.lastIndex(of: ":") else { return false }
        let tag = name[name.index(after: colon)...].lowercased()
        return !tag.contains("/") && (tag == "cloud" || tag.hasSuffix("-cloud"))
    }

    /// Fallback check when `/api/show` does not report model capabilities.
    public static func isEmbeddingModelName(_ name: String) -> Bool {
        let base = (name.split(separator: ":", maxSplits: 1).first.map(String.init) ?? name).lowercased()
        return base.contains("embed")
            || base.hasPrefix("bge-")
            || base == "all-minilm"
            || base.hasPrefix("all-minilm-")
    }

    /// Ollama reads a name without a tag as `:latest`.
    public static func model(named name: String, in models: [Model]) -> Model? {
        models.first { $0.name == name } ?? models.first { $0.name == "\(name):latest" }
    }

    /// The models Ollama lists, remote ones included. Throws when it does not answer or the list is unreadable.
    public static func models(includeCapabilities: Bool = true) async throws -> [Model] {
        try await models(session: LoopbackURLSession.session, includeCapabilities: includeCapabilities)
    }

    static func models(
        baseURL: URL = Self.baseURL,
        session: URLSession,
        includeCapabilities: Bool = true
    ) async throws -> [Model] {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/tags"))
        request.timeoutInterval = 3
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let data: Data
        let http: HTTPURLResponse
        do {
            (data, http) = try await LoopbackURLSession.perform(
                request, session: session, maximumBytes: URLSessionDataEgressGateway.maximumResponseBytes)
        } catch is DataEgressGatewayError {
            throw unreadableList
        }
        guard http.statusCode == 200 else { throw unreadableList }
        let parsed = try parseModels(data)
        guard includeCapabilities else { return parsed }
        return await enrichCapabilities(parsed, baseURL: baseURL, session: session)
    }

    /// Pulls a local model through Ollama's loopback `/api/pull` streaming endpoint.
    public static func pull(
        model: String,
        onProgress: @escaping @Sendable (PullProgress) async -> Void
    ) async throws {
        try await pull(model: model, session: LoopbackURLSession.session, onProgress: onProgress)
    }

    static func pull(
        model: String,
        baseURL: URL = Self.baseURL,
        session: URLSession,
        onProgress: @escaping @Sendable (PullProgress) async -> Void
    ) async throws {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isRemoteModelName(trimmed) else {
            throw DataEgressGatewayError.remoteModelRefused(trimmed)
        }
        guard DataEgressDestination(url: baseURL).scope == .localDevice else {
            throw DataEgressGatewayError.invalidMetadata("Ollama pull requires a loopback destination")
        }
        var request = URLRequest(url: baseURL.appendingPathComponent("api/pull"))
        request.httpMethod = "POST"
        request.timeoutInterval = 600
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["model": trimmed, "stream": true])
        let (bytes, response) = try await session.bytes(for: request, delegate: DataEgressRedirectBlocker())
        guard let http = response as? HTTPURLResponse else {
            throw DataEgressGatewayError.nonHTTPResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw PolishProviderError.providerFailed("HTTP \(http.statusCode)")
        }
        try await readPullStream(bytes, onProgress: onProgress)
        thinkingCache.remove(trimmed)
    }

    public static func supportsThinking(model: String) async -> Bool {
        await supportsThinking(model: model, baseURL: Self.baseURL, session: LoopbackURLSession.session)
    }

    static func supportsThinking(
        model: String,
        baseURL: URL = Self.baseURL,
        session: URLSession
    ) async -> Bool {
        if let cached = thinkingCache.value(for: model) { return cached }
        let caps = await capabilities(for: model, baseURL: baseURL, session: session)
        let supports = caps?.contains("thinking") == true
        if caps != nil {
            thinkingCache.set(supports, for: model)
        }
        return supports
    }

    static func capabilities(
        for modelName: String,
        baseURL: URL = Self.baseURL,
        session: URLSession
    ) async -> Set<String>? {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/show"))
        request.httpMethod = "POST"
        request.timeoutInterval = 2
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let body = try? JSONSerialization.data(withJSONObject: ["name": modelName]) else { return nil }
        request.httpBody = body
        guard let (data, http) = try? await LoopbackURLSession.perform(
            request, session: session, maximumBytes: URLSessionDataEgressGateway.maximumResponseBytes),
              http.statusCode == 200,
              let decoded = try? JSONDecoder().decode(ShowResponse.self, from: data),
              let capabilities = decoded.capabilities
        else { return nil }
        return Set(capabilities.map { $0.lowercased() })
    }

    private static func enrichCapabilities(
        _ models: [Model],
        baseURL: URL,
        session: URLSession
    ) async -> [Model] {
        await withTaskGroup(of: (Int, Model).self) { group in
            for (index, model) in models.enumerated() {
                group.addTask {
                    guard !model.isRemote else { return (index, model) }
                    let caps = await capabilities(for: model.name, baseURL: baseURL, session: session)
                    let isEmbedding: Bool
                    let thinking: Bool
                    if let caps, !caps.isEmpty {
                        isEmbedding = caps.contains("embedding") && !caps.contains("completion")
                        thinking = caps.contains("thinking")
                        thinkingCache.set(thinking, for: model.name)
                    } else {
                        isEmbedding = isEmbeddingModelName(model.name)
                        thinking = false
                    }
                    return (index, Model(
                        name: model.name, parameterSize: model.parameterSize, bytes: model.bytes,
                        isRemote: false, isEmbeddingOnly: isEmbedding, supportsThinking: thinking))
                }
            }
            var result = models
            for await (index, enriched) in group { result[index] = enriched }
            return result
        }
    }

    private static func readPullStream(
        _ bytes: URLSession.AsyncBytes,
        onProgress: @escaping @Sendable (PullProgress) async -> Void
    ) async throws {
        var lineBytes: [UInt8] = []
        var lastPercent = -1
        var lastStatus = ""
        for try await byte in bytes {
            if byte == 0x0A {
                try await handlePullLine(
                    Data(lineBytes), lastPercent: &lastPercent, lastStatus: &lastStatus, onProgress: onProgress)
                lineBytes.removeAll(keepingCapacity: true)
            } else if byte != 0x0D {
                lineBytes.append(byte)
            }
        }
        if !lineBytes.isEmpty {
            try await handlePullLine(
                Data(lineBytes), lastPercent: &lastPercent, lastStatus: &lastStatus, onProgress: onProgress)
        }
    }

    private static func handlePullLine(
        _ data: Data,
        lastPercent: inout Int,
        lastStatus: inout String,
        onProgress: @escaping @Sendable (PullProgress) async -> Void
    ) async throws {
        guard !data.isEmpty,
              let event = try? JSONDecoder().decode(PullEvent.self, from: data)
        else { return }
        if let error = event.error, !error.isEmpty {
            throw PolishProviderError.providerFailed(error)
        }
        let progress = PullProgress(
            status: event.status ?? "",
            completedBytes: event.completed ?? 0,
            totalBytes: event.total ?? 0)
        let percent = progress.fraction.map { Int($0 * 100) } ?? -1
        guard percent != lastPercent || progress.status != lastStatus else { return }
        lastPercent = percent
        lastStatus = progress.status
        await onProgress(progress)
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
    private struct ShowResponse: Decodable {
        let capabilities: [String]?
    }
    private struct PullEvent: Decodable {
        let status: String?
        let completed: Int64?
        let total: Int64?
        let error: String?
    }

    static func parseModels(_ data: Data) throws -> [Model] {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Tags.self, from: data).models.map {
            let isRemote = $0.remoteHost?.isEmpty == false || $0.remoteModel?.isEmpty == false
                || isRemoteModelName($0.name)
            return Model(
                name: $0.name,
                parameterSize: $0.details?.parameterSize ?? "",
                bytes: $0.size ?? 0,
                isRemote: isRemote,
                isEmbeddingOnly: !isRemote && isEmbeddingModelName($0.name))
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
            gateway: gateway,
            supportsThinking: { name in await supportsThinking(model: name) })
    }
}

/// Serializes cached `/api/show` thinking-capability lookups; all mutable state is guarded by `lock`.
private final class ThinkingCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: Bool] = [:]

    func value(for model: String) -> Bool? {
        lock.withLock { entries[model] }
    }

    func set(_ value: Bool, for model: String) {
        lock.withLock { entries[model] = value }
    }

    func remove(_ model: String) {
        lock.withLock { _ = entries.removeValue(forKey: model) }
    }
}
