import Foundation
import Observation
import Polish
import Synchronization

/// What Settings asks of Ollama, which a disposable launch and a test replace.
struct OllamaAccess: Sendable {
    typealias Pull = @Sendable (
        _ model: OllamaService.RecommendedModel,
        _ onProgress: @escaping @Sendable (OllamaService.PullProgress) async -> Void
    ) async throws -> Void

    var installation: @Sendable () -> OllamaService.InstallationState = {
        .installedNotRunning(app: URL(fileURLWithPath: "/Applications/Ollama.app"))
    }
    /// Nil when Ollama does not answer.
    var models: @Sendable () async -> [OllamaService.Model]? = { nil }
    var pull: Pull = { _, _ in }

    static let live = Self(
        installation: { OllamaService.installationState() },
        models: { try? await OllamaService.models() },
        pull: { try await OllamaService.pull($0, onProgress: $1) })

    /// A disposable launch never asks a real Ollama, so its tests see the same Mac everywhere.
    static func seeded(by arguments: [String]) -> Self {
        var access = Self()
        if arguments.contains("-seed-ollama-not-installed") { access.installation = { .notInstalled } }
        guard let seeded = seededModels(arguments) else { return access }
        let fails = arguments.contains("-seed-ollama-pull-fails")
        let isHeld = arguments.contains("-seed-ollama-pull-held")
        let pulled = Mutex<[OllamaService.Model]>([])
        access.models = { seeded + pulled.withLock { $0 } }
        access.pull = { model, onProgress in
            if fails { throw PolishProviderError.providerFailed("pull failed") }
            await onProgress(.init(status: "pulling", completedBytes: 50, totalBytes: 100))
            if isHeld { try await Task.sleep(for: .seconds(600)) }
            pulled.withLock { $0.append(.init(name: model.name, parameterSize: "", bytes: 0)) }
        }
        return access
    }

    private static func seededModels(_ arguments: [String]) -> [OllamaService.Model]? {
        if arguments.contains("-seed-ollama-empty") { return [] }
        if arguments.contains("-seed-ollama-embeddings-only") {
            return [
                .init(name: "embeddinggemma:latest", parameterSize: "308M", bytes: 621_000_000, isEmbeddingOnly: true)
            ]
        }
        let cloud = OllamaService.Model(name: "gemma4:cloud", parameterSize: "", bytes: 0, isRemote: true)
        if arguments.contains("-seed-ollama-cloud-only") { return [cloud] }
        let local = [
            OllamaService.Model(name: "llama3.2:3b", parameterSize: "3.2B", bytes: 2_019_393_189),
            OllamaService.Model(name: "qwen3:8b", parameterSize: "8.2B", bytes: 5_225_376_047)
        ]
        if arguments.contains("-seed-ollama-cloud-models") { return local + [cloud] }
        return arguments.contains("-seed-ollama-models") ? local : nil
    }
}

/// Ollama's models and the pull in flight. It outlives the Polish tab, because a pull takes minutes.
@MainActor
@Observable
final class OllamaModelLibrary {
    /// Nil before the first check or when Ollama does not answer.
    private(set) var models: [OllamaService.Model]?
    private(set) var hasChecked = false
    private(set) var isChecking = false
    private(set) var pullingModel: String?
    /// Nil until Ollama reports bytes, so the bar starts indeterminate.
    private(set) var pullFraction: Double?
    private(set) var failedPull: String?
    @ObservationIgnored private var pullTask: Task<Void, Never>?
    /// Only drops an older read of the list.
    @ObservationIgnored private var latestRead = 0

    func refresh(_ ollama: OllamaAccess) {
        guard !isChecking else { return }
        isChecking = true
        Task {
            await read(ollama)
            isChecking = false
        }
    }

    /// `installed` runs once the pull ends and the list holds the model.
    func pull(
        _ model: OllamaService.RecommendedModel, from ollama: OllamaAccess,
        installed: @escaping @MainActor () -> Void
    ) {
        guard pullingModel == nil else { return }
        pullingModel = model.name
        pullFraction = nil
        failedPull = nil
        pullTask = Task {
            do {
                try await ollama.pull(model) { await self.progressed($0) }
                await read(ollama)
                try Task.checkCancellation()
                installed()
            } catch {
                // Cancelling is not a failure, and Ollama may have finished just before it.
                if Task.isCancelled { refresh(ollama) } else { failedPull = model.name }
            }
            pullingModel = nil
        }
    }

    func cancelPull() {
        pullTask?.cancel()
    }

    /// Ollama can lose part of a layer and fetch it again, which must not move the bar back.
    private func progressed(_ progress: OllamaService.PullProgress) {
        guard let fraction = progress.fraction else { return }
        pullFraction = max(pullFraction ?? 0, fraction)
    }

    private func read(_ ollama: OllamaAccess) async {
        latestRead += 1
        let read = latestRead
        let listed = await ollama.models()
        guard read == latestRead, !Task.isCancelled else { return }
        models = listed
        hasChecked = true
        if let failedPull, let listed, OllamaService.model(named: failedPull, in: listed) != nil {
            self.failedPull = nil
        }
    }
}
