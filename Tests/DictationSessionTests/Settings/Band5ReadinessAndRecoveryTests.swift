import AppKit
import DictationKit
import Foundation
import LiveSpeech
import Testing
@testable import DictationSession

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
        let suite = "Band5AppleSpeechAssets.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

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
            readiness: { .needsDownload($0) },
            install: { _ in throw StubError.failed })
        await prep.refresh(defaults: defaults, assets: failing)
        #expect(prep.missingLanguages == ["en", "es"])
        prep.prepare("en", defaults: defaults, assets: failing)
        for _ in 0..<100 where prep.failedLanguage == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(prep.failedLanguage == "en")
        #expect(prep.missingLanguages.contains("en"))

        // Silent no-op install where readiness still reports needsDownload marks failure.
        let silentNoOp = AppleSpeechAssets(readiness: { .needsDownload($0) }, install: { _ in })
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
    func switchingAwayFromAppleSpeechClearsAssetPreparationState() async throws {
        let suite = "Band5EngineSwitchClears.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(LiveSpeechSelection.appleSpeech.rawValue, forKey: LiveSpeechSelection.dictationKey)
        defaults.set("en", forKey: DictationController.languageKey)

        let feature = try DictationFeature(
            usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: defaults,
            environment: .disposable(permissionsAreMissing: false, appleSpeechAssets: .missing(["en"])))
        await feature.refreshAppleSpeechAssets()
        #expect(feature.appleSpeechAssets.missingLanguages == ["en"])

        feature.speechEngineBinding.wrappedValue = .parakeet
        #expect(feature.appleSpeechAssets.missingLanguages.isEmpty)
        #expect(feature.appleSpeechAssets.preparingLanguage == nil)
        #expect(feature.appleSpeechAssets.failedLanguage == nil)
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
    }

    @Test
    func controllerDirectPasteRecoversFromClipboardUnavailableOnly() async throws {
        let harness = DictationControllerHarness(text: "Keep these words.")
        defer { harness.controller.cancel() }
        var directCalls = 0
        var deps = harness.dependencies
        deps.captureDestination = {
            var dest = CapturedDictationDestination(name: "Editor", canRetry: true) { _ in
                .refused(.clipboardUnavailable)
            }
            dest.insertWithoutRestoringClipboard = { _ in
                directCalls += 1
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
        for _ in 0..<200 where harness.controller.phase != .recovery(.clipboardUnavailable) {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(harness.controller.phase == .recovery(.clipboardUnavailable))
        #expect(harness.controller.canPasteWithoutRestoringClipboard)

        harness.controller.pasteWithoutRestoringClipboard()
        for _ in 0..<200 where directCalls == 0 || harness.controller.isRetryingDelivery {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(directCalls == 1)
        #expect(harness.controller.phase == .dispatched(3))
    }
}

private final class UncapturableBand5Provider: NSObject, NSPasteboardItemDataProvider {
    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {}
}
