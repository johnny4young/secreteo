import DictationKit
import Foundation
import Polish
@testable import DictationSession
import XCTest

final class DictationPolishRouterTests: XCTestCase {
    func testSelectedEngineIsReadOnEveryCall() async throws {
        let selected = EngineSelectionBox(.ollama)
        let router = makeRouter(selected: selected)

        let first = try await router.polish("hola")
        selected.engine = .appleOnDevice
        let second = try await router.polish("hola")

        XCTAssertEqual([first, second], ["ollama", "apple"])
    }

    func testTheRecipeReachesTheSelectedEngine() async throws {
        let router = makeRouter(selected: EngineSelectionBox(.ollama))

        let polished = try await router.polish("hola", recipe: "Make it formal.")

        XCTAssertEqual(polished, "ollama|Make it formal.")
    }

    func testAccentCorrectionsReachTheSelectedEngine() async throws {
        let router = makeRouter(selected: EngineSelectionBox(.ollama))
        let corrections = [DictationReplacement(trigger: "no JS", replacement: "Node.js")]

        let polished = try await router.polish("hola", recipe: nil, vocabulary: [], accentCorrections: corrections)

        XCTAssertEqual(polished, "ollama|accent=no JS->Node.js")
    }

    func testUnconfiguredOllamaNeverFallsThroughToAnotherEngine() async {
        let router = makeRouter(selected: EngineSelectionBox(.ollama), ollamaModel: nil)

        await assertUnavailable(router, "Choose an Ollama model in Settings to polish dictations.")
    }

    func testNonLoopbackOllamaEndpointIsRefusedBeforeAnyRequest() async {
        let built = BuildCounter()
        let router = makeRouter(
            selected: EngineSelectionBox(.ollama),
            ollamaEndpoint: URL(string: "http://192.168.1.20:11434/v1")!,
            built: built)

        await assertUnavailable(router, "Polish only uses Ollama on this Mac.")
        XCTAssertEqual(built.count, 0)
    }

    func testUnreachableOllamaBecomesUnavailable() async {
        let router = makeRouter(
            selected: EngineSelectionBox(.ollama),
            ollama: ThrowingPolisher(error: URLError(.cannotConnectToHost)))

        await assertUnavailable(
            router, "Ollama is not responding on localhost:11434. Install it and run “ollama serve”.")
    }

    func testAppleCapabilityGapsStayExplicit() async {
        await assertUnavailable(
            makeRouter(selected: EngineSelectionBox(.appleOnDevice), capability: .unavailable("it is off")),
            "Apple Intelligence is unavailable: it is off.")
    }

    func testRecommendedOllamaModelScalesWithPhysicalMemory() {
        let gib: UInt64 = 1_024 * 1_024 * 1_024
        XCTAssertEqual(DictationPolishSettings.recommendedOllamaModel(physicalMemory: 8 * gib), "qwen3:1.7b")
        XCTAssertEqual(DictationPolishSettings.recommendedOllamaModel(physicalMemory: 16 * gib), "qwen3:4b")
        XCTAssertEqual(DictationPolishSettings.recommendedOllamaModel(physicalMemory: 36 * gib), "qwen3:4b")
    }

    func testCancellationAndGenerationFailuresPassThrough() async {
        let cancelled = makeRouter(
            selected: EngineSelectionBox(.ollama), ollama: ThrowingPolisher(error: CancellationError()))
        do {
            _ = try await cancelled.polish("hola")
            XCTFail("cancellation must surface")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }

        let failed = makeRouter(
            selected: EngineSelectionBox(.ollama),
            ollama: ThrowingPolisher(error: PolishProviderError.providerFailed("HTTP 500")))
        do {
            _ = try await failed.polish("hola")
            XCTFail("a generation failure must surface")
        } catch {
            XCTAssertFalse(error is DictationPolishUnavailable)
        }
    }

    func testSavedCloudModelNameIsRefusedWithoutNetworkOrBuildingPolisher() async {
        for model in ["gemma4:cloud", "deepseek-v3.1:671b-cloud"] {
            let built = BuildCounter()
            let fetched = BuildCounter()
            let router = makeRouter(
                selected: EngineSelectionBox(.ollama),
                ollamaModel: model,
                built: built,
                fetchOllamaModels: { _ in
                    fetched.increment()
                    return .models([])
                })

            await assertUnavailable(router, "Polish only uses models on this Mac.")
            XCTAssertEqual(built.count, 0)
            XCTAssertEqual(fetched.count, 0)
        }
    }

