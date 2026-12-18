import Foundation
import DictationKit
import LiveSpeech
import LocalModelStore
import Synchronization
import XCTest

@testable import DictationSession

@MainActor
final class LiveSpeechSelectionTests: XCTestCase {
    private static let sixteenGiB: UInt64 = 16 * 1_024 * 1_024 * 1_024

    func testAbsentOrCorruptPreferencesDefaultDictationToUltra() async throws {
        let suite = ScratchDefaults("live-speech-selection")
        defer { suite.remove() }
        let defaults = suite.defaults
        XCTAssertEqual(LiveSpeechSelection.dictation(defaults: defaults, physicalMemory: Self.sixteenGiB), .parakeetUltra)
        defaults.set("unknown-engine", forKey: LiveSpeechSelection.dictationKey)
        XCTAssertEqual(LiveSpeechSelection.dictation(defaults: defaults, physicalMemory: Self.sixteenGiB), .parakeetUltra)
        defaults.set(LiveSpeechSelection.parakeet.rawValue, forKey: LiveSpeechSelection.dictationKey)
        XCTAssertEqual(LiveSpeechSelection.dictation(defaults: defaults, physicalMemory: Self.sixteenGiB), .parakeet,
                       "an explicit Parakeet choice survives the new default")
    }

    func testAppleSpeechIsNeitherOfferedNorKeptBeforeMacOS26() throws {
        let suite = ScratchDefaults("live-speech-before-26")
        defer { suite.remove() }
        let defaults = suite.defaults
        defaults.set(LiveSpeechSelection.appleSpeech.rawValue, forKey: LiveSpeechSelection.dictationKey)

        XCTAssertEqual(
            LiveSpeechSelection.dictation(
                defaults: defaults, physicalMemory: Self.sixteenGiB, appleSpeechIsSupported: true), .appleSpeech)
        XCTAssertEqual(
            LiveSpeechSelection.dictation(
                defaults: defaults, physicalMemory: Self.sixteenGiB, appleSpeechIsSupported: false), .parakeetUltra)
        XCTAssertFalse(LiveSpeechSelection.selectable(appleSpeechIsSupported: false).contains(.appleSpeech))
        XCTAssertEqual(LiveSpeechSelection.selectable(appleSpeechIsSupported: true), LiveSpeechSelection.allCases)
    }

    func testDefaultEngineScalesWithPhysicalMemoryWhileKeepingSavedChoice() throws {
        let suite = ScratchDefaults("live-speech-memory")
        defer { suite.remove() }
        let defaults = suite.defaults
        let gib: UInt64 = 1_024 * 1_024 * 1_024

        XCTAssertEqual(LiveSpeechSelection.defaultEngine(physicalMemory: 8 * gib), .parakeet)
        XCTAssertEqual(LiveSpeechSelection.dictation(defaults: defaults, physicalMemory: 8 * gib), .parakeet)
        XCTAssertEqual(LiveSpeechSelection.defaultEngine(physicalMemory: 16 * gib), .parakeetUltra)
        XCTAssertEqual(LiveSpeechSelection.dictation(defaults: defaults, physicalMemory: 16 * gib), .parakeetUltra)

        defaults.set(LiveSpeechSelection.parakeetUltra.rawValue, forKey: LiveSpeechSelection.dictationKey)
        XCTAssertEqual(
            LiveSpeechSelection.dictation(defaults: defaults, physicalMemory: 8 * gib),
            .parakeetUltra,
            "an explicit Ultra choice is honored on 8 GB Macs")
    }

    /// Until Ultra is downloaded, its default reads v3 for readiness and for the load.
    func testTheDefaultUltraNeitherDownloadsNorBlocksDictation() async throws {
        let suite = ScratchDefaults("live-speech-ultra-default")
        defer { suite.remove() }
        let defaults = suite.defaults
        XCTAssertEqual(
            LiveSpeechPurpose.dictation.selectedEngine(in: defaults, physicalMemory: Self.sixteenGiB),
            .parakeetUltra)
        let installs = Mutex(0)
        let models = DictationModels(
            isVerified: { _ in true }, wasVerified: { _ in true }, remember: { _, _ in },
            install: { _, _ in installs.withLock { $0 += 1 } }, size: { _ in 100 }, collectUnused: {})
        let feature = try DictationFeature(
            usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: defaults,
            environment: .disposable(permissionsAreMissing: false, models: models))

        await feature.refreshReadiness()
        XCTAssertEqual(feature.modelState, .ready, "dictation keeps Parakeet until Ultra is downloaded")
        XCTAssertTrue(feature.readiness.modelIsReady.withLock { $0 })

        do {
            _ = try await feature.acquireLiveTranscriptionRuntime(for: .dictation)
            XCTFail("The scratch store holds no model, and a load never downloads one")
        } catch {
            XCTAssertTrue(error is DictationFeatureError)
        }
        XCTAssertEqual(installs.withLock { $0 }, 0, "a default is not consent to download 613 MB")
        let ultra = await feature.modelStore.verifiedInstallation(ModelCatalog.parakeetUltra)
        XCTAssertNil(ultra)
    }

    nonisolated func testALeaseThatFindsNoModelFallsBackFromUltraThenReportsMissing() async throws {
        let suite = ScratchDefaults("live-speech-lease")
        defer { suite.remove() }
        let defaults = suite.defaults
        let removed = LocalModelStore.LocalModelStoreError.notInstalled(missing: ["model"], corrupted: [])

        let loaded = try await DictationFeature.loadSpeechModel(
            defaults: defaults, physicalMemory: Self.sixteenGiB
        ) { checkpoint in
            if checkpoint == .ultra { throw removed }
            return checkpoint
        }
        XCTAssertEqual(loaded, .v3)

        do {
            _ = try await DictationFeature.loadSpeechModel(
                defaults: defaults, physicalMemory: Self.sixteenGiB
            ) { _ -> ParakeetCheckpoint in throw removed }
            XCTFail("No installed checkpoint must surface as modelMissing")
        } catch DictationFeatureError.modelMissing {}
    }

    func testSelectedAppleWithAutomaticLanguageNeverStartsAModelLoad() async throws {
        let suite = ScratchDefaults("live-speech-route")
        defer { suite.remove() }
        let defaults = suite.defaults
        defaults.set(LiveSpeechSelection.appleSpeech.rawValue, forKey: LiveSpeechSelection.dictationKey)
        defaults.set("auto", forKey: DictationController.languageKey)
        let feature = try DictationFeature(usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: defaults)

        do {
            _ = try await feature.acquireLiveTranscriptionRuntime(for: .dictation)
            XCTFail("Automatic language must not silently launch a fixed-locale engine")
        } catch SpeechAnalyzerLiveReadiness.languageRequired {
            // Rejected before consulting the Speech daemon, so no Parakeet load was tried either.
        } catch {
            XCTFail("Expected languageRequired, got \(type(of: error))")
        }
        XCTAssertFalse(feature.warmEngine.isHoldingModel)
    }
}
