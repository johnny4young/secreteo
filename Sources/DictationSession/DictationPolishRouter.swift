import DictationKit
import Foundation
import Polish

/// The engine Polish and Rewrite use: Apple's model or a server at a loopback address.
enum DictationPolishEngine: String, CaseIterable, Sendable {
    case appleOnDevice
    case ollama

    static let defaultsKey = "dictationPolishEngine"
    static let ollamaModelKey = "dictationPolishOllamaModel"
    static let localServerPresetKey = "dictationPolishLocalServerPreset"
    static let localServerCustomURLKey = "dictationPolishLocalServerCustomURL"
    static let localServerModelPrefix = "dictationPolishLocalServerModel."
    static let otherServersAcceptedKey = "dictationPolishOtherServersAccepted"

    static func current(in defaults: UserDefaults, capability: FoundationModelsCapability) -> Self {
        defaults.string(forKey: defaultsKey).flatMap(Self.init(rawValue:)) ?? capability.defaultPolishEngine
    }

    static func localServerPreset(in defaults: UserDefaults) -> LocalOpenAIServerPreset {
        defaults.string(forKey: localServerPresetKey)
            .flatMap(LocalOpenAIServerPreset.init(rawValue:)) ?? .ollama
    }

    /// Any server but Ollama can run the model on another machine, so the user accepts that once.
    static func isAccepted(_ preset: LocalOpenAIServerPreset, in defaults: UserDefaults) -> Bool {
        preset == .ollama || defaults.bool(forKey: otherServersAcceptedKey)
    }

    /// Only these engines get text spoken before capture ends, which may still be cancelled, and cursor hints.
    static func keepsTextOnThisMac(in defaults: UserDefaults, capability: FoundationModelsCapability) -> Bool {
        keepsTextOnThisMac(current(in: defaults, capability: capability), preset: localServerPreset(in: defaults))
    }

    static func keepsTextOnThisMac(_ engine: Self, preset: LocalOpenAIServerPreset) -> Bool {
        engine == .appleOnDevice || preset == .ollama
    }

    static func acceptance(of preset: LocalOpenAIServerPreset) -> [String: Any] {
        [otherServersAcceptedKey: true, localServerPresetKey: preset.rawValue]
    }

    static func localServerModelKey(for preset: LocalOpenAIServerPreset) -> String {
        preset == .ollama ? ollamaModelKey : localServerModelPrefix + preset.rawValue
    }