    func testRenamedRemoteModelInTagsIsRefusedWithoutBuildingPolisher() async {
        let built = BuildCounter()
        let router = makeRouter(
            selected: EngineSelectionBox(.ollama),
            ollamaModel: "my-alias",
            built: built,
            fetchOllamaModels: { _ in
                .models([
                    OllamaService.Model(name: "my-alias:latest", parameterSize: "", bytes: 0, isRemote: true)
                ])
            })

        await assertUnavailable(router, "Polish only uses models on this Mac.")
        XCTAssertEqual(built.count, 0)
    }

    func testUnreachableInvalidEmptyOrUnlistedTagsFailClosed() async {
        let cases: [(OllamaService.ModelsResult, String)] = [
            (.unreachable, "Ollama is not responding on localhost:11434. Install it and run “ollama serve”."),
            (.invalidResponse, "Ollama's model list could not be read."),
            (.models([]), "Ollama model “qwen-local” is not installed."),
            (
                .models([OllamaService.Model(name: "other-local:latest", parameterSize: "4B", bytes: 1)]),
                "Ollama model “qwen-local” is not installed."
            )
        ]

        for (result, expectedReason) in cases {
            let built = BuildCounter()
            let router = makeRouter(
                selected: EngineSelectionBox(.ollama),
                ollamaModel: "qwen-local",
                built: built,
                fetchOllamaModels: { _ in result })

            await assertUnavailable(router, expectedReason)
            XCTAssertEqual(built.count, 0)
        }
    }

    func testCancelledTagFetchPropagatesCancellationError() async {
        let built = BuildCounter()
        let router = makeRouter(
            selected: EngineSelectionBox(.ollama),
            ollamaModel: "qwen-local",
            built: built,
            fetchOllamaModels: { _ in
                try? await Task.sleep(for: .seconds(10))
                return .unreachable
            })

        let task = Task { try await router.polish("hola") }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("cancellation must propagate")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertEqual(built.count, 0)
    }

    func testLocalModelStillPolishesNormally() async throws {
        let built = BuildCounter()
        let router = makeRouter(
            selected: EngineSelectionBox(.ollama),
            ollamaModel: "qwen-local",
            built: built,
            fetchOllamaModels: { _ in
                .models([
                    OllamaService.Model(name: "qwen-local:latest", parameterSize: "8B", bytes: 1, isRemote: false)
                ])
            })

        let polished = try await router.polish("hola")
        XCTAssertEqual(polished, "ollama")
        XCTAssertEqual(built.count, 1)
    }

    func testMissingServicesAreUnavailable() async {
        let router = DictationPolishRouter(
            selection: { nil },
            makeApple: { FixedPolisher(text: "apple") },
            makeOllama: { _, _ in FixedPolisher(text: "ollama") },
            fetchOllamaModels: { _ in .models([]) })

        await assertUnavailable(router, "Polish is unavailable right now.")
    }

    @MainActor
    func testTheDefaultEngineIsOneThatCanRunHere() {
        let suite = ScratchDefaults("polish-engine")
        defer { suite.remove() }
        let defaults = suite.defaults
        XCTAssertEqual(DictationPolishEngine.current(in: defaults, capability: .available), .appleOnDevice)
        XCTAssertEqual(DictationPolishEngine.current(in: defaults, capability: .unavailable("off")), .ollama)
        defaults.set("mlx", forKey: DictationPolishEngine.defaultsKey)
        XCTAssertEqual(DictationPolishEngine.current(in: defaults, capability: .available), .appleOnDevice)
        defaults.set("ollama", forKey: DictationPolishEngine.defaultsKey)
        defaults.set("  ", forKey: DictationPolishEngine.ollamaModelKey)
        XCTAssertEqual(DictationPolishEngine.current(in: defaults, capability: .available), .ollama)
        XCTAssertNil(DictationPolishEngine.ollamaModel(in: defaults))
    }

    func testMacOSVersionUnavailabilityReasonLocalizesAndDefaultsToOllama() async throws {
        let reason = FoundationModelsCapability.localized(FoundationModelsAvailability.macOSVersionRequiredReason)
        XCTAssertFalse(reason.isEmpty)

        let suite = ScratchDefaults("polish-macos15")
        defer { suite.remove() }
        let capability = FoundationModelsCapability.unavailable(reason)
        XCTAssertEqual(DictationPolishEngine.current(in: suite.defaults, capability: capability), .ollama)

        let box = EngineSelectionBox(.appleOnDevice)
        let router = makeRouter(selected: box, capability: capability)
        await assertUnavailable(router, L10n.format("Apple Intelligence is unavailable: %@.", reason))

        let polisher = FoundationModelDictationPolisher { FoundationModelsAvailability.macOSVersionRequiredReason }
        do {
            _ = try await polisher.polish("hola qué tal", recipe: nil, vocabulary: [])
            XCTFail("expected unavailable")
        } catch let error as DictationPolishUnavailable {
            XCTAssertEqual(error.reason, FoundationModelsAvailability.macOSVersionRequiredReason)
        }
    }

