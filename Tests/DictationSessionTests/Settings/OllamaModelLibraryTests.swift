import Foundation
import Polish
import Testing

@testable import DictationSession

/// Disposable features write the process-wide argument domain, so this suite runs serialized under its guard.
@Suite(.serialized, .exclusiveArgumentDomain)
@MainActor
struct OllamaModelLibraryTests {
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

        feature.installOllamaModel("qwen3.5:4b")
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

        feature.installOllamaModel("qwen3.5:4b")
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

        feature.installOllamaModel("qwen3.5:4b")
        await waitUntil { feature.ollamaLibrary.pullFraction != nil }
        feature.polishOllamaModelBinding.wrappedValue = "qwen3:8b"
        finish.finish()
        await waitUntil { feature.ollamaLibrary.pullingModel == nil }

        #expect(feature.ollamaLibrary.pullFraction == 0.9)
        #expect(feature.polishOllamaModelBinding.wrappedValue == "qwen3:8b")
    }
}