    static func localServerModel(for preset: LocalOpenAIServerPreset, in defaults: UserDefaults) -> String? {
        let model = (defaults.string(forKey: localServerModelKey(for: preset)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return model.isEmpty ? nil : model
    }

    static func customLocalServerURLString(in defaults: UserDefaults) -> String {
        (defaults.string(forKey: localServerCustomURLKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func localServerEndpoint(for preset: LocalOpenAIServerPreset, in defaults: UserDefaults) -> URL? {
        if let defaultEndpoint = preset.defaultEndpoint { return defaultEndpoint }
        guard case .success(let url) = LocalOpenAIServerCatalog.validateEndpoint(
            customLocalServerURLString(in: defaults))
        else { return nil }
        return url
    }
}

/// The engine choice sampled for one polish call.
struct DictationPolishSelection: Sendable {
    let engine: DictationPolishEngine
    let localServerPreset: LocalOpenAIServerPreset
    let localServerIsAccepted: Bool
    let localServerModel: String?
    let localServerEndpoint: URL?
    let foundationModelsCapability: FoundationModelsCapability

    @MainActor
    static func current(in defaults: UserDefaults) -> Self {
        let capability = FoundationModelsCapability.current()
        let preset = DictationPolishEngine.localServerPreset(in: defaults)
        return Self(
            engine: DictationPolishEngine.current(in: defaults, capability: capability),
            localServerPreset: preset,
            localServerIsAccepted: DictationPolishEngine.isAccepted(preset, in: defaults),
            localServerModel: DictationPolishEngine.localServerModel(for: preset, in: defaults),
            localServerEndpoint: DictationPolishEngine.localServerEndpoint(for: preset, in: defaults),
            foundationModelsCapability: capability)
    }
}

/// Reads the selected engine on every call and polishes only with it:
/// an engine that cannot run throws `DictationPolishUnavailable`, never falls through.
struct DictationPolishRouter: DictationTextPolishing {
    let selection: @MainActor @Sendable () -> DictationPolishSelection?
    let makeApple: @MainActor @Sendable () -> any DictationTextPolishing
    let makeLocalServer: @Sendable (
        _ preset: LocalOpenAIServerPreset, _ endpoint: URL, _ model: String
    ) -> any DictationTextPolishing

    func polish(_ text: String, recipe: String?, vocabulary: [String]) async throws -> String {
        try await polish(text, recipe: recipe, vocabulary: vocabulary, accentCorrections: [])
    }

    func polish(
        _ text: String,
        recipe: String?,
        vocabulary: [String],
        accentCorrections: [DictationReplacement]
    ) async throws -> String {
        guard let current = await selection() else {
            throw DictationPolishUnavailable(reason: L10n.text("Polish is unavailable right now."))
        }
        do {
            let polisher = try await resolve(current)
            // Cursor hints come from text the user did not dictate, so they never go to a server that may forward them.
            let contextTerms = DictationPolishEngine.keepsTextOnThisMac(
                current.engine, preset: current.localServerPreset) ? PolishDictation.contextTerms : []
            return try await PolishDictation.$contextTerms.withValue(contextTerms) {
                try await polisher.polish(
                    text, recipe: recipe, vocabulary: vocabulary, accentCorrections: accentCorrections)
            }
        } catch {
            throw Self.presented(error, for: current)
        }
    }

    private func resolve(_ current: DictationPolishSelection) async throws -> any DictationTextPolishing {
        switch current.engine {
        case .ollama:
            return try resolveLocalServer(current)
        case .appleOnDevice:
            switch current.foundationModelsCapability {
            case .unavailable(let reason):
                throw DictationPolishUnavailable(reason: L10n.format(
                    "Apple Intelligence is unavailable: %@.", reason))
            case .available:
                return await makeApple()
            }
        }
    }

    private func resolveLocalServer(_ current: DictationPolishSelection) throws -> any DictationTextPolishing {
        let isOllama = current.localServerPreset == .ollama
        guard current.localServerIsAccepted else {
            throw DictationPolishUnavailable(reason: L10n.text(
                "Choose a local server in Settings to polish dictations."))
        }
        guard let endpoint = current.localServerEndpoint else {
            throw DictationPolishUnavailable(reason: L10n.text(
                "Enter a valid local server URL in Settings to polish dictations."))
        }
        guard let model = current.localServerModel else {
            throw DictationPolishUnavailable(reason: isOllama
                ? L10n.text("Choose an Ollama model in Settings to polish dictations.")
                : L10n.text("Choose a local server model in Settings to polish dictations."))
        }
        guard DataEgressDestination(url: endpoint).scope == .localDevice else {
            throw DictationPolishUnavailable(reason: isOllama
                ? L10n.text("Polish only uses Ollama on this Mac.")
                : L10n.text("Polish only uses local servers on this Mac."))
        }
        guard !OllamaService.isRemoteModelName(model) else { throw Self.remoteModelRefusal(isOllama: isOllama) }
        return makeLocalServer(current.localServerPreset, endpoint, model)
    }

    private static func remoteModelRefusal(isOllama: Bool) -> DictationPolishUnavailable {
        DictationPolishUnavailable(reason: isOllama
            ? L10n.text("Polish only uses models on this Mac.")
            : L10n.text("This model runs outside this Mac."))
    }

    /// An unreachable engine or gateway refusal becomes a short reason; cancellation and
    /// generation failures pass through unchanged.
    static func presented(_ error: any Error, for selection: DictationPolishSelection) -> any Error {
        if error is DictationPolishUnavailable || error is CancellationError { return error }
        let isOllama = selection.localServerPreset == .ollama
        if let gatewayError = error as? DataEgressGatewayError {
            switch gatewayError {
            case .remoteModelRefused:
                return Self.remoteModelRefusal(isOllama: isOllama)
            case .modelNotInstalled(let model):
                return DictationPolishUnavailable(reason: isOllama
                    ? L10n.format("Ollama model “%@” is not installed.", model)
                    : L10n.format("Model “%@” is not available on the local server.", model))
            case .unreadableModelList:
                return DictationPolishUnavailable(reason: isOllama
                    ? L10n.text("Ollama's model list could not be read.")
                    : L10n.text("The local server's model list could not be read."))
            case .invalidMetadata, .nonHTTPResponse, .responseTooLarge:
                break
            }
        }
        if let url = error as? URLError, unreachableCodes.contains(url.code) {
            if isOllama {
                return DictationPolishUnavailable(reason: L10n.text(
                    "Ollama is not responding on localhost:11434. Install it and run “ollama serve”."))
            }
            let hostPort = formattedHostPort(for: selection.localServerEndpoint)
            if selection.localServerPreset == .custom {
                return DictationPolishUnavailable(reason: L10n.format(
                    "The local server is not responding on %@.", hostPort))
            }
            return DictationPolishUnavailable(reason: L10n.format(
                "%@ is not responding on %@.", selection.localServerPreset.localizedTitle, hostPort))
        }
        return error
    }

    private static func formattedHostPort(for url: URL?) -> String {
        guard let url, let host = url.host else { return "" }
        let displayHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        if let port = url.port { return "\(displayHost):\(port)" }
        return displayHost
    }

    private static let unreachableCodes: Set<URLError.Code> = [
        .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .notConnectedToInternet, .timedOut
    ]
}

extension DictationPolishRouter {
    /// Polishes with the engine selected in Settings at call time.
    @MainActor
    static func live(defaults: UserDefaults) -> Self {
        DictationPolishRouter(
            selection: { DictationPolishSelection.current(in: defaults) },
            makeApple: { FoundationModelDictationPolisher() },
            makeLocalServer: { preset, endpoint, model in
                Self.liveLocalServer(preset: preset, endpoint: endpoint, model: model)
            })
    }

    static func liveLocalServer(
        preset: LocalOpenAIServerPreset,
        endpoint: URL,
        model: String,
        gateway: any DataEgressGateway = URLSessionDataEgressGateway()
    ) -> any DictationTextPolishing {
        if preset == .ollama {
            return OpenAICompatibleDictationPolisher(
                endpoint: endpoint,
                model: model,
                apiKey: "ollama",
                gateway: gateway,
                supportsThinking: { await OllamaService.supportsThinking(model: $0) })
        }
        return OpenAICompatibleDictationPolisher(
            endpoint: endpoint,
            model: model,
            apiKey: "local",
            gateway: gateway,
            // These servers cannot say whether a model thinks, so every request asks it not to.
            supportsThinking: { _ in true })
    }
}

extension DictationFeature {
    /// Reads the engine chosen in Settings on every call.
    var dictationPolisher: any DictationTextPolishing { DictationPolishRouter.live(defaults: defaults) }
}
