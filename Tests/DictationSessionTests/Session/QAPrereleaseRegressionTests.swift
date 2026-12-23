import AppKit
import DictationKit
import DictationOwnership
import DictationStore
import Foundation
import SpeechCore
import Testing

@testable import DictationSession

@Suite(.serialized, .exclusiveArgumentDomain, .timeLimit(.minutes(1)))
@MainActor
struct QAPrereleaseRegressionTests {
    private func makeDefaults(enabled: Bool = true) -> ScratchDefaults {
        let suite = ScratchDefaults("qa-prerelease-regressions")
        suite.defaults.set(enabled, forKey: DictationController.defaultsKey)
        return suite
    }

    private func fixtureDependencies(defaults: UserDefaults) -> DictationSessionDependencies {
        var deps = DictationUITestFixture.dependencies(fixture: nil, admission: .open, beginCapture: { {} })
        deps.defaults = defaults
        deps.canInsert = { true }
        return deps
    }

    @Test
    func cleanInstallClaimsOwnershipOnlyWhenUnownedAndDistinguishesStandingByCopy() async throws {
        let suite = makeDefaults(enabled: true)
        let feature = try DictationFeature(
            usesTemporaryStore: true, arguments: ["-seed-dictation-no-owner"], defaults: suite.defaults)
        feature.start()
        _ = await TestPolling.until { feature.menuState == .standingBy }
        #expect(feature.menuState == .standingBy)
        #expect(!feature.hasOtherOwner)
        #expect(feature.menuDetail == "Dictation is ready to turn on here")

        feature.claimOwnershipIfUnowned()
        let claimed = await TestPolling.until { feature.menuState == .ready }
        #expect(claimed)
    }

    @Test
    func otherOwnerIsNeverStolenByClaimIfUnowned() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("qa-ownership-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(
            OwnershipState(owner: "com.example.portavoz", generation: 2, previous: nil, intent: nil))
        try data.write(to: root.appendingPathComponent("ownership.json"))

        let ownership = DictationOwnership(
            participant: "com.johnny4young.secreteo",
            root: root,
            conditions: {
                ParticipantConditions(preferenceIsOn: true, missingForReadiness: nil, legacyPeerIsActive: false)
            },
            notificationName: "com.johnny4young.secreteo.qa.\(UUID().uuidString)")
        let coordinator = DictationOwnershipCoordinator(ownership: ownership) {}
        coordinator.start()
        #expect(coordinator.state == .available)
        #expect(coordinator.hasOtherOwner)

