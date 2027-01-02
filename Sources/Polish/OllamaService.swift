import Foundation

/// Local models through Ollama's OpenAI-compatible endpoint on this Mac. It needs no key,
/// and Polish talks to it only through the loopback gateway.
public enum OllamaService {
    public static let baseURL = URL(string: "http://localhost:11434")!
    public static var openAIEndpoint: URL { baseURL.appendingPathComponent("v1") }
    public static let downloadURL = URL(string: "https://ollama.com/download")!
    public static let homebrewInstallCommand = "brew install --cask ollama-app"

    public enum InstallationState: Sendable, Equatable {
        case notInstalled
        /// `app` is nil when only the command line tool is installed, which nothing can open.
        case installedNotRunning(app: URL?)
    }

    public struct Model: Sendable, Identifiable, Equatable {
        public let name: String
        public let aliases: [String]
        public let parameterSize: String
        public let bytes: Int64
        public let isRemote: Bool
        public let isEmbeddingOnly: Bool
        public var id: String { name }

        var allNames: [String] { [name] + aliases }
        var canonicalNames: [String] { allNames.map(OllamaService.canonicalModelName).filter { !$0.isEmpty } }

        public init(
            name: String,
            aliases: [String] = [],
            parameterSize: String,
            bytes: Int64,
            isRemote: Bool = false,
            isEmbeddingOnly: Bool = false
        ) {
            self.name = name
            self.aliases = aliases
            self.parameterSize = parameterSize
            self.bytes = bytes
            self.isRemote = isRemote
            self.isEmbeddingOnly = isEmbeddingOnly
        }
    }

    public struct RecommendedModel: Sendable, Identifiable, Equatable {
        public let name: String
        /// What the registry downloads, so progress is known before Ollama reports every layer.
        public let bytes: Int64
        public var id: String { name }
        public var approximateSize: String {
            "~\((Double(bytes) / 1e9).formatted(.number.precision(.fractionLength(1)))) GB"
        }

        public init(name: String, bytes: Int64) {
            self.name = name
            self.bytes = bytes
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

    /// Local Polish models sized to leave memory for Parakeet on this Mac, best first.
    public static func recommendedModels(
        physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) -> [RecommendedModel] {
        if physicalMemory <= 8 * gibibyte {
            return [
                RecommendedModel(name: "qwen3.5:2b", bytes: 2_683_396_637),
                RecommendedModel(name: "gemma4:e2b", bytes: 4_587_156_264)
            ]
        }
        if physicalMemory <= 24 * gibibyte {
            return [
                RecommendedModel(name: "qwen3.5:4b", bytes: 3_324_173_757),
                RecommendedModel(name: "gemma4:e4b", bytes: 6_583_656_264)
            ]
        }
        return [
            RecommendedModel(name: "qwen3.5:9b", bytes: 6_550_825_373),
            RecommendedModel(name: "ministral-3:8b", bytes: 6_022_236_102),
            RecommendedModel(name: "gemma4:e4b", bytes: 6_583_656_264)
        ]
    }

    /// Checks standard macOS app and CLI paths without launching a subprocess.
    public static func installationState(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> InstallationState {
        let apps = [
            URL(fileURLWithPath: "/Applications/Ollama.app"),
            homeDirectory.appendingPathComponent("Applications/Ollama.app")
        ]
        if let app = apps.first(where: { exists($0.path) }) { return .installedNotRunning(app: app) }
        let tools = ["/opt/homebrew/bin/ollama", "/usr/local/bin/ollama"]
        return tools.contains(where: exists) ? .installedNotRunning(app: nil) : .notInstalled
    }

    /// Ollama's cloud tag convention (`:cloud` or `:<tag>-cloud`), including a trailing `:local` override.
    /// A colon before a slash is a registry port.
    public static func isRemoteModelName(_ name: String) -> Bool {
        let trimmed = name
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "/")))
            .lowercased()
        return hasCloudTag(trimmed) || withoutLocalSuffix(trimmed).map(hasCloudTag) == true
    }

    /// Fallback check when an older Ollama lists models without capabilities.
    public static func isEmbeddingModelName(_ name: String) -> Bool {
        // Folders and owners say nothing about the model, so only the last path component counts.
        let file = name.split(separator: "/").last ?? ""
        let base = (file.split(separator: ":", maxSplits: 1).first ?? "").lowercased()
        return base.contains("embed")
            || base.hasPrefix("bge-")
            || base == "all-minilm"
            || base.hasPrefix("all-minilm-")
    }

    /// Matches a model name after Ollama canonicalization, preferring any remote entry over a local one.
    public static func model(named name: String, in models: [Model]) -> Model? {
        let candidates = matchKeys(for: name)
        guard !candidates.isEmpty else { return nil }
        if let remote = models.first(where: { model in
            model.isRemote && candidates.contains(where: model.canonicalNames.contains)
        }) {
            return remote
        }
        for candidate in candidates {
            if let match = models.first(where: { $0.canonicalNames.contains(candidate) }) {
                return match
            }
        }
        return nil
    }

