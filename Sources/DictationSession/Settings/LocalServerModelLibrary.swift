import Foundation
import Observation
import Polish

/// What Settings asks of non-Ollama local OpenAI-compatible servers, replaced in disposable launches and tests.
struct LocalServerModelsAccess: Sendable {
    typealias Loader = @Sendable (
        _ preset: LocalOpenAIServerPreset,
        _ endpoint: URL
    ) async -> [OllamaService.Model]?

    var models: Loader = { _, _ in nil }

    static let live = Self(models: { preset, endpoint in
        try? await LocalOpenAIServerCatalog.models(for: preset, endpoint: endpoint)
    })

    /// A disposable launch never touches loopback sockets, so UI tests stay deterministic on every machine.
    static func seeded(by arguments: [String]) -> Self {
        if arguments.contains("-seed-local-server-checking") {
            return Self(models: { _, _ in
                try? await Task.sleep(for: .seconds(600))
                return nil
            })
        }
        if arguments.contains("-seed-local-server-empty") {
            return Self(models: { _, _ in [] })
        }
        if arguments.contains("-seed-local-server-embeddings-only") {
            return Self(models: { _, _ in
                [.init(name: "text-embedding-nomic", parameterSize: "", bytes: 0, isEmbeddingOnly: true)]
            })
        }
        let cloud = OllamaService.Model(name: "gemma4:cloud", parameterSize: "", bytes: 0, isRemote: true)
        if arguments.contains("-seed-local-server-cloud-only") {
            return Self(models: { _, _ in [cloud] })
        }
        let local = [
            OllamaService.Model(name: "qwen2.5-7b-instruct", parameterSize: "", bytes: 0),
            OllamaService.Model(name: "llama-3.2-3b-instruct", parameterSize: "", bytes: 0)
        ]
        if arguments.contains("-seed-local-server-cloud-models") {
            return Self(models: { _, _ in local + [cloud] })
        }
        if arguments.contains("-seed-local-server-models") {
            return Self(models: { _, _ in local })
        }
        return Self()
    }
}

/// Models discovered for the active non-Ollama endpoint. Switching endpoints cancels any in-flight probe.
@MainActor
@Observable
final class LocalServerModelLibrary {
    private(set) var models: [OllamaService.Model]?
    private(set) var hasChecked = false
    private(set) var isChecking = false
    @ObservationIgnored private var activePreset: LocalOpenAIServerPreset?
    @ObservationIgnored private var activeEndpoint: URL?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var latestRead = 0

    func cancel() {
        refreshTask?.cancel()
        refreshTask = nil
        latestRead += 1
        isChecking = false
    }

    func refresh(
        preset: LocalOpenAIServerPreset,
        endpoint: URL?,
        using access: LocalServerModelsAccess
    ) {
        if preset != activePreset || endpoint != activeEndpoint {
            refreshTask?.cancel()
            refreshTask = nil
            activePreset = preset
            activeEndpoint = endpoint
            models = nil
            hasChecked = false
            isChecking = false
        }
        guard let endpoint else {
            latestRead += 1
            return
        }
        refreshTask?.cancel()
        latestRead += 1
        let read = latestRead
        isChecking = true
        refreshTask = Task {
            let listed = await access.models(preset, endpoint)
            guard read == latestRead, !Task.isCancelled, activePreset == preset, activeEndpoint == endpoint else {
                return
            }
            models = listed
            hasChecked = true
            isChecking = false
            refreshTask = nil
        }
    }
}
