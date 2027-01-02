import Foundation
import Polish
import Synchronization
import Testing

@testable import DictationSession

/// Disposable features write the process-wide argument domain, so this suite runs serialized under its guard.
@Suite(.serialized, .exclusiveArgumentDomain)
@MainActor
struct OllamaModelLibraryTests {
    private static let model = OllamaService.RecommendedModel(name: "qwen3.5:4b", bytes: 100)

    private func makeFeature(_ ollama: OllamaAccess) throws -> (DictationFeature, ScratchDefaults) {
        let suite = ScratchDefaults("OllamaModelLibraryTests")
        do {
            var environment = DictationFeatureEnvironment.disposable(permissionsAreMissing: false)
            environment.ollama = ollama
            let feature = try DictationFeature(
                usesTemporaryStore: true, arguments: [], defaults: suite.defaults, environment: environment)
            return (feature, suite)
        } catch {
            suite.remove()
            throw error
        }
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }

    @Test
    func anInstalledModelIsListedAndSelected() async throws {
        let (feature, suite) = try makeFeature(.seeded(by: ["-seed-ollama-empty"]))
        defer { suite.remove() }

        feature.installOllamaModel(Self.model)
        #expect(feature.ollamaLibrary.pullingModel == "qwen3.5:4b")
        await waitUntil { feature.ollamaLibrary.pullingModel == nil }

        #expect(feature.ollamaLibrary.models?.map(\.name) == ["qwen3.5:4b"])
        #expect(feature.polishOllamaModelBinding.wrappedValue == "qwen3.5:4b")
        #expect(feature.ollamaLibrary.failedPull == nil)
    }

    @Test
    func aFailedInstallSaysSoAndSelectsNothing() async throws {
        let (feature, suite) = try makeFeature(.seeded(by: ["-seed-ollama-empty", "-seed-ollama-pull-fails"]))
        defer { suite.remove() }

        feature.installOllamaModel(Self.model)
        await waitUntil { feature.ollamaLibrary.failedPull == "qwen3.5:4b" }

        #expect(feature.ollamaLibrary.pullingModel == nil)
        #expect(feature.polishOllamaModelBinding.wrappedValue.isEmpty)
    }

    @Test
    func theBarNeverMovesBackAndAChoiceMadeDuringTheDownloadStays() async throws {
        let (release, finish) = AsyncStream.makeStream(of: Void.self)
        var ollama = OllamaAccess.seeded(by: ["-seed-ollama-models"])
        ollama.pull = { _, onProgress in
            await onProgress(.init(status: "pulling a", completedBytes: 90, totalBytes: 100))
            await onProgress(.init(status: "pulling b", completedBytes: 10, totalBytes: 100))
            await onProgress(.init(status: "verifying"))
            for await _ in release {}
        }
        let (feature, suite) = try makeFeature(ollama)
        defer { suite.remove() }

        feature.installOllamaModel(Self.model)
        await waitUntil { feature.ollamaLibrary.pullFraction != nil }
        feature.polishOllamaModelBinding.wrappedValue = "qwen3:8b"
        finish.finish()
        await waitUntil { feature.ollamaLibrary.pullingModel == nil }

        #expect(feature.ollamaLibrary.pullFraction == 0.9)
        #expect(feature.polishOllamaModelBinding.wrappedValue == "qwen3:8b")
    }

    @Test
    func aCancelledInstallIsNotAFailureAndFreesTheOthers() async throws {
        let (feature, suite) = try makeFeature(.seeded(by: ["-seed-ollama-empty", "-seed-ollama-pull-held"]))
        defer { suite.remove() }

        feature.installOllamaModel(Self.model)
        await waitUntil { feature.ollamaLibrary.pullFraction != nil }
        feature.ollamaLibrary.cancelPull()
        await waitUntil { feature.ollamaLibrary.pullingModel == nil }

        #expect(feature.ollamaLibrary.failedPull == nil)
        #expect(feature.polishOllamaModelBinding.wrappedValue.isEmpty)
        await waitUntil { feature.ollamaLibrary.models?.isEmpty == true }
    }

    @Test
    func aFailureGoesAwayOnceTheModelIsInstalledElsewhere() async throws {
        let outside = Mutex<[OllamaService.Model]>([])
        let name = Self.model.name
        var ollama = OllamaAccess.seeded(by: ["-seed-ollama-empty", "-seed-ollama-pull-fails"])
        ollama.models = { outside.withLock { $0 } }
        let (feature, suite) = try makeFeature(ollama)
        defer { suite.remove() }
        feature.installOllamaModel(Self.model)
        await waitUntil { feature.ollamaLibrary.failedPull != nil }

        feature.refreshOllamaModels()
        await waitUntil { !feature.ollamaLibrary.isChecking }
        #expect(feature.ollamaLibrary.failedPull == name)

        outside.withLock { $0 = [.init(name: name, parameterSize: "", bytes: 0)] }
        feature.refreshOllamaModels()
        await waitUntil { feature.ollamaLibrary.failedPull == nil }
    }

    @Test
    func aSavedModelThatIsNotOfferedSaysWhy() {
        let models: [OllamaService.Model] = [
            .init(name: "embeddinggemma:latest", parameterSize: "", bytes: 0, isEmbeddingOnly: true),
            .init(name: "alias:latest", parameterSize: "", bytes: 0, isRemote: true),
            .init(name: "mine:latest", parameterSize: "", bytes: 0, isRemote: true),
            .init(name: "llama3.2:latest", parameterSize: "", bytes: 0)
        ]
        func title(_ saved: String) -> String { DictationPolishSettings.title(ofSaved: saved, in: models) }
        #expect(title("embeddinggemma") == L10n.format("%@ (Embeddings Only)", "embeddinggemma"))
        #expect(title("alias:latest") == L10n.format("%@ (Cloud)", "alias:latest"))
        #expect(title("ALIAS") == L10n.format("%@ (Cloud)", "ALIAS"))
        #expect(title("registry.ollama.ai/library/alias") == L10n.format("%@ (Cloud)", "registry.ollama.ai/library/alias"))
        #expect(title("alias:local") == L10n.format("%@ (Cloud)", "alias:local"))
        #expect(title("mine:local") == L10n.format("%@ (Cloud)", "mine:local"))
        #expect(title("gone:4b") == L10n.format("%@ (Not Installed)", "gone:4b"))
        #expect(title("llama3.2") == "llama3.2")
        #expect(title("llama3.2:local") == "llama3.2:local")
    }
}