    /// The models Ollama lists, remote ones included. Throws when it does not answer or the list is unreadable.
    public static func models() async throws -> [Model] {
        try await models(session: LoopbackURLSession.session)
    }

    static func models(baseURL: URL = Self.baseURL, session: URLSession) async throws -> [Model] {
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
        return try parseModels(data)
    }

    /// Pulls a local model through Ollama's loopback `/api/pull` streaming endpoint.
    public static func pull(
        _ model: RecommendedModel,
        onProgress: @escaping @Sendable (PullProgress) async -> Void
    ) async throws {
        try await pull(
            model: model.name, expectedBytes: model.bytes, session: LoopbackURLSession.session, onProgress: onProgress)
    }

    static func pull(
        model: String,
        expectedBytes: Int64,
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
        var report = PullReport(expectedBytes: expectedBytes)
        for try await line in bytes.lines {
            if let progress = try report.progress(after: line) { await onProgress(progress) }
        }
        // Ollama ends a finished pull with "success"; a stream cut short leaves a partial model.
        guard report.status == "success" else {
            throw PolishProviderError.providerFailed("incomplete Ollama pull")
        }
        await thinkingCache.set(nil, for: trimmed)
    }

    public static func supportsThinking(model: String) async -> Bool {
        await supportsThinking(model: model, baseURL: Self.baseURL, session: LoopbackURLSession.session)
    }

    static func supportsThinking(
        model: String,
        baseURL: URL = Self.baseURL,
        session: URLSession
    ) async -> Bool {
        // The gateway refuses a cloud tag without a network call, so this must not make one first.
        guard !isRemoteModelName(model) else { return false }
        if let known = await thinkingCache.supports[model] { return known }
        guard let capabilities = await capabilities(for: model, baseURL: baseURL, session: session) else {
            return false
        }
        let supports = capabilities.contains("thinking")
        await thinkingCache.set(supports, for: model)
        return supports
    }

    private static func capabilities(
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
        guard let body = try? JSONSerialization.data(withJSONObject: ["model": modelName]) else { return nil }
        request.httpBody = body
        guard let (data, http) = try? await LoopbackURLSession.perform(
            request, session: session, maximumBytes: URLSessionDataEgressGateway.maximumResponseBytes),
              http.statusCode == 200,
              let decoded = try? JSONDecoder().decode(ShowResponse.self, from: data),
              let capabilities = decoded.capabilities
        else { return nil }
        return Set(capabilities.map { $0.lowercased() })
    }

    /// Adds up the layers of a pull. Ollama reports each one from zero, and the largest is not always first.
    private struct PullReport {
        let expectedBytes: Int64
        private(set) var status = ""
        private var layers: [String: (completed: Int64, total: Int64)] = [:]
        private var percent: Int?

        init(expectedBytes: Int64) {
            self.expectedBytes = expectedBytes
        }

        /// Nil when the line changes neither the status nor the whole percent.
        mutating func progress(after line: String) throws -> PullProgress? {
            guard let event = try? JSONDecoder().decode(PullEvent.self, from: Data(line.utf8)) else { return nil }
            if let error = event.error, !error.isEmpty {
                throw PolishProviderError.providerFailed(error)
            }
            if let digest = event.digest, let total = event.total {
                layers[digest] = (event.completed ?? 0, total)
            }
            let known = layers.values.reduce(0) { $0 + $1.total }
            let progress = PullProgress(
                status: event.status ?? "",
                completedBytes: layers.values.reduce(0) { $0 + $1.completed },
                totalBytes: layers.isEmpty ? 0 : max(known, expectedBytes))
            let percent = progress.fraction.map { Int($0 * 100) }
            guard percent != self.percent || progress.status != status else { return nil }
            self.percent = percent
            status = progress.status
            return progress
        }
    }

    private static let unreadableList = PolishProviderError.providerFailed("unreadable Ollama model list")

    private struct Tags: Decodable {
        let models: [Entry]
    }
    private struct Entry: Decodable {
        let name: String?
        let model: String?
        let size: Size?
        let details: Details?
        let capabilities: [String]?
        let remoteHost: String?
        let remoteModel: String?
    }
    /// Some llama-server builds serve this route with an empty string as the size.
    private struct Size: Decodable {
        let bytes: Int64

        init(from decoder: any Decoder) throws {
            bytes = (try? decoder.singleValueContainer().decode(Int64.self)) ?? 0
        }
    }
    private struct Details: Decodable {
        let parameterSize: String?
    }
    private struct ShowResponse: Decodable {
        let capabilities: [String]?
    }
    private struct PullEvent: Decodable {
        let status: String?
        let digest: String?
        let completed: Int64?
        let total: Int64?
        let error: String?
    }

    private static func isEmbeddingOnly(_ name: String, capabilities: [String]?) -> Bool {
        guard let capabilities, !capabilities.isEmpty else { return isEmbeddingModelName(name) }
        return capabilities.contains("embedding") && !capabilities.contains("completion")
    }