    private func makeRouter(
        selected: EngineSelectionBox,
        ollamaModel: String? = "qwen-local",
        ollamaEndpoint: URL = OllamaService.openAIEndpoint,
        capability: FoundationModelsCapability = .available,
        ollama: any DictationTextPolishing = FixedPolisher(text: "ollama"),
        built: BuildCounter = BuildCounter(),
        fetchOllamaModels: (@Sendable (_ endpoint: URL) async -> OllamaService.ModelsResult)? = nil
    ) -> DictationPolishRouter {
        let defaultModels: [OllamaService.Model] = [
            OllamaService.Model(name: "qwen-local", parameterSize: "4B", bytes: 1, isRemote: false)
        ]
        return DictationPolishRouter(
            selection: {
                DictationPolishSelection(
                    engine: selected.engine,
                    ollamaModel: ollamaModel,
                    ollamaEndpoint: ollamaEndpoint,
                    foundationModelsCapability: capability)
            },
            makeApple: { FixedPolisher(text: "apple") },
            makeOllama: { endpoint, model in
                built.increment()
                XCTAssertEqual(endpoint, ollamaEndpoint)
                XCTAssertEqual(model, ollamaModel)
                return ollama
            },
            fetchOllamaModels: fetchOllamaModels ?? { _ in .models(defaultModels) })
    }

    private func assertUnavailable(
        _ router: DictationPolishRouter,
        _ reason: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            _ = try await router.polish("hola qué tal")
            XCTFail("expected unavailable", file: file, line: line)
        } catch {
            XCTAssertEqual(
                error as? DictationPolishUnavailable,
                DictationPolishUnavailable(reason: reason),
                file: file,
                line: line)
        }
    }
}

private final class EngineSelectionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: DictationPolishEngine

    init(_ engine: DictationPolishEngine) { value = engine }

    var engine: DictationPolishEngine {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

private final class BuildCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    var count: Int { lock.withLock { value } }
    func increment() { lock.withLock { value += 1 } }
}

private struct FixedPolisher: DictationTextPolishing {
    let text: String
    func polish(_: String, recipe: String?, vocabulary _: [String]) async throws -> String {
        recipe.map { text + "|" + $0 } ?? text
    }

    func polish(
        _: String, recipe: String?, vocabulary _: [String], accentCorrections: [DictationReplacement]
    ) async throws -> String {
        var parts = [text]
        if let recipe { parts.append(recipe) }
        if !accentCorrections.isEmpty {
            let summary = accentCorrections.map { "\($0.trigger)->\($0.replacement)" }.joined(separator: ",")
            parts.append("accent=" + summary)
        }
        return parts.joined(separator: "|")
    }
}

private struct ThrowingPolisher: DictationTextPolishing {
    let error: any Error
    func polish(_: String, recipe: String?, vocabulary _: [String]) async throws -> String { throw error }
}

@MainActor
final class SelectionRewritePolishTests: XCTestCase {
    func testSelectionRewriteSendsVocabularyAndAccentCorrections() async {
        let polisher = RecordingPolisher()
        let corrections = [DictationReplacement(trigger: "no JS", replacement: "Node.js")]
        let polish = DictationFeature.selectionRewritePolish(
            polisher: polisher, replacements: { corrections }, vocabulary: { ["Secreteo"] })

        _ = await polish("we ship Secreteo with Node.js today", ["Node.js"], nil)

        let seen = await polisher.seen
        XCTAssertEqual(seen?.corrections, corrections)
        XCTAssertEqual(seen?.vocabulary, ["Secreteo"])
    }
}

private actor RecordingPolisher: DictationTextPolishing {
    private(set) var seen: (corrections: [DictationReplacement], vocabulary: [String])?

    func polish(_ text: String, recipe _: String?, vocabulary _: [String]) async throws -> String { text }

    func polish(
        _ text: String, recipe _: String?, vocabulary: [String], accentCorrections: [DictationReplacement]
    ) async throws -> String {
        seen = (accentCorrections, vocabulary)
        return text
    }
}
