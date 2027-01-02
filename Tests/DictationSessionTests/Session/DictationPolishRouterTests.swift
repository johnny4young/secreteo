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

    func testContextTermsReachOnlyEnginesThatKeepTextOnThisMac() async throws {
        func reply(_ engine: DictationPolishEngine, _ preset: LocalOpenAIServerPreset) async throws -> String {
            let router = makeRouter(selected: EngineSelectionBox(engine), localServerPreset: preset)
            return try await PolishDictation.$contextTerms.withValue(["Ospino"]) { try await router.polish("hola") }
        }

        let replies = [
            try await reply(.appleOnDevice, .ollama), try await reply(.appleOnDevice, .lmStudio),
            try await reply(.ollama, .ollama), try await reply(.ollama, .lmStudio),
            try await reply(.ollama, .llamaOrMLX), try await reply(.ollama, .custom)
        ]

        XCTAssertEqual(replies, [
            "apple|context=Ospino", "apple|context=Ospino", "ollama|context=Ospino", "ollama", "ollama", "ollama"
        ])
    }

    func testUnconfiguredOllamaNeverFallsThroughToAnotherEngine() async {
        let router = makeRouter(selected: EngineSelectionBox(.ollama), localServerModel: nil)

        await assertUnavailable(router, "Choose an Ollama model in Settings to polish dictations.")
    }

    func testNonLoopbackOllamaEndpointIsRefusedBeforeAnyRequest() async {
        let built = BuildCounter()
        let router = makeRouter(
            selected: EngineSelectionBox(.ollama),
            localServerEndpoint: URL(string: "http://192.168.1.20:11434/v1")!,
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

    func testACloudModelNameIsRefusedBeforeBuildingAPolisher() async {
        let built = BuildCounter()
        let router = makeRouter(
            selected: EngineSelectionBox(.ollama), localServerModel: "gemma4:cloud", built: built)

        await assertUnavailable(router, "Polish only uses models on this Mac.")
        XCTAssertEqual(built.count, 0)
    }

    func testGatewayRefusalsBecomeUnavailableReasons() async {
        let expected: [(any Error, String)] = [
            (DataEgressGatewayError.remoteModelRefused("qwen-local"), "Polish only uses models on this Mac."),
            (DataEgressGatewayError.modelNotInstalled("qwen-local"), "Ollama model “qwen-local” is not installed."),
            (DataEgressGatewayError.unreadableModelList, "Ollama's model list could not be read."),
            (URLError(.timedOut), "Ollama is not responding on localhost:11434. Install it and run “ollama serve”.")
        ]
        for (error, reason) in expected {
            await assertUnavailable(
                makeRouter(selected: EngineSelectionBox(.ollama), ollama: ThrowingPolisher(error: error)),
                reason)
        }
    }

    func testNonOllamaPresetErrorsAndValidationFailClosed() async {
        await assertUnavailable(
            makeRouter(
                selected: EngineSelectionBox(.ollama),
                localServerPreset: .custom,
                localServerModel: "qwen",
                localServerEndpoint: nil),
            "Enter a valid local server URL in Settings to polish dictations.")
        await assertUnavailable(
            makeRouter(
                selected: EngineSelectionBox(.ollama),
                localServerPreset: .lmStudio,
                localServerModel: nil,
                localServerEndpoint: LocalOpenAIServerPreset.lmStudio.defaultEndpoint),
            "Choose a local server model in Settings to polish dictations.")
        await assertUnavailable(
            makeRouter(
                selected: EngineSelectionBox(.ollama),
                localServerPreset: .llamaOrMLX,
                localServerModel: "qwen",
                localServerEndpoint: URL(string: "http://192.168.1.20:8080/v1")!),
            "Polish only uses local servers on this Mac.")

        let lmExpected: [(any Error, String)] = [
            (DataEgressGatewayError.modelNotInstalled("qwen"), "Model “qwen” is not available on the local server."),
            (DataEgressGatewayError.unreadableModelList, "The local server's model list could not be read."),
            (URLError(.cannotConnectToHost), "LM Studio is not responding on 127.0.0.1:1234.")
        ]
        for (error, reason) in lmExpected {
            await assertUnavailable(
                makeRouter(
                    selected: EngineSelectionBox(.ollama),
                    localServerPreset: .lmStudio,
                    localServerEndpoint: LocalOpenAIServerPreset.lmStudio.defaultEndpoint,
                    ollama: ThrowingPolisher(error: error)),
                reason)
        }

        await assertUnavailable(
            makeRouter(
                selected: EngineSelectionBox(.ollama),
                localServerPreset: .custom,
                localServerEndpoint: URL(string: "http://[::1]:9000/v1"),
                ollama: ThrowingPolisher(error: URLError(.cannotConnectToHost))),
            "The local server is not responding on [::1]:9000.")
    }

    func testOtherLocalServersAreAskedToSkipReasoning() async throws {
        for preset in [LocalOpenAIServerPreset.lmStudio, .llamaOrMLX, .custom] {
            let gateway = BodyCapturingGateway()
            let polisher = DictationPolishRouter.liveLocalServer(
                preset: preset, endpoint: try XCTUnwrap(URL(string: "http://127.0.0.1:9000/v1")), model: "qwen",
                gateway: gateway)

            _ = try await polisher.polish("eh hello", recipe: nil, vocabulary: [])

            let sent = await gateway.bodies
            XCTAssertEqual(sent.map { $0.contains(#""reasoning_effort":"none""#) }, [true], preset.rawValue)
        }
    }

    func testAStoredServerGetsNothingUntilItIsAcceptedAndTheAcceptanceSurvivesARelaunch() async throws {
        for preset in [LocalOpenAIServerPreset.lmStudio, .llamaOrMLX, .custom] {
            let suite = ScratchDefaults("polish-acceptance")
            defer { suite.remove() }
            suite.defaults.set("ollama", forKey: DictationPolishEngine.defaultsKey)
            suite.defaults.set(preset.rawValue, forKey: DictationPolishEngine.localServerPresetKey)
            suite.defaults.set("qwen", forKey: DictationPolishEngine.localServerModelKey(for: preset))
            suite.defaults.set("http://127.0.0.1:9000/v1", forKey: DictationPolishEngine.localServerCustomURLKey)
            let gateway = BodyCapturingGateway()

            await assertUnavailable(
                storedRouter(suite, gateway), "Choose a local server in Settings to polish dictations.")
            let refused = await gateway.bodies
            XCTAssertEqual(refused, [], preset.rawValue)

            await MainActor.run {
                DictationFeature.store(
                    DictationPolishEngine.acceptance(of: preset), in: suite.defaults, temporary: false)
            }
            let polished = try await storedRouter(suite, gateway).polish("hola qué tal")
            XCTAssertEqual(polished, "Hello.", preset.rawValue)
            let sent = await gateway.bodies
            XCTAssertEqual(sent.count, 1, preset.rawValue)
        }
    }

    private func storedRouter(_ suite: ScratchDefaults, _ gateway: BodyCapturingGateway) -> DictationPolishRouter {
        DictationPolishRouter(
            selection: { DictationPolishSelection.current(in: suite.reopened()) },
            makeApple: { FixedPolisher(text: "apple") },
            makeLocalServer: { preset, endpoint, model in
                DictationPolishRouter.liveLocalServer(
                    preset: preset, endpoint: endpoint, model: model, gateway: gateway)
            })
    }

    func testLegacyOllamaPrefsMigrateAndPerPresetModelsStayIsolated() {
        let suite = ScratchDefaults("polish-presets")
        defer { suite.remove() }
        let defaults = suite.defaults
        defaults.set("ollama", forKey: DictationPolishEngine.defaultsKey)
        defaults.set("qwen3:8b", forKey: DictationPolishEngine.ollamaModelKey)

        XCTAssertEqual(DictationPolishEngine.localServerPreset(in: defaults), .ollama)
        XCTAssertEqual(DictationPolishEngine.localServerModel(for: .ollama, in: defaults), "qwen3:8b")

        defaults.set(LocalOpenAIServerPreset.lmStudio.rawValue, forKey: DictationPolishEngine.localServerPresetKey)
        defaults.set(
            "lm-qwen", forKey: DictationPolishEngine.localServerModelKey(for: .lmStudio))
        XCTAssertEqual(DictationPolishEngine.localServerModel(for: .lmStudio, in: defaults), "lm-qwen")
        XCTAssertEqual(DictationPolishEngine.localServerModel(for: .ollama, in: defaults), "qwen3:8b")

        defaults.set(LocalOpenAIServerPreset.custom.rawValue, forKey: DictationPolishEngine.localServerPresetKey)
        defaults.set("https://api.example.com/v1", forKey: DictationPolishEngine.localServerCustomURLKey)
        XCTAssertNil(DictationPolishEngine.localServerEndpoint(for: .custom, in: defaults))
        defaults.set("http://127.0.0.1:9000/custom/v1", forKey: DictationPolishEngine.localServerCustomURLKey)
        XCTAssertEqual(
            DictationPolishEngine.localServerEndpoint(for: .custom, in: defaults)?.absoluteString,
            "http://127.0.0.1:9000/custom/v1")
    }

    func testMissingServicesAreUnavailable() async {
        let router = DictationPolishRouter(
            selection: { nil },
            makeApple: { FixedPolisher(text: "apple") },
            makeLocalServer: { _, _, _ in FixedPolisher(text: "ollama") })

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
        XCTAssertNil(DictationPolishEngine.localServerModel(for: .ollama, in: defaults))
    }

    func testMacOSVersionUnavailabilityReasonLocalizesAndDefaultsToOllama() async throws {
        let reason = FoundationModelsCapability.localized(FoundationModelsAvailability.macOSVersionRequiredReason)
        XCTAssertFalse(reason.isEmpty)

        let suite = ScratchDefaults("polish-macos15")
        defer { suite.remove() }
        let capability = FoundationModelsCapability.unavailable(reason)
        XCTAssertFalse(capability.canOpenSystemSettings)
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

    func testAppleIntelligenceSettingsActionMatchesUnavailabilityReason() {
        func offersSettings(_ reason: String) -> Bool {
            FoundationModelsCapability.unavailable(FoundationModelsCapability.localized(reason)).canOpenSystemSettings
        }
        XCTAssertTrue(offersSettings(FoundationModelsAvailability.appleIntelligenceDisabledReason))
        XCTAssertTrue(offersSettings(FoundationModelsAvailability.modelNotReadyReason))
        XCTAssertFalse(offersSettings(FoundationModelsAvailability.deviceNotEligibleReason))
        XCTAssertFalse(FoundationModelsCapability.available.canOpenSystemSettings)
    }

    private func makeRouter(
        selected: EngineSelectionBox,
        localServerPreset: LocalOpenAIServerPreset = .ollama,
        localServerModel: String? = "qwen-local",
        localServerEndpoint: URL? = OllamaService.openAIEndpoint,
        capability: FoundationModelsCapability = .available,
        ollama: any DictationTextPolishing = FixedPolisher(text: "ollama"),
        built: BuildCounter = BuildCounter()
    ) -> DictationPolishRouter {
        DictationPolishRouter(
            selection: {
                DictationPolishSelection(
                    engine: selected.engine,
                    localServerPreset: localServerPreset,
                    localServerIsAccepted: true,
                    localServerModel: localServerModel,
                    localServerEndpoint: localServerEndpoint,
                    foundationModelsCapability: capability)
            },
            makeApple: { FixedPolisher(text: "apple") },
            makeLocalServer: { preset, endpoint, model in
                built.increment()
                XCTAssertEqual(preset, localServerPreset)
                XCTAssertEqual(endpoint, localServerEndpoint)
                XCTAssertEqual(model, localServerModel)
                return ollama
            })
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
        if !PolishDictation.contextTerms.isEmpty {
            parts.append("context=" + PolishDictation.contextTerms.joined(separator: ","))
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

private actor BodyCapturingGateway: DataEgressGateway {
    private(set) var bodies: [String] = []

    func perform(_ networkRequest: URLRequest, metadata: DataEgressRequest) async throws -> DataEgressResponse {
        bodies.append(String(decoding: networkRequest.httpBody ?? Data(), as: UTF8.self))
        return DataEgressResponse(data: Data(#"{"choices":[{"message":{"content":"Hello."}}]}"#.utf8), statusCode: 200)
    }
}