        let outcome = await coordinator.claimIfUnowned(arm: { true }, disarm: {})
        #expect(outcome == .notAvailable(.available))
        #expect(coordinator.state == .available)
        #expect(coordinator.hasOtherOwner)
    }

    @Test
    func anOwnerThatAppearsWithoutAStateChangeIsStillNoticed() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("qa-ownership-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let name = "com.johnny4young.secreteo.qa.\(UUID().uuidString)"
        func participant(_ identifier: String) -> DictationOwnership {
            DictationOwnership(
                participant: identifier, root: root,
                conditions: {
                    ParticipantConditions(preferenceIsOn: true, missingForReadiness: nil, legacyPeerIsActive: false)
                },
                notificationName: name)
        }
        let coordinator = DictationOwnershipCoordinator(ownership: participant("com.johnny4young.secreteo")) {}
        var observerHasReported = false
        coordinator.onIntentChange = { _ in observerHasReported = true }
        coordinator.start()
        #expect(await TestPolling.until { observerHasReported })
        #expect(coordinator.state == .available)
        #expect(!coordinator.hasOtherOwner)

        #expect(participant("com.example.portavoz").claimAtFirstRun() == .changed(generation: 1))
        #expect(await TestPolling.until { coordinator.hasOtherOwner })
        #expect(coordinator.state == .available)
    }

    @Test
    func onboardingModelPreparationResetsWhenSwitchingToUninstalledEngine() async {
        let prep = OnboardingModelPreparation()
        await prep.prepare {}
        #expect(prep.phase == .ready)
        #expect(prep.speechStatus(isInstalled: false) == .ready(copied: false), "Files are checked after the load")

        prep.modelWentMissing()
        #expect(prep.phase == .idle)
        #expect(prep.speechStatus(isInstalled: false) == .missing)
    }

    @Test(arguments: [true, false])
    func aHeldPracticeEndsWhenItsWindowStopsSeeingTheKey(closes: Bool) async throws {
        let suite = makeDefaults(enabled: true)
        let feature = try DictationFeature(
            usesTemporaryStore: true, arguments: ["-seed-dictation", "-seed-dictation-delivery"],
            defaults: suite.defaults)
        feature.start()
        defer { feature.controller.cancel() }
        let holder = UUID()
        feature.practiceWindowChanged(holder, isKey: true)
        feature.handlePracticeHold(.press)
        #expect(await TestPolling.until { feature.controller.phase == .listening })

        if closes {
            feature.practiceWindowClosed(holder)
        } else {
            feature.practiceWindowChanged(holder, isKey: false)
        }
        #expect(!feature.controller.microphoneIsOpen)
        #expect(!feature.controller.modifierTrigger.ownsSession)
    }

    @Test
    func settingsPracticeIsArmedOnlyOnDictationTabAndRecordingPausesAllTriggers() throws {
        let suite = makeDefaults(enabled: true)
        let feature = try DictationFeature(usesTemporaryStore: true, arguments: [], defaults: suite.defaults)
        feature.start()

        feature.settingsWindowChanged(isKey: true, showsPractice: true)
        #expect(feature.practice.isArmed)

        feature.settingsPracticeChanged(isKey: true, showsPractice: false)
        #expect(!feature.practice.isArmed)

        #expect(feature.dictationTriggersMayArm)
        feature.shortcutRecording(true)
        #expect(!feature.dictationTriggersMayArm)
        feature.shortcutRecording(false)
        #expect(feature.dictationTriggersMayArm)
    }

    @Test
    func cancellingSelectionRewriteWhileListeningCancelsActiveDictation() async throws {
        let suite = makeDefaults(enabled: true)
        var cancelledDictation = false
        let controller = SelectionRewriteController(presentsPanel: false)
        var deps = SelectionRewriteController.Dependencies(
            admission: .open,
            capture: {
                .success(CapturedSelection(
                    text: "hello world",
                    applicationName: "Notes",
                    revalidate: { nil },
                    destination: CapturedDictationDestination(name: "Notes", canRetry: false) { _ in .verified }))
            },
            polish: { text, _, _ in .polished(text) },
            recipes: { DictationRecipe.builtIns },
            protectedTerms: { [] },
            copyText: { _ in true },
            wait: { _ in try await Task.sleep(for: .seconds(3_600)) })
        deps.cancelDictation = { cancelledDictation = true }
        deps.isDictating = { !cancelledDictation }

        controller.start(using: deps)
        let chose = await TestPolling.until { controller.phase == .choosing }
        #expect(chose)

        // Simulate entering `.listening` via instructionDependencies' `sessionAdmitted`.
        let instruction = controller.instructionDependencies(fixtureDependencies(defaults: suite.defaults))
        instruction.sessionAdmitted()
        #expect(controller.phase == .listening)

        controller.cancel()
        #expect(controller.phase == .idle)
        #expect(cancelledDictation)
    }

    @Test
    func emptyRememberedTextClearsLastTextInsteadOfStoringEmptyString() {
        let last = DictationLastText(waitForExpiry: { _ in try? await Task.sleep(for: .seconds(3_600)) })
        last.remember("Hello world", app: "Notes")
        #expect(last.current == "Hello world")

        last.remember("   ", app: "Notes")
        #expect(last.current == nil)
        #expect(last.currentEntry == nil)
    }

    @Test
    func pasteLastUpdatesTargetAppAndClearsStalePolishNotice() async throws {
        let suite = makeDefaults(enabled: true)
        let controller = DictationController(presentsPanel: false)
        controller.lastText.remember("Hello world", app: "Slack")
        controller.targetApp = "Slack"
        controller.polishNotice = "Stale notice"

        var deps = fixtureDependencies(defaults: suite.defaults)
        deps.captureDestination = {
            CapturedDictationDestination(name: "Notes", canRetry: true) { _ in .refused(.targetChanged) }
        }
        deps.waitForFeedbackDismissal = { _ in try await Task.sleep(for: .seconds(3_600)) }

        #expect(controller.pasteLastDictation(using: deps))
        let enteredRecovery = await TestPolling.until { controller.phase == .recovery(.targetChanged) }
        #expect(enteredRecovery)
        #expect(controller.targetApp == "Notes")
        #expect(controller.polishNotice == nil)
    }

    @Test
    func readinessRefusalTriggersReevaluationAndSurfacesPermissionError() {
        let suite = makeDefaults(enabled: true)
        let controller = DictationController(presentsPanel: false)
        var refusedMissing: String?
        var deps = fixtureDependencies(defaults: suite.defaults)
        deps.admission = DictationAdmission(
            acquire: { _ in .failure(.unavailable(.notReady("accessibility"))) },
            isEligible: { false })
        deps.onReadinessRefusal = { refusedMissing = $0 }
        deps.waitForFeedbackDismissal = { _ in try await Task.sleep(for: .seconds(3_600)) }

        controller.toggle(using: deps)
        #expect(refusedMissing == "accessibility")
        if case .failed(let message) = controller.phase {
            #expect(message.contains("Accessibility"))
        } else {
            Issue.record("Expected permission failure phase, got \(controller.phase)")
        }
    }

    @Test
    func portavozImportPromotesPrewarmOverLightweightAndClearsSavedAppleSpeechLanguage() throws {
        let suite = makeDefaults(enabled: true)
        let defaults = suite.defaults
        defaults.set(DictationModelMemory.lightweight.rawValue, forKey: DictationModelMemory.key)
        defaults.set("auto", forKey: DictationFeature.languageBeforeAppleSpeechKey)
        defaults.set(LiveSpeechSelection.appleSpeech.rawValue, forKey: LiveSpeechSelection.dictationKey)
        defaults.set("en", forKey: DictationController.languageKey)

        let portavoz: [String: Any] = [
            DictationPrewarmPolicy.defaultsKey: true,
            LiveSpeechSelection.dictationKey: LiveSpeechSelection.parakeet.rawValue,
            DictationController.languageKey: "es"
        ]
        let plan = PortavozPreferenceImport(portavoz: portavoz, current: defaults)
        #expect(plan.values[DictationModelMemory.key] as? String == DictationModelMemory.alwaysReady.rawValue)
        #expect(plan.values[DictationController.languageKey] as? String == "es")

        var env = DictationFeatureEnvironment.disposable(permissionsAreMissing: false)
        env.portavozPreferences = { portavoz }
        let feature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: [],
            defaults: defaults,
            environment: env)
        feature.refreshPortavozImport()
        feature.importPortavozPreferences()

        #expect(defaults.string(forKey: DictationController.languageKey) == "es")
        #expect(defaults.string(forKey: DictationFeature.languageBeforeAppleSpeechKey) == "")
        #expect(DictationModelMemory.current(in: defaults) == .alwaysReady)
    }

    @Test
    func historyLoadFailureSetsFailureAndSkipsLoadedState() async {
        let store = UnavailableDictationStore(error: DictationStoreError.newerSchema)
        let model = DictationHistoryModel(store: store)
        await model.load()
        #expect(!model.isLoaded)
        #expect(model.failure != nil)
    }
}
