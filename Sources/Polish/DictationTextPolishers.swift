import DictationKit
import Foundation

/// Ollama's OpenAI-compatible endpoint, reached only through the egress
/// gateway, which refuses any destination that is not loopback.
public struct OpenAICompatibleDictationPolisher: DictationTextPolishing {
    public let endpoint: URL
    public let model: String
    private let apiKey: String
    private let gateway: any DataEgressGateway
    private let supportsThinking: @Sendable (String) async -> Bool

    public init(
        endpoint: URL,
        model: String,
        apiKey: String,
        gateway: any DataEgressGateway,
        supportsThinking: @escaping @Sendable (String) async -> Bool = { _ in false }
    ) {
        self.endpoint = endpoint
        self.model = model
        self.apiKey = apiKey
        self.gateway = gateway
        self.supportsThinking = supportsThinking
    }

    public func polish(_ text: String, recipe: String?, vocabulary: [String]) async throws -> String {
        try await polish(text, recipe: recipe, vocabulary: vocabulary, accentCorrections: [])
    }

    public func polish(
        _ text: String,
        recipe: String?,
        vocabulary: [String],
        accentCorrections: [DictationReplacement]
    ) async throws -> String {
        try await polish(
            text, recipe: recipe, vocabulary: vocabulary, accentCorrections: accentCorrections, contextTerms: [])
    }

    public func polish(
        _ text: String,
        recipe: String?,
        vocabulary: [String],
        accentCorrections: [DictationReplacement],
        contextTerms: [String]
    ) async throws -> String {
        let prompt = try DictationPolishPrompt.make(
            text,
            recipe: recipe,
            vocabulary: vocabulary,
            accentCorrections: accentCorrections,
            contextTerms: contextTerms)
        let disablesThinking = await supportsThinking(model)
        var response = try await send(prompt, disableThinking: disablesThinking)
        // Ollama before 0.12.4 rejects the request over the field that turns thinking off.
        if disablesThinking, response.statusCode == 400 {
            response = try await send(prompt, disableThinking: false)
        }
        let content = try OpenAICompatibleChatCodec.responseContent(
            data: response.data,
            statusCode: response.statusCode)
        return DictationPolishPrompt.normalize(content, source: text)
    }

    private func send(
        _ prompt: DictationPolishPrompt.Value, disableThinking: Bool
    ) async throws -> DataEgressResponse {
        let request = try OpenAICompatibleChatCodec.urlRequest(
            endpoint: endpoint,
            model: model,
            apiKey: apiKey,
            system: prompt.system,
            user: prompt.user,
            temperature: 0.0,
            maxTokens: prompt.maximumResponseTokens,
            disableThinking: disableThinking)
        let metadata = DataEgressRequest(
            destination: DataEgressDestination(url: endpoint.appendingPathComponent("chat/completions")),
            providerDisclosure: DataEgressProviderDisclosure(
                providerID: endpoint.host ?? "Ollama",
                modelID: model))
        return try await gateway.perform(request, metadata: metadata)
    }
}

#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple's on-device model.
public struct FoundationModelDictationPolisher: DictationTextPolishing {
    private let unavailabilityReason: @Sendable () -> String?

    public init(
        unavailabilityReason: @escaping @Sendable () -> String? = {
            FoundationModelsAvailability.unavailabilityReason()
        }
    ) {
        self.unavailabilityReason = unavailabilityReason
    }

    public func polish(_ text: String, recipe: String?, vocabulary: [String]) async throws -> String {
        try await polish(text, recipe: recipe, vocabulary: vocabulary, accentCorrections: [])
    }

    public func polish(
        _ text: String,
        recipe: String?,
        vocabulary: [String],
        accentCorrections: [DictationReplacement]
    ) async throws -> String {
        try await polish(
            text, recipe: recipe, vocabulary: vocabulary, accentCorrections: accentCorrections, contextTerms: [])
    }

    public func polish(
        _ text: String,
        recipe: String?,
        vocabulary: [String],
        accentCorrections: [DictationReplacement],
        contextTerms: [String]
    ) async throws -> String {
        if let reason = unavailabilityReason() {
            throw DictationPolishUnavailable(reason: reason)
        }
        #if canImport(FoundationModels)
        guard #available(macOS 26, *) else {
            throw DictationPolishUnavailable(reason: FoundationModelsAvailability.macOSVersionRequiredReason)
        }
        let prompt = try DictationPolishPrompt.make(
            text,
            recipe: recipe,
            vocabulary: vocabulary,
            accentCorrections: accentCorrections,
            contextTerms: contextTerms)
        let session = LanguageModelSession(instructions: prompt.system)
        let content = try await session.respond(
            to: prompt.user,
            options: .greedy(maximumResponseTokens: prompt.maximumResponseTokens)
        ).content
        return DictationPolishPrompt.normalize(content, source: text)
        #else
        throw DictationPolishUnavailable(reason: FoundationModelsAvailability.macOSVersionRequiredReason)
        #endif
    }
}