    static func parseModels(_ data: Data) throws -> [Model] {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let parsed = try decoder.decode(Tags.self, from: data).models.map { entry -> Model in
            let rawNames = [entry.name, entry.model]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let names = rawNames.filter { !canonicalModelName($0).isEmpty }
            guard let primaryName = names.first else { throw unreadableList }
            let primaryCanonical = canonicalModelName(primaryName)
            let aliases = names.dropFirst().filter { canonicalModelName($0) != primaryCanonical }
            let isRemote = entry.remoteHost?.isEmpty == false || entry.remoteModel?.isEmpty == false
                || rawNames.contains(where: isRemoteModelName)
            return Model(
                name: primaryName,
                aliases: aliases,
                parameterSize: entry.details?.parameterSize ?? "",
                bytes: entry.size?.bytes ?? 0,
                isRemote: isRemote,
                isEmbeddingOnly: !isRemote && isEmbeddingOnly(primaryName, capabilities: entry.capabilities))
        }
        return propagateRemoteFlags(into: parsed, from: parsed)
    }

    /// Pinned to the fixed loopback service.
    /// Not a default argument below: its async closure would also be compiled into the calling module, and the
    /// linker can run one copy's code in the other's smaller frame, which corrupts the task.
    public static func dictationPolisher(
        model: String,
        gateway: any DataEgressGateway
    ) -> OpenAICompatibleDictationPolisher {
        dictationPolisher(model: model, gateway: gateway, supportsThinking: { await supportsThinking(model: $0) })
    }

    public static func dictationPolisher(
        model: String,
        gateway: any DataEgressGateway,
        supportsThinking: @escaping @Sendable (String) async -> Bool
    ) -> OpenAICompatibleDictationPolisher {
        OpenAICompatibleDictationPolisher(
            endpoint: openAIEndpoint,
            model: model,
            apiKey: "ollama",
            gateway: gateway,
            supportsThinking: supportsThinking)
    }
}

/// Whether each asked model can think, kept so Polish asks once per model.
private actor ThinkingCache {
    private(set) var supports: [String: Bool] = [:]

    func set(_ value: Bool?, for model: String) {
        supports[model] = value
    }
}

extension OllamaService {
    static func normalizedModelName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func lastModelPathComponent(_ name: String) -> Substring {
        guard let slash = name.lastIndex(of: "/") else { return name[...] }
        return name[name.index(after: slash)...]
    }

    private static func hasCloudTag(_ normalized: String) -> Bool {
        let last = lastModelPathComponent(normalized)
        guard let colon = last.lastIndex(of: ":") else { return false }
        let tag = last[last.index(after: colon)...]
        return tag == "cloud" || tag.hasSuffix("-cloud")
    }

    static func canonicalModelName(_ name: String) -> String {
        var value = normalizedModelName(name)
        for host in ["registry.ollama.ai/", "ollama.com/"] where value.hasPrefix(host) {
            let remainder = value.dropFirst(host.count)
            // Only strip the registry host when a namespace follows (e.g. ollama.com/library/model).
            if remainder.contains("/") {
                value = String(remainder)
            }
            break
        }
        if value.hasPrefix("library/") {
            value.removeFirst("library/".count)
        }
        let last = lastModelPathComponent(value)
        guard !last.isEmpty else { return "" }
        return last.contains(":") ? value : "\(value):latest"
    }

    static func withoutLocalSuffix(_ name: String) -> String? {
        let normalized = normalizedModelName(name)
        let last = lastModelPathComponent(normalized)
        let suffix = ":local"
        guard last.hasSuffix(suffix), last.count > suffix.count else { return nil }
        return String(normalized.dropLast(suffix.count))
    }

    static func matchKeys(for name: String) -> [String] {
        let primary = canonicalModelName(name)
        guard !primary.isEmpty else { return [] }
        if let stripped = withoutLocalSuffix(name) {
            let base = canonicalModelName(stripped)
            if !base.isEmpty, base != primary {
                return [primary, base]
            }
        }
        return [primary]
    }

    static func propagateRemoteFlags(into models: [Model], from source: [Model]) -> [Model] {
        var tainted = Set<String>()
        var queue: [String] = []
        for model in source where model.isRemote {
            for key in model.canonicalNames where tainted.insert(key).inserted { queue.append(key) }
        }
        for model in models where model.isRemote {
            for key in model.canonicalNames where tainted.insert(key).inserted { queue.append(key) }
        }
        guard !queue.isEmpty else { return models }

        var indicesByKey: [String: [Int]] = [:]
        for (index, model) in models.enumerated() where !model.isRemote {
            for key in model.allNames.flatMap(matchKeys(for:)) {
                indicesByKey[key, default: []].append(index)
            }
        }

        var marked = models.map(\.isRemote)
        var head = 0
        while head < queue.count {
            let key = queue[head]
            head += 1
            for index in indicesByKey[key] ?? [] where !marked[index] {
                marked[index] = true
                for canonical in models[index].canonicalNames where tainted.insert(canonical).inserted {
                    queue.append(canonical)
                }
            }
        }

        return zip(models, marked).map { model, isRemote in
            guard isRemote, !model.isRemote else { return model }
            return Model(
                name: model.name,
                aliases: model.aliases,
                parameterSize: model.parameterSize,
                bytes: model.bytes,
                isRemote: true,
                isEmbeddingOnly: false)
        }
    }
}
