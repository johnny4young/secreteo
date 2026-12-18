import AppKit
import DictationKit
import Foundation
import LiveSpeech
import Synchronization
import Testing
@testable import DictationSession

/// Switching the engine writes the process-wide argument domain, so this runs with the suites that guard it.
@Suite(.serialized, .exclusiveArgumentDomain)
@MainActor
struct Band5ReadinessAndRecoveryTests {
    private enum StubError: Error { case failed }

    @Test
    func appleSpeechNeedsDownloadNamesMissingLanguage() {
        #expect(LiveSpeechFailureMessage.dictation(SpeechAnalyzerLiveReadiness.needsDownload("en-US"))
            == "Prepare the English Apple Speech asset in Dictation settings first.")
        #expect(LiveSpeechFailureMessage.dictation(SpeechAnalyzerLiveReadiness.needsDownload("es-ES"))
            == "Prepare the Spanish Apple Speech asset in Dictation settings first.")
        #expect(LiveSpeechFailureMessage.dictation(SpeechAnalyzerLiveReadiness.needsDownload("fr-FR"))
            == "Prepare the Apple Speech language asset in Dictation settings first.")
    }

    @Test
    func appleSpeechAssetPreparationCoversGlobalAndProfileLanguages() async throws {
        let suite = ScratchDefaults("Band5AppleSpeechAssets")
        defer { suite.remove() }
        let defaults = suite.defaults

        defaults.set("en", forKey: DictationController.languageKey)
        let model = DictationTextSettingsModel(defaults: defaults, temporary: false)
        model.setProfile(bundleIdentifier: "net.whatsapp.WhatsApp", mode: .clean)
        model.setProfile(bundleIdentifier: "net.whatsapp.WhatsApp", language: .spanish)
        model.setProfile(bundleIdentifier: "com.tinyspeck.slackmacgap", mode: .clean)
        model.setProfile(bundleIdentifier: "com.tinyspeck.slackmacgap", language: .automatic)

        #expect(AppleSpeechAssetPreparation.requiredLanguages(in: defaults) == ["en", "es"])

        let prep = AppleSpeechAssetPreparation()
        let assets = AppleSpeechAssets.missing(["es"])
        await prep.refresh(defaults: defaults, assets: assets)
        #expect(prep.missingLanguages == ["es"])
        #expect(prep.failedLanguage == nil)

        prep.prepare("es", defaults: defaults, assets: assets)
        for _ in 0..<100 where prep.preparingLanguage != nil || !prep.missingLanguages.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(prep.missingLanguages.isEmpty)
        #expect(prep.failedLanguage == nil)

        let failing = AppleSpeechAssets(
            readiness: { language, _ in .needsDownload(language) },
            install: { _, _ in throw StubError.failed })
        await prep.refresh(defaults: defaults, assets: failing)
        #expect(prep.missingLanguages == ["en", "es"])
        prep.prepare("en", defaults: defaults, assets: failing)
        for _ in 0..<100 where prep.failedLanguage == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(prep.failedLanguage == "en")
        #expect(prep.missingLanguages.contains("en"))

        // Silent no-op install where readiness still reports needsDownload marks failure.
        let silentNoOp = AppleSpeechAssets(readiness: { language, _ in .needsDownload(language) }, install: { _, _ in })
        prep.clear()
        await prep.refresh(defaults: defaults, assets: silentNoOp)
        prep.prepare("es", defaults: defaults, assets: silentNoOp)
        for _ in 0..<100 where prep.preparingLanguage != nil || prep.failedLanguage == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(prep.failedLanguage == "es")

        // Removing a profile while its install fails must not resurrect a stale error or button.
        model.removeProfile(bundleIdentifier: "net.whatsapp.WhatsApp")
        prep.clear()
        prep.prepare("es", defaults: defaults, assets: failing)
        for _ in 0..<100 where prep.preparingLanguage != nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(prep.failedLanguage == nil)
        #expect(!prep.missingLanguages.contains("es"))
    }

    @Test
    func appleSpeechUnavailableReportsAndClears() async throws {
        let suite = ScratchDefaults("Band5AppleSpeechUnavailable")
        defer { suite.remove() }
        let defaults = suite.defaults
        defaults.set("en", forKey: DictationController.languageKey)
        let prep = AppleSpeechAssetPreparation()

        await prep.refresh(defaults: defaults, assets: .unavailable)
        #expect(prep.isUnavailable)
        #expect(prep.missingLanguages.isEmpty)

        prep.clear()
        #expect(!prep.isUnavailable)

        await prep.refresh(defaults: defaults, assets: .ready)
        #expect(!prep.isUnavailable)
    }

    @Test
    func theVocabularyModelIsOfferedOnlyOnceAskedForAndItsFailureShows() async throws {
        let suite = ScratchDefaults("Band5VocabularyModel")
        defer { suite.remove() }
        let defaults = suite.defaults
        defaults.set("en", forKey: DictationController.languageKey)
        let prep = AppleSpeechAssetPreparation()
        let assets = AppleSpeechAssets.missing(["en"], onlyVocabulary: true)

        await prep.refresh(defaults: defaults, assets: assets)
        #expect(prep.missingLanguages.isEmpty, "Apple Speech itself is ready")

        defaults.set(true, forKey: LiveSpeechSelection.appleVocabularyKey)
        await prep.refresh(defaults: defaults, assets: assets)
        #expect(prep.missingLanguages == ["en"])

        let asked = Mutex<[Bool]>([])
        let failing = AppleSpeechAssets(readiness: assets.readiness, install: { _, includesVocabulary in
            asked.withLock { $0.append(includesVocabulary) }
            throw StubError.failed
        })
        prep.prepare("en", defaults: defaults, assets: failing)
        #expect(await TestPolling.until { prep.preparingLanguage == nil })
        #expect(asked.withLock { $0 } == [true])
        #expect(prep.failedLanguage == "en")

        defaults.set(false, forKey: LiveSpeechSelection.appleVocabularyKey)
        await prep.refresh(defaults: defaults, assets: assets)
        #expect(prep.missingLanguages.isEmpty)
        #expect(prep.failedLanguage == nil, "The failure belonged to a model nobody wants now")
    }

    @Test
    func aFailureOutlivedByANewerRefreshIsNotShown() async throws {
        let suite = ScratchDefaults("Band5VocabularyStaleFailure")
        defer { suite.remove() }
        let defaults = suite.defaults
        defaults.set("en", forKey: DictationController.languageKey)
        defaults.set(true, forKey: LiveSpeechSelection.appleVocabularyKey)
        let reading = Mutex(false)
        let released = Mutex(false)
        let prep = AppleSpeechAssetPreparation()
        let assets = AppleSpeechAssets(
            readiness: { language, includesVocabulary in
                guard includesVocabulary else { return .ready(language) }
                reading.withLock { $0 = true }
                while !released.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
                return .needsDownload(language)
            },
            install: { _, _ in throw StubError.failed })
        prep.prepare("en", defaults: defaults, assets: assets)
        #expect(await TestPolling.until { reading.withLock { $0 } })

        defaults.set(false, forKey: LiveSpeechSelection.appleVocabularyKey)
        await prep.refresh(defaults: defaults, assets: assets)
        released.withLock { $0 = true }

        #expect(await TestPolling.until { prep.preparingLanguage == nil })
        #expect(prep.missingLanguages.isEmpty)
        #expect(prep.failedLanguage == nil)
    }

    @Test
    func askingForVocabularyDuringAnInstallIsNotReportedAsAFailure() async throws {
        let suite = ScratchDefaults("Band5VocabularyMidInstall")
        defer { suite.remove() }
        let defaults = suite.defaults
        defaults.set("en", forKey: DictationController.languageKey)
        let released = Mutex(false)
        let prep = AppleSpeechAssetPreparation()
        let assets = AppleSpeechAssets(
            readiness: { language, includesVocabulary in
                includesVocabulary ? .needsDownload(language) : .ready(language)
            },
            install: { _, _ in
                while !released.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
            })
        prep.prepare("en", defaults: defaults, assets: assets)
        defaults.set(true, forKey: LiveSpeechSelection.appleVocabularyKey)
        released.withLock { $0 = true }
        #expect(await TestPolling.until { prep.preparingLanguage == nil })
        #expect(prep.missingLanguages == ["en"], "The vocabulary model is now offered")
        #expect(prep.failedLanguage == nil)
    }

    @Test
    func switchingAwayFromAppleSpeechClearsAssetPreparationState() async throws {
        let suite = ScratchDefaults("Band5EngineSwitchClears")
        defer { suite.remove() }
        let defaults = suite.defaults
        defaults.set(LiveSpeechSelection.appleSpeech.rawValue, forKey: LiveSpeechSelection.dictationKey)
        defaults.set("en", forKey: DictationController.languageKey)

        let released = Mutex(false)
        let held = AppleSpeechAssets(
            readiness: { language, _ in .needsDownload(language) },
            install: { _, _ in
                while !released.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
            })
        let feature = try DictationFeature(
            usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: defaults,
            environment: .disposable(permissionsAreMissing: false, appleSpeechAssets: held))
        await feature.refreshAppleSpeechAssets()
        #expect(feature.appleSpeechAssets.missingLanguages == ["en"])
        feature.prepareAppleSpeechAsset("en")
        #expect(feature.appleSpeechAssets.preparingLanguage == "en")

        feature.speechEngineBinding.wrappedValue = .parakeet
        released.withLock { $0 = true }
        try await Task.sleep(for: .milliseconds(50))
        #expect(feature.appleSpeechAssets.missingLanguages.isEmpty)
        #expect(feature.appleSpeechAssets.preparingLanguage == nil)
        #expect(feature.appleSpeechAssets.failedLanguage == nil)
    }

    @Test
    func postInstallRefreshKeepsPrepareLockedAndIgnoresSupersededResult() async throws {
        let suite = ScratchDefaults("Band5AssetRefreshRace")
        defer { suite.remove() }
        let defaults = suite.defaults
        defaults.set("es", forKey: DictationController.languageKey)
        let prep = AppleSpeechAssetPreparation()
        await prep.refresh(defaults: defaults, assets: .missing(["es"]))
        #expect(prep.missingLanguages == ["es"])

        let superseding = Mutex(false)
        let released = Mutex(false)
        let observed = Mutex("unset")
        let superseded = Mutex(false)
        let slow = AppleSpeechAssets(
            readiness: { language, _ in
                superseding.withLock { $0 = true }
                while !released.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
                return .ready(language)
            },
            install: { _, _ in })
        let supersede: @MainActor @Sendable () -> Void = {
            Task { await prep.refresh(defaults: defaults, assets: slow) }
        }
        let installed = AppleSpeechAssets(
            readiness: { language, _ in
                let preparing = await prep.preparingLanguage
                observed.withLock { $0 = preparing ?? "nil" }
                await supersede()
                while !superseding.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
                superseded.withLock { $0 = true }
                return .ready(language)
            },
            install: { _, _ in })

        prep.prepare("es", defaults: defaults, assets: installed)
        for _ in 0..<200 where !superseded.withLock({ $0 }) || prep.preparingLanguage != nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        try await Task.sleep(for: .milliseconds(20))
        #expect(observed.withLock { $0 } == "es")
        #expect(prep.failedLanguage == nil)

        released.withLock { $0 = true }
        for _ in 0..<200 where !prep.missingLanguages.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(prep.missingLanguages.isEmpty)
        #expect(prep.failedLanguage == nil)
    }

    @Test
    func directPasteWithoutRestoringDeliversUncapturableClipboardAndStillValidatesTarget() async {
        let board = NSPasteboard(name: .init("com.johnny4young.secreteo.band5-direct." + UUID().uuidString))
        defer { board.releaseGlobally() }
        let unreadable = NSPasteboardItem()
        unreadable.setString("Private original", forType: .string)
        unreadable.setDataProvider(UncapturableBand5Provider(), forTypes: [.rtf])
        board.writeObjects([unreadable])

        // Target validation still runs BEFORE mutating the clipboard.
        var posts = 0
        let refusedTarget = TextInserter.Target(processID: ProcessInfo.processInfo.processIdentifier) { .targetChanged }
        let refused = await TextInserter.insert(
            "Hello direct", into: refusedTarget, pasteboard: board,
            effects: .init(waitForModifiers: { true }, post: { _ in posts += 1; return true }),
            restoresClipboard: false)
        #expect(refused == .refused(.targetChanged))
        #expect(posts == 0)
        #expect(board.string(forType: .string) == "Private original")

        // The target quits during the final AX validation: the clipboard is never written.
        var liveChecks = 0
        let gone = await TextInserter.insert(
            "Hello direct", into: TextInserter.Target(processID: ProcessInfo.processInfo.processIdentifier) { nil },
            pasteboard: board,
            effects: .init(
                waitForModifiers: { true }, post: { _ in posts += 1; return true },
                isProcessLive: { _ in liveChecks += 1; return liveChecks < 3 }),
            restoresClipboard: false)
        #expect(gone == .refused(.eventUnavailable))
        #expect(posts == 0)
        #expect(board.string(forType: .string) == "Private original")

        // With a valid target, direct paste overwrites with concealed/transient markers and dispatches.
        let validTarget = TextInserter.Target(processID: ProcessInfo.processInfo.processIdentifier) { nil }
        let delivered = await TextInserter.insert(
            "Hello direct", into: validTarget, pasteboard: board,
            effects: .init(waitForModifiers: { true }, post: { _ in posts += 1; return true }),
            restoresClipboard: false)
        #expect(delivered == .dispatched)
        #expect(posts == 1)
        #expect(board.string(forType: .string) == "Hello direct")
        #expect(board.types?.contains(DictationClipboard.concealed) == true)
        #expect(board.types?.contains(DictationClipboard.transient) == true)
        #expect(board.types?.contains(DictationClipboard.generated) == true)

        // The dictated text does not outlive the paste.
        #expect(await DictationClipboard.shared.waitForRestoration(on: board))
        #expect(board.string(forType: .string) == nil)
        #expect(board.pasteboardItems?.isEmpty != false)

        // A failed post clears the board instead of leaving the dictation on it.
        let unposted = await TextInserter.insert(
            "Hello direct", into: validTarget, pasteboard: board,
            effects: .init(waitForModifiers: { true }, post: { _ in false }),
            restoresClipboard: false)
        #expect(unposted == .refused(.eventUnavailable))
        #expect(board.string(forType: .string) == nil)
    }

    @Test
    func controllerDirectPasteRecoversFromClipboardUnavailableOnly() async throws {
        var directCalls = 0
        let harness = try await recoveryHarness(refusal: .clipboardUnavailable) { directCalls += 1 }
        defer { harness.controller.cancel() }
        #expect(harness.controller.canPasteWithoutRestoringClipboard)

        harness.controller.pasteWithoutRestoringClipboard()
        for _ in 0..<200 where directCalls == 0 || harness.controller.isRetryingDelivery {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(directCalls == 1)
        #expect(harness.controller.phase == .dispatched(3))
    }

    @Test
    func controllerDirectPasteIgnoresOtherRecoveryReasons() async throws {
        var directCalls = 0
        let harness = try await recoveryHarness(refusal: .targetChanged) { directCalls += 1 }
        defer { harness.controller.cancel() }

        harness.controller.pasteWithoutRestoringClipboard()
        #expect(!harness.controller.isRetryingDelivery)
        try await Task.sleep(for: .milliseconds(20))
        #expect(directCalls == 0)
        #expect(harness.controller.phase == .recovery(.targetChanged))
    }

    private func recoveryHarness(
        refusal: DictationDeliveryOutcome.Refusal, onDirect: @escaping () -> Void
    ) async throws -> DictationControllerHarness {
        let harness = DictationControllerHarness(text: "Keep these words.")
        var deps = harness.dependencies
        deps.captureDestination = {
            var dest = CapturedDictationDestination(name: "Editor", canRetry: true) { _ in .refused(refusal) }
            dest.insertWithoutRestoringClipboard = { _ in
                onDirect()
                return .dispatched
            }
            return dest
        }

        harness.controller.toggle(using: deps)
        for _ in 0..<200 where harness.controller.partialText != "Keep these words." {
            try await Task.sleep(for: .milliseconds(5))
        }
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: deps)
        for _ in 0..<200 where harness.controller.phase != .recovery(refusal) {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(harness.controller.phase == .recovery(refusal))
        return harness
    }
}

private final class UncapturableBand5Provider: NSObject, NSPasteboardItemDataProvider {
    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {}
}
