import Carbon.HIToolbox
import DictationKit
import CryptoKit
import Darwin
import DictationOwnership
import Foundation
import LiveSpeech
import LocalModelStore
import MicCapture
import Observation
import os
import Synchronization
import XCTest

@testable import DictationSession

@MainActor
final class DictationFeatureTests: XCTestCase {
    private struct InstallFailed: Error {}

    private final class System: Sendable {
        let microphone = Mutex(MicrophonePermissionState.notDetermined)
        let accessibility = Mutex(false)
        let verified = Mutex<Set<DictationModels.Part>>([.speech, .speechDetector])
        let remembered = Mutex<Set<DictationModels.Part>>([])
        let failsToInstall = Mutex<Set<DictationModels.Part>>([])
        let installed = Mutex<[DictationModels.Part]>([])
        let collections = Mutex(0)
        let asked = Mutex(0)
        let opened = Mutex(0)
        let onGranted = Mutex<(@MainActor () -> Void)?>(nil)
        /// When set, a model check waits here until the test releases it.
        let modelGate = Mutex<AsyncStream<Void>?>(nil)
        /// When set, an install reports half its bytes and waits here until the test releases it.
        let installGate = Mutex<AsyncStream<Void>?>(nil)

        func environment() -> DictationFeatureEnvironment {
            DictationFeatureEnvironment(
                microphoneState: { self.microphone.withLock { $0 } },
                accessibilityIsGranted: { self.accessibility.withLock { $0 } },
                askForMicrophone: { self.asked.withLock { $0 += 1 } },
                askForAccessibility: { done in self.onGranted.withLock { $0 = done } },
                openMicrophoneSettings: { self.opened.withLock { $0 += 1 } },
                models: DictationModels(
                    isVerified: { part in
                        if let gate = self.modelGate.withLock({ $0 }) {
                            for await _ in gate { break }
                        }
                        return self.verified.withLock { $0.contains(part) }
                    },
                    wasVerified: { part in self.remembered.withLock { $0.contains(part) } },
                    remember: { part, isVerified in
                        self.remembered.withLock { remembered in
                            if isVerified { remembered.insert(part) } else { remembered.remove(part) }
                        }
                    },
                    install: { part, placedBytes in
                        if let gate = self.installGate.withLock({ $0 }) {
                            placedBytes(50)
                            for await _ in gate { break }
                        }
                        if self.failsToInstall.withLock({ $0.contains(part) }) { throw InstallFailed() }
                        self.installed.withLock { $0.append(part) }
                        self.verified.withLock { _ = $0.insert(part) }
                    },
                    size: { _ in 100 },
                    collectUnused: { self.collections.withLock { $0 += 1 } }))
        }
    }

    private func makeDefaults() -> UserDefaults {
        let defaults = scratchDefaults("DictationFeatureTests")
        return defaults
    }

    private func makeFeature(
        _ system: System = System(), defaults: UserDefaults? = nil, arguments: [String] = []
    ) throws -> DictationFeature {
        try DictationFeature(
            usesTemporaryStore: true, arguments: arguments, defaults: defaults ?? makeDefaults(),
            environment: system.environment())
    }

    func testChoosingAPlainTextModeDropsASavedRecipe() {
        let defaults = makeDefaults()
        defaults.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        defaults.set("builtin.bullets", forKey: DictationTextPreferences.polishRecipeKey)

        DictationTextSettingsModel(defaults: defaults, temporary: false).setGlobalChoice(DictationTextChoice(mode: .polish))

        let snapshot = DictationTextPreferences.snapshot(in: defaults, bundleIdentifier: nil)
        XCTAssertEqual(snapshot.mode, .polish)
        XCTAssertNil(snapshot.polishRecipe)
    }

    func testAPermissionGrantedLaterRedrawsWhatObservesIt() async throws {
        let system = System()
        let feature = try makeFeature(system)
        XCTAssertFalse(feature.microphoneIsAuthorized)
        XCTAssertFalse(feature.accessibilityIsGranted)

        let changed = Mutex(0)
        withObservationTracking {
            _ = feature.microphoneIsAuthorized
        } onChange: { changed.withLock { $0 += 1 } }
        withObservationTracking {
            _ = feature.accessibilityIsGranted
        } onChange: { changed.withLock { $0 += 1 } }

        system.microphone.withLock { $0 = .authorized }
        system.accessibility.withLock { $0 = true }
        await feature.refreshReadiness()

        XCTAssertEqual(changed.withLock { $0 }, 2)
        XCTAssertTrue(feature.microphoneIsAuthorized)
        XCTAssertTrue(feature.accessibilityIsGranted)
    }

    func testAGrantThroughTheGuideMovesSetupOnWithoutWaitingForAPoll() async throws {
        let system = System()
        system.microphone.withLock { $0 = .authorized }
        let defaults = makeDefaults()
        // Enabled from the start, so no refresh but the grant's own can run.
        defaults.set(true, forKey: DictationController.defaultsKey)
        let feature = try makeFeature(system, defaults: defaults)
        XCTAssertEqual(feature.setupStep, .allowAccessibility)

        feature.perform(.allowAccessibility) {}
        let granted = try XCTUnwrap(system.onGranted.withLock { $0 })
        system.accessibility.withLock { $0 = true }
        granted()

        let deadline = ContinuousClock.now + .seconds(1)
        while !feature.accessibilityIsGranted, ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertTrue(feature.accessibilityIsGranted)
        XCTAssertNotEqual(feature.setupStep, .allowAccessibility)
    }

    func testEachSetupStepRunsItsOwnFix() async throws {
        let system = System()
        let feature = try makeFeature(system)
        var settingsOpened = 0

        feature.perform(.turnOn) { settingsOpened += 1 }
        XCTAssertTrue(feature.isEnabled)
        // A disposable launch stores the switch in the process-wide argument domain.
        addTeardownBlock { Self.forgetChoices([DictationController.defaultsKey]) }
        feature.perform(.allowMicrophone) { settingsOpened += 1 }
        feature.perform(.allowAccessibility) { settingsOpened += 1 }
        feature.perform(.downloadingModel) { settingsOpened += 1 }
        XCTAssertEqual(settingsOpened, 0)
        let deadline = ContinuousClock.now + .seconds(1)
        while system.asked.withLock({ $0 }) == 0, ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertEqual(system.asked.withLock { $0 }, 1, "The microphone is asked")
        XCTAssertNotNil(system.onGranted.withLock { $0 }, "Accessibility opens the guide")
        feature.perform(.practice) { settingsOpened += 1 }
        XCTAssertEqual(settingsOpened, 1, "Practice happens in Settings")
    }

    func testTheDownloadStepInstallsTheModel() async throws {
        let system = System()
        system.verified.withLock { $0 = [] }
        let feature = try makeFeature(system)
        await feature.refreshReadiness()
        XCTAssertEqual(feature.modelState, .missing)

        feature.perform(.downloadModel) {}
        XCTAssertEqual(feature.modelState, .downloading)
        let deadline = ContinuousClock.now + .seconds(2)
        while feature.modelState == .downloading, ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertFalse(system.installed.withLock { $0 }.isEmpty)
        XCTAssertEqual(feature.modelState, .ready)
    }

    func testADeniedMicrophoneLeadsToSystemSettingsBecauseMacOSWillNotAskAgain() throws {
        for state in [MicrophonePermissionState.denied, .restricted] {
            let system = System()
            system.microphone.withLock { $0 = state }
            try makeFeature(system).requestMicrophone()
            XCTAssertEqual(system.opened.withLock { $0 }, 1)
            XCTAssertEqual(system.asked.withLock { $0 }, 0)
        }
    }

    func testAnUndecidedMicrophoneIsAskedAndTheAnswerIsShown() async throws {
        let system = System()
        let feature = try makeFeature(system)
        system.microphone.withLock { $0 = .authorized }
        feature.requestMicrophone()
        await waitUntil { feature.microphoneIsAuthorized }
        XCTAssertEqual(system.asked.withLock { $0 }, 1)
        XCTAssertEqual(system.opened.withLock { $0 }, 0)
    }

    func testACancelledModelCheckDoesNotReportTheModelMissing() async throws {
        let system = System()
        let feature = try makeFeature(system)
        await feature.refreshReadiness()
        XCTAssertEqual(feature.modelState, .ready)

        let (gate, release) = AsyncStream.makeStream(of: Void.self)
        system.modelGate.withLock { $0 = gate }
        system.verified.withLock { $0 = [] }
        let check = Task { await feature.refreshReadiness() }
        await Task.yield()
        check.cancel()
        release.finish()
        await check.value
        XCTAssertEqual(feature.modelState, .ready)
        XCTAssertEqual(system.remembered.withLock { $0 }, [.speech, .speechDetector], "Nor is it forgotten")

        system.modelGate.withLock { $0 = nil }
        await feature.refreshReadiness()
        XCTAssertEqual(feature.modelState, .missing, "A check that finishes still reports the truth")
    }

    func testOnlyAMissingPermissionSetsTheFastReadinessPace() {
        XCTAssertEqual(DictationFeature.readinessPollDelay(missing: "microphone"), .seconds(2))
        XCTAssertEqual(DictationFeature.readinessPollDelay(missing: "accessibility"), .seconds(2))
        XCTAssertEqual(DictationFeature.readinessPollDelay(missing: ReadinessGap.missingModel), .seconds(30))
        XCTAssertEqual(DictationFeature.readinessPollDelay(missing: nil), .seconds(30))
    }

    func testAShortcutConflictIsShownAsTheShortcutAndNotARetry() throws {
        let feature = try makeFeature()
        feature.recordHandoff(.triggerConflict)
        XCTAssertTrue(feature.shortcutIsUnavailable)
        XCTAssertFalse(feature.lastHandoffFailed)

        feature.recordHandoff(.timedOut)
        XCTAssertFalse(feature.shortcutIsUnavailable)
        XCTAssertTrue(feature.lastHandoffFailed)

        feature.recordHandoff(.completed(generation: 1))
        XCTAssertFalse(feature.shortcutIsUnavailable)
        XCTAssertFalse(feature.lastHandoffFailed)

        feature.recordHandoff(.triggerConflict)
        feature.recordHandoff(nil)
        XCTAssertFalse(feature.shortcutIsUnavailable, "Turning dictation off clears it")
    }

    @MainActor
    private final class Registrations {
        private final class Registration: GlobalHotkeyRegistration {
            let onUnregister: @MainActor () -> Void
            init(onUnregister: @escaping @MainActor () -> Void) { self.onUnregister = onUnregister }
            func unregister() { onUnregister() }
        }

        var settings: [HotkeySetting] = []
        private var held: [HotkeySetting] = []
        var active: Int { held.count }
        var isTaken = false
        var press: () -> Void = {}

        var registrar: DictationShortcut.Registrar {
            { @MainActor [self] setting, press, _ in
                // Carbon refuses a combination this process already holds.
                guard !isTaken, !held.contains(setting) else { return nil }
                settings.append(setting)
                held.append(setting)
                self.press = press
                return Registration { [self] in held.removeAll { $0 == setting } }
            }
        }
    }

    private func pasteLastFeature(arguments: [String] = []) throws -> (DictationFeature, Registrations) {
        let defaults = makeDefaults()
        defaults.set(true, forKey: DictationController.defaultsKey)
        let feature = try makeFeature(defaults: defaults, arguments: arguments)
        let registrations = Registrations()
        feature.fixedShortcutRegistrar = registrations.registrar
        // A disposable launch stores choices in the process-wide volatile domain.
        addTeardownBlock { Self.forgetPasteLastChoice() }
        return (feature, registrations)
    }

    private let oneShotShortcut = HotkeySetting(
        keyCode: UInt32(kVK_ANSI_P), modifiers: UInt32(controlKey | optionKey | cmdKey), label: "⌃⌥⌘P")

    private nonisolated static func forgetPasteLastChoice() {
        forgetChoices([
            PasteLastShortcut.defaultsKey,
            RewriteSelectionShortcut.defaultsKey,
            SecondaryDictationShortcut.keyCodeKey,
            SecondaryDictationShortcut.modifiersKey,
            SecondaryDictationShortcut.labelKey,
            SecondaryDictationShortcut.modeKey,
            HotkeySetting.keyCodeKey,
            HotkeySetting.modifiersKey,
            HotkeySetting.labelKey,
        ])
    }

    private nonisolated static func forgetChoices(_ keys: [String]) {
        let defaults = UserDefaults.standard
        var domain = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        for key in keys { domain.removeValue(forKey: key) }
        defaults.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
    }

    func testThePasteLastShortcutIsOffUntilChosen() throws {
        let (feature, registrations) = try pasteLastFeature()
        feature.start()
        XCTAssertEqual(registrations.active, 0)

        feature.pasteLastShortcutBinding.wrappedValue = true

        XCTAssertEqual(registrations.settings, [PasteLastShortcut.setting])
        XCTAssertEqual(registrations.active, 1)

        feature.pasteLastShortcutBinding.wrappedValue = false

        XCTAssertEqual(registrations.active, 0)
    }

    func testThePasteLastShortcutNeedsDictationToBeOn() throws {
        let (feature, registrations) = try pasteLastFeature()
        feature.start()
        feature.pasteLastShortcutBinding.wrappedValue = true

        feature.defaults.set(false, forKey: DictationController.defaultsKey)
        feature.triggersChanged()

        XCTAssertEqual(registrations.active, 0)
    }

    func testATakenPasteLastShortcutIsShownUntilItIsTurnedOff() throws {
        let (feature, registrations) = try pasteLastFeature()
        feature.start()
        registrations.isTaken = true

        feature.pasteLastShortcutBinding.wrappedValue = true
        XCTAssertTrue(feature.pasteLastShortcutIsUnavailable)

        feature.pasteLastShortcutBinding.wrappedValue = false
        XCTAssertFalse(feature.pasteLastShortcutIsUnavailable)
    }

    func testRecordingAShortcutFreesPasteLastAndThenRestoresIt() throws {
        let (feature, registrations) = try pasteLastFeature()
        feature.start()
        feature.pasteLastShortcutBinding.wrappedValue = true

        feature.shortcutRecording(true)
        XCTAssertEqual(registrations.active, 0)

        feature.shortcutRecording(false)
        XCTAssertEqual(registrations.active, 1)
    }

    func testNothingRearmsTheKeysWhileAShortcutIsBeingRecorded() throws {
        let (feature, registrations) = try pasteLastFeature()
        feature.start()
        feature.pasteLastShortcutBinding.wrappedValue = true
        feature.shortcutRecording(true)

        feature.pasteLastShortcutBinding.wrappedValue = false
        feature.pasteLastShortcutBinding.wrappedValue = true
        feature.triggersChanged()

        XCTAssertEqual(registrations.active, 0)
        XCTAssertFalse(feature.pasteLastShortcutIsUnavailable, "Freed on purpose, so not a conflict")

        feature.shortcutRecording(false)
        XCTAssertEqual(registrations.active, 1)
    }

    func testTheRewriteShortcutIsOffUntilChosenAndNeedsDictationOn() throws {
        let (feature, registrations) = try pasteLastFeature()
        feature.start()
        XCTAssertEqual(registrations.active, 0)

        feature.rewriteSelectionShortcutBinding.wrappedValue = true
        XCTAssertEqual(registrations.settings, [RewriteSelectionShortcut.setting])
        XCTAssertEqual(registrations.active, 1)

        feature.defaults.set(false, forKey: DictationController.defaultsKey)
        feature.triggersChanged()
        XCTAssertEqual(registrations.active, 0)
    }

    func testATakenRewriteShortcutIsShownUntilItIsTurnedOff() throws {
        let (feature, registrations) = try pasteLastFeature()
        feature.start()
        registrations.isTaken = true

        feature.rewriteSelectionShortcutBinding.wrappedValue = true
        XCTAssertTrue(feature.rewriteSelectionShortcutIsUnavailable)
        XCTAssertFalse(feature.pasteLastShortcutIsUnavailable, "Only the shortcut that was asked for")

        feature.rewriteSelectionShortcutBinding.wrappedValue = false
        XCTAssertFalse(feature.rewriteSelectionShortcutIsUnavailable)
    }

    func testRecordingAShortcutFreesTheRewriteShortcutAndThenRestoresIt() throws {
        let (feature, registrations) = try pasteLastFeature()
        feature.start()
        feature.rewriteSelectionShortcutBinding.wrappedValue = true

        feature.shortcutRecording(true)
        XCTAssertEqual(registrations.active, 0)
        XCTAssertFalse(feature.rewriteSelectionShortcutIsUnavailable, "Freed on purpose, so not a conflict")

        feature.shortcutRecording(false)
        XCTAssertEqual(registrations.active, 1)
    }

    func testPressingThePasteLastShortcutDeliversTheLastDictation() async throws {
        let (feature, registrations) = try pasteLastFeature(
            arguments: ["-seed-dictation", "-seed-dictation-delivery", "-seed-dictation-verified"])
        feature.start()
        feature.pasteLastShortcutBinding.wrappedValue = true
        let text = "Send the report."
        feature.controller.lastText.remember(text)

        registrations.press()

        let verified = DictationController.Phase.verified(text.split(separator: " ").count)
        await waitUntil { feature.controller.phase == verified }
        XCTAssertEqual(feature.controller.phase, verified)
        feature.controller.cancel()
    }

    func testSecondaryShortcutGatingConflictsAndDynamicResync() throws {
        let (feature, registrations) = try pasteLastFeature()
        feature.start()
        XCTAssertNil(feature.secondaryShortcut)
        XCTAssertEqual(registrations.active, 0)
        XCTAssertFalse(feature.secondaryShortcutIsUnavailable)

        feature.recordSecondaryShortcut(oneShotShortcut)
        XCTAssertEqual(registrations.settings, [oneShotShortcut])
        XCTAssertEqual(registrations.active, 1)
        XCTAssertFalse(feature.secondaryShortcutIsUnavailable)

        // Recording pauses it without reporting a conflict.
        feature.shortcutRecording(true)
        XCTAssertEqual(registrations.active, 0)
        XCTAssertFalse(feature.secondaryShortcutIsUnavailable)
        feature.shortcutRecording(false)
        XCTAssertEqual(registrations.active, 1)

        // Disabling dictation disarms it.
        feature.defaults.set(false, forKey: DictationController.defaultsKey)
        feature.triggersChanged()
        XCTAssertEqual(registrations.active, 0)
        feature.defaults.set(true, forKey: DictationController.defaultsKey)
        feature.triggersChanged()
        XCTAssertEqual(registrations.active, 1)

        // Conflict with primary shortcut rejects registration, whatever its label says.
        let primary = HotkeySetting.default
        feature.recordSecondaryShortcut(
            HotkeySetting(keyCode: primary.keyCode, modifiers: primary.modifiers, label: "Other"))
        XCTAssertEqual(registrations.active, 0)
        XCTAssertTrue(feature.secondaryShortcutIsUnavailable)

        // Conflict with Paste Last toggles live when Paste Last turns on/off.
        feature.recordSecondaryShortcut(PasteLastShortcut.setting)
        XCTAssertEqual(registrations.active, 1)
        XCTAssertFalse(feature.secondaryShortcutIsUnavailable)
        feature.pasteLastShortcutBinding.wrappedValue = true
        XCTAssertTrue(feature.secondaryShortcutIsUnavailable)
        XCTAssertFalse(feature.pasteLastShortcutIsUnavailable, "The secondary shortcut frees the keys first")
        XCTAssertEqual(registrations.active, 1)
        feature.pasteLastShortcutBinding.wrappedValue = false
        XCTAssertFalse(feature.secondaryShortcutIsUnavailable)

        // Conflict with Rewrite Selection toggles live when Rewrite Selection turns on/off.
        feature.recordSecondaryShortcut(RewriteSelectionShortcut.setting)
        XCTAssertFalse(feature.secondaryShortcutIsUnavailable)
        feature.rewriteSelectionShortcutBinding.wrappedValue = true
        XCTAssertTrue(feature.secondaryShortcutIsUnavailable)
        XCTAssertFalse(feature.rewriteSelectionShortcutIsUnavailable)
        XCTAssertEqual(registrations.active, 1)
        feature.rewriteSelectionShortcutBinding.wrappedValue = false
        XCTAssertFalse(feature.secondaryShortcutIsUnavailable)

        // Taken by another app marks unavailable until cleared.
        registrations.isTaken = true
        feature.recordSecondaryShortcut(oneShotShortcut)
        XCTAssertTrue(feature.secondaryShortcutIsUnavailable)
        feature.clearSecondaryShortcut()
        XCTAssertNil(feature.secondaryShortcut)
        XCTAssertFalse(feature.secondaryShortcutIsUnavailable)
    }

    func testPressingSecondaryShortcutStartsSessionWithModeOverride() async throws {
        let (feature, registrations) = try pasteLastFeature(arguments: ["-seed-dictation"])
        feature.defaults.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        feature.start()
        feature.recordSecondaryShortcut(oneShotShortcut)
        feature.secondaryShortcutModeBinding.wrappedValue = .literal

        registrations.press()

        await waitUntil { feature.controller.isActive }
        XCTAssertEqual(feature.controller.oneShot.mode, .literal)
        XCTAssertEqual(feature.controller.textMode, .literal)
        feature.controller.cancel()
        XCTAssertNil(feature.controller.oneShot.mode)
    }

    func testArmingAShortcutRecorderStopsTheOneAlreadyListening() throws {
        let (feature, _) = try pasteLastFeature()
        let primary = ShortcutCapture()
        let oneShot = ShortcutCapture()
        primary.start(onChange: { feature.shortcutRecording($0) }, monitors: { [] })
        oneShot.start(onChange: { feature.shortcutRecording($0) }, monitors: { [] })
        XCTAssertFalse(primary.isRecording)
        XCTAssertTrue(oneShot.isRecording)
        XCTAssertTrue(feature.isRecordingShortcut)

        primary.stop()
        XCTAssertTrue(feature.isRecordingShortcut, "Only the armed recorder gives the shortcuts back")
        oneShot.stop()
        XCTAssertFalse(feature.isRecordingShortcut)
    }

    func testSecondaryShortcutIsIgnoredWhileARewriteWaitsForItsInstruction() async throws {
        let (feature, registrations) = try pasteLastFeature(arguments: ["-seed-dictation"])
        feature.start()
        feature.recordSecondaryShortcut(oneShotShortcut)
        feature.selectionRewrite.start(using: SelectionRewriteController.Dependencies(
            admission: .open,
            capture: {
                .success(CapturedSelection(
                    text: "Selected line.", applicationName: "Notes", revalidate: { nil },
                    destination: CapturedDictationDestination(name: "Notes", canRetry: false) { _ in .verified }))
            },
            polish: { _, _, _ in .kept(.failed) },
            recipes: { [] },
            protectedTerms: { [] },
            copyText: { _ in true }))
        defer { feature.selectionRewrite.cancel() }
        await waitUntil { feature.selectionRewrite.phase == .choosing }

        registrations.press()

        XCTAssertFalse(feature.controller.isActive, "It would paste over the selection")
        XCTAssertEqual(feature.selectionRewrite.phase, .choosing)
    }

    func testAHeldSecondaryShortcutKeepsItsReleaseUntilItIsRemoved() async throws {
        let (feature, registrations) = try pasteLastFeature(arguments: ["-seed-dictation"])
        feature.start()
        let controller = feature.controller
        defer { controller.cancel() }
        feature.recordSecondaryShortcut(oneShotShortcut)

        // A sync that changes nothing keeps the registration, and with it the key-up.
        registrations.press()
        await waitUntil { controller.phase == .listening }
        let registered = registrations.settings.count
        feature.triggersChanged()
        XCTAssertEqual(registrations.settings.count, registered)
        XCTAssertNotNil(controller.pressedSessionID)

        // Held: its release can no longer arrive.
        feature.clearSecondaryShortcut()
        XCTAssertFalse(controller.isActive)
    }

    func testRebindingTheSecondaryShortcutPassesAHandsFreeSessionToThePrimary() async throws {
        let (feature, registrations) = try pasteLastFeature(arguments: ["-seed-dictation"])
        feature.start()
        let controller = feature.controller
        defer { controller.cancel() }
        feature.recordSecondaryShortcut(oneShotShortcut)
        registrations.press()
        await waitUntil { controller.phase == .listening }
        controller.handleSecondaryHotkeyRelease(atUptime: 0)
        feature.recordSecondaryShortcut(HotkeySetting.default)
        XCTAssertEqual(controller.phase, .listening)
        controller.handleHotkeyPress(using: feature.makeDictationSessionDependencies(), at: Date())
        XCTAssertFalse(controller.microphoneIsOpen)
    }

    func testSecondaryShortcutReadsGlobalModeDynamicallyAndModeChangeKeepsRegistration() async throws {
        let (feature, registrations) = try pasteLastFeature(arguments: ["-seed-dictation"])
        feature.defaults.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        feature.start()
        feature.recordSecondaryShortcut(oneShotShortcut)
        let registrationsBeforeModeChange = registrations.settings.count

        // Changing explicit secondary mode must not unregister a live hotkey (which could strand key-up).
        feature.secondaryShortcutModeBinding.wrappedValue = .polish
        XCTAssertEqual(registrations.settings.count, registrationsBeforeModeChange)
        XCTAssertEqual(registrations.active, 1)

        // With override unset, switching global mode to Polish flips the pressed mode to Literal without re-syncing.
        feature.defaults.removeObject(forKey: SecondaryDictationShortcut.modeKey)
        var domain = feature.defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        domain.removeValue(forKey: SecondaryDictationShortcut.modeKey)
        feature.defaults.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
        feature.recordSecondaryShortcut(oneShotShortcut)
        let tracked = withObservationTracking {
            feature.secondaryShortcutMode
        } onChange: {}
        XCTAssertEqual(tracked, .polish)

        let observedChange = Mutex(false)
        _ = withObservationTracking {
            feature.secondaryShortcutMode
        } onChange: {
            observedChange.withLock { $0 = true }
        }
        feature.textSettings.setGlobalMode(.polish)
        XCTAssertTrue(observedChange.withLock { $0 })
        XCTAssertEqual(feature.secondaryShortcutMode, .literal)

        registrations.press()

        await waitUntil { feature.controller.isActive }
        XCTAssertEqual(feature.controller.oneShot.mode, .literal)
        XCTAssertEqual(feature.controller.textMode, .literal)
        feature.controller.cancel()
    }

    func testPasteRowsAreOfferedOnlyToTheOwner() throws {
        let defaults = makeDefaults()
        defaults.set(true, forKey: DictationController.defaultsKey)
        let feature = try makeFeature(defaults: defaults)
        feature.controller.lastText.remember("Send the report.", alternate: "Send it.", isOriginal: false)
        XCTAssertFalse(feature.canPasteLast, "Not started, so not the owner")
        XCTAssertFalse(feature.canPasteUnpolished)

        feature.start()
        XCTAssertTrue(feature.canPasteLast)
        XCTAssertTrue(feature.canPasteUnpolished)
    }

    func testAMissingDetectorIsOfferedWithoutHoldingDictationBack() async throws {
        let system = System()
        system.verified.withLock { $0 = [.speech] }
        let feature = try makeFeature(system)
        await feature.refreshReadiness()
        XCTAssertEqual(feature.modelState, .missing, "Parakeet in the shared store must not hide the detector")
        XCTAssertTrue(feature.readiness.modelIsReady.withLock { $0 })
    }

    func testPrewarmReadsItsChoicesFromPreferences() throws {
        let defaults = makeDefaults()
        let feature = try makeFeature(defaults: defaults)
        XCTAssertEqual(feature.prewarmConditions.profile, .alwaysReady)
        XCTAssertTrue(feature.prewarmConditions.temporaryStore)

        defaults.set(DictationModelMemory.lightweight.rawValue, forKey: DictationModelMemory.key)

        XCTAssertEqual(feature.prewarmConditions.profile, .lightweight)
    }

    func testMemoryPressureHoldsOffPrewarmUntilItEnds() throws {
        let feature = try makeFeature()

        feature.memoryPressureChanged(level: .warning)
        XCTAssertEqual(feature.prewarmConditions.pressureLevel, .warning)

        feature.memoryPressureChanged(level: .critical)
        XCTAssertEqual(feature.prewarmConditions.pressureLevel, .critical)

        feature.memoryPressureChanged(level: .normal)
        XCTAssertEqual(feature.prewarmConditions.pressureLevel, .normal)
    }

    func testMemoryPressureEndsPolishWhileListening() async throws {
        let feature = try makeFeature()
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 10)
        feature.controller.incrementalPolish = runner
        let sent = OSAllocatedUnfairLock(initialState: [String]())
        runner.configure(polisher: { text, _, _ in
            sent.withLock { $0.append(text) }
            return .polished(text)
        })
        let policy = DictationPolishPolicyKey(mode: .polish)
        runner.update(cleanText: "The build is ready. Next.", literalPhrases: [], policy: policy)
        _ = await TestPolling.until { sent.withLock { $0.count == 1 } }

        feature.memoryPressureChanged(level: .warning)
        feature.memoryPressureChanged(level: .normal)
        runner.update(cleanText: "The build is ready. The notes are ready. Next.", literalPhrases: [], policy: policy)
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertEqual(sent.withLock { $0 }, ["The build is ready."])
    }

    func testTheWarmModelWaitsByTheProfileAndRespectsPressureThresholds() throws {
        isolateArgumentDomain()
        let feature = try makeFeature()
        XCTAssertNil(feature.warmEngine.currentIdleLimit, "Always Ready stays resident across idle periods")

        feature.memoryPressureChanged(level: .warning)
        XCTAssertNil(feature.warmEngine.currentIdleLimit, "Always Ready ignores transient warning pressure")

        feature.memoryPressureChanged(level: .critical)
        XCTAssertEqual(feature.warmEngine.currentIdleLimit, .zero)

        feature.memoryPressureChanged(level: .normal)
        feature.defaults.set(DictationModelMemory.balanced.rawValue, forKey: DictationModelMemory.key)
        feature.defaults.set(false, forKey: DictationPrewarmPolicy.defaultsKey)
        XCTAssertEqual(feature.warmEngine.currentIdleLimit, .seconds(600))

        feature.defaults.set(DictationModelMemory.lightweight.rawValue, forKey: DictationModelMemory.key)
        XCTAssertEqual(feature.warmEngine.currentIdleLimit, .seconds(60))

        feature.memoryPressureChanged(level: .warning)
        XCTAssertEqual(feature.warmEngine.currentIdleLimit, .zero)

        feature.memoryPressureChanged(level: .normal)
        XCTAssertEqual(feature.warmEngine.currentIdleLimit, .seconds(60))
    }

    func testLegacyPrewarmAndProfileKeysMapCleanlyToModelMemoryChoice() throws {
        let feature = try makeFeature()
        let defaults = feature.defaults
        XCTAssertEqual(feature.modelMemoryChoice.wrappedValue, .alwaysReady)

        defaults.set(DictationModelMemory.lightweight.rawValue, forKey: DictationModelMemory.key)
        XCTAssertEqual(feature.modelMemoryChoice.wrappedValue, .lightweight)

        // Legacy At Launch stored balanced + dictationPrewarm = true and upgrades to Always Ready.
        defaults.set(true, forKey: DictationPrewarmPolicy.defaultsKey)
        defaults.set(DictationModelMemory.balanced.rawValue, forKey: DictationModelMemory.key)
        XCTAssertEqual(feature.modelMemoryChoice.wrappedValue, .alwaysReady)

        defaults.set(false, forKey: DictationPrewarmPolicy.defaultsKey)
        XCTAssertEqual(feature.modelMemoryChoice.wrappedValue, .balanced)
    }

    func testAnUnknownMemoryProfileFallsBackToAlwaysReady() throws {
        let defaults = makeDefaults()
        XCTAssertEqual(DictationModelMemory.current(in: defaults), .alwaysReady)

        defaults.set("not a profile", forKey: DictationModelMemory.key)
        XCTAssertEqual(DictationModelMemory.current(in: defaults), .alwaysReady)

        // Explicit legacy prewarm opt-out without a profile key stays Balanced.
        defaults.removeObject(forKey: DictationModelMemory.key)
        defaults.set(false, forKey: DictationPrewarmPolicy.defaultsKey)
        XCTAssertEqual(DictationModelMemory.current(in: defaults), .balanced)

        defaults.set(true, forKey: DictationPrewarmPolicy.defaultsKey)
        XCTAssertEqual(DictationModelMemory.current(in: defaults), .alwaysReady)

        defaults.set(false, forKey: DictationPrewarmPolicy.defaultsKey)
        defaults.set(DictationModelMemory.balanced.rawValue, forKey: DictationModelMemory.key)
        XCTAssertEqual(DictationModelMemory.current(in: defaults), .balanced)
        XCTAssertLessThan(
            try XCTUnwrap(DictationModelMemory.lightweight.idleLimit(underPressure: .normal)),
            try XCTUnwrap(DictationModelMemory.balanced.idleLimit(underPressure: .normal)))
        XCTAssertNil(DictationModelMemory.alwaysReady.idleLimit(underPressure: .normal))
    }

    func testPracticeWaitsForTheSpeechModelButNotTheDetector() async throws {
        let system = System()
        system.verified.withLock { $0 = [] }
        let feature = try makeFeature(system)

        await feature.refreshReadiness()
        XCTAssertFalse(feature.canPractice)

        system.verified.withLock { $0 = [.speech] }
        await feature.refreshReadiness()
        XCTAssertTrue(feature.canPractice)
        XCTAssertEqual(feature.modelState, .missing)

        system.verified.withLock { $0 = [] }
        await feature.refreshReadiness()
        XCTAssertFalse(feature.canPractice, "A damaged model takes the field back")
    }

    func testTheSettingsWindowArmsThePracticeFieldWhileItIsKey() throws {
        let feature = try makeFeature()

        feature.settingsWindowChanged(isKey: true)
        XCTAssertTrue(feature.practice.isArmed)

        feature.settingsWindowChanged(isKey: false)
        XCTAssertFalse(feature.practice.isArmed)
    }

    func testClosingTheSettingsWindowForgetsThePracticeWords() throws {
        let feature = try makeFeature()
        feature.settingsWindowChanged(isKey: true)
        XCTAssertEqual(feature.practice.receive("Hola"), .verified)

        feature.settingsWindowClosed()

        XCTAssertEqual(feature.practice.text, "")
        XCTAssertFalse(feature.practice.isArmed)
    }

    func testTurningDictationOffHidesThePracticeFieldAndForgetsItsWords() throws {
        let defaults = makeDefaults()
        defaults.set(true, forKey: DictationController.defaultsKey)
        let feature = try makeFeature(defaults: defaults)
        feature.settingsWindowChanged(isKey: true)
        XCTAssertEqual(feature.practice.receive("Hola"), .verified)

        feature.setEnabled(false)

        XCTAssertFalse(feature.practiceIsShown)
        XCTAssertEqual(feature.practice.text, "")
    }

    func testEverySessionWritesToTheTimingLogOnlyWhenTheLaunchAsks() throws {
        XCTAssertNil(try makeFeature().unroutedDependencies().timingLog)
        let logged = try makeFeature(arguments: ["-dictation-timing-log", "/private/tmp/secreteo-timing.jsonl"])
        XCTAssertEqual(logged.timingLog?.url.path, "/private/tmp/secreteo-timing.jsonl")
        XCTAssertNotNil(logged.unroutedDependencies().timingLog)
        XCTAssertNotNil(logged.makeDictationSessionDependencies().timingLog, "Practice and rewrite routes keep it")
    }

    func testADisposableLaunchPracticesWithNoModel() throws {
        let feature = try DictationFeature(usesTemporaryStore: true, arguments: [], defaults: makeDefaults())

        XCTAssertTrue(feature.canPractice)
    }

    func testAFailedDetectorDownloadIsShownAndCanBeRetried() async throws {
        let system = System()
        system.verified.withLock { $0 = [] }
        system.failsToInstall.withLock { $0 = [.speechDetector] }
        let feature = try makeFeature(system)

        feature.downloadModel()
        await waitUntil { feature.modelState == .failed }
        await feature.refreshReadiness()
        XCTAssertEqual(feature.modelState, .failed)
        XCTAssertTrue(feature.readiness.modelIsReady.withLock { $0 }, "Dictation still works without it")

        system.failsToInstall.withLock { $0 = [] }
        feature.downloadModel()
        await waitUntil { feature.modelState == .ready }
        XCTAssertEqual(system.installed.withLock { $0 }, [.speech, .speechDetector], "A verified part is not fetched again")
    }

    func testADownloadShowsItsShareOfTheBytesUntilItEnds() async throws {
        let system = System()
        system.verified.withLock { $0 = [] }
        let (gate, release) = AsyncStream<Void>.makeStream()
        system.installGate.withLock { $0 = gate }
        let feature = try makeFeature(system)

        feature.downloadModel()

        await waitUntil { feature.modelDownloadFraction == 0.25 }
        XCTAssertEqual(feature.modelState, .downloading)
        system.installGate.withLock { $0 = nil }
        release.yield()
        await waitUntil { feature.modelState == .ready }
        XCTAssertNil(feature.modelDownloadFraction, "A finished download leaves no bar behind")
    }

    func testAReportFromAnEarlierInstallIsDropped() async throws {
        let system = System()
        system.verified.withLock { $0 = [] }
        let (gate, release) = AsyncStream<Void>.makeStream()
        system.installGate.withLock { $0 = gate }
        system.failsToInstall.withLock { $0 = [.speech] }
        let feature = try makeFeature(system)
        feature.downloadModel()
        await waitUntil { feature.modelDownloadFraction == 0.25 }
        let earlier = feature.modelInstallGeneration
        release.yield()
        await waitUntil { feature.modelState == .failed }
        feature.downloadModel()
        await waitUntil { feature.modelInstallGeneration == earlier + 1 }

        feature.modelDownloaded(0.9, generation: earlier)

        XCTAssertNotEqual(feature.modelDownloadFraction, 0.9)
        system.installGate.withLock { $0 = nil }
        release.yield()
    }

    func testSettingsAndOnboardingShareOneInstall() async throws {
        let system = System()
        system.verified.withLock { $0 = [] }
        let feature = try makeFeature(system)

        feature.downloadModel()
        // The double has no real model to load, so only the install is under test.
        _ = try? await feature.prepareSpeechModel(attempt: 1)
        await waitUntil { feature.modelState == .ready }

        XCTAssertEqual(system.installed.withLock { $0 }, [.speech, .speechDetector])
    }

    func testAFailedSpeechDownloadLeavesDictationNotReady() async throws {
        let system = System()
        system.verified.withLock { $0 = [] }
        system.failsToInstall.withLock { $0 = [.speech] }
        let feature = try makeFeature(system)
        feature.downloadModel()
        await waitUntil { feature.modelState == .failed }
        await feature.refreshReadiness()
        XCTAssertEqual(system.installed.withLock { $0 }, [])
        XCTAssertFalse(feature.readiness.modelIsReady.withLock { $0 })
    }

    func testAModelHashedOnAnEarlierLaunchIsReadyBeforeThisLaunchsHashEnds() async throws {
        let system = System()
        system.remembered.withLock { $0 = [.speech, .speechDetector] }
        let (gate, release) = AsyncStream.makeStream(of: Void.self)
        system.modelGate.withLock { $0 = gate }
        let feature = try makeFeature(system)
        XCTAssertFalse(feature.readiness.modelIsReady.withLock { $0 })

        feature.start()
        await waitUntil { feature.modelState == .ready }
        XCTAssertTrue(feature.readiness.modelIsReady.withLock { $0 })
        release.finish()
    }

    func testABadHashTakesBackARememberedModelAndForgetsIt() async throws {
        let system = System()
        system.remembered.withLock { $0 = [.speech, .speechDetector] }
        system.verified.withLock { $0 = [] }
        let feature = try makeFeature(system)

        feature.start()
        await waitUntil { system.remembered.withLock { $0.isEmpty } }
        XCTAssertEqual(feature.modelState, .missing)
        XCTAssertFalse(feature.readiness.modelIsReady.withLock { $0 })
    }

    func testARememberedDetectorAloneShowsNothing() async throws {
        let system = System()
        system.remembered.withLock { $0 = [.speechDetector] }
        let (gate, release) = AsyncStream.makeStream(of: Void.self)
        system.modelGate.withLock { $0 = gate }
        let feature = try makeFeature(system)
        feature.start()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(feature.modelState, .missing)
        XCTAssertFalse(feature.readiness.modelIsReady.withLock { $0 })
        release.finish()
    }

    func testACorruptOwnershipFileOffersResetAndThenDictationCanBeTaken() async throws {
        let defaults = makeDefaults()
        defaults.set(true, forKey: DictationController.defaultsKey)
        let feature = try makeFeature(defaults: defaults, arguments: ["-seed-dictation-corrupt-ownership"])
        feature.start()
        await waitUntil { feature.canResetOwnership }
        XCTAssertFalse(feature.canDictate)
        XCTAssertFalse(feature.canTakeOwnership)

        feature.resetOwnership()
        await waitUntil { feature.canTakeOwnership }
        XCTAssertFalse(feature.canResetOwnership)
        XCTAssertFalse(feature.lastResetFailed)
    }

    func testResetIsNotOfferedForAnyOtherRefusal() async throws {
        let defaults = makeDefaults()
        defaults.set(true, forKey: DictationController.defaultsKey)
        let legacy = try makeFeature(defaults: defaults, arguments: ["-seed-dictation-legacy-peer"])
        legacy.start()
        await waitUntil { legacy.unavailableMessage != nil }
        XCTAssertFalse(legacy.canResetOwnership)
        XCTAssertFalse(try makeFeature().canResetOwnership)
    }

    func testAResetThatCouldNotRunIsShown() throws {
        let feature = try makeFeature()
        for change in [OwnershipChange.busy, .failed] {
            feature.recordReset(change)
            XCTAssertTrue(feature.lastResetFailed)
            feature.recordReset(.changed(generation: 1))
            XCTAssertFalse(feature.lastResetFailed)
        }
        feature.recordReset(.noChange)
        XCTAssertFalse(feature.lastResetFailed, "Another app's reset fixed the file just the same")
    }

    func testStartingCollectsUnusedModels() async throws {
        let system = System()
        let feature = try makeFeature(system)

        feature.start()

        await waitUntil { system.collections.withLock { $0 } > 0 }
    }

    func testOnboardingLoadsAnInstalledModelInsteadOfCallingItReady() async throws {
        let system = System()
        let feature = try makeFeature(system)

        do {
            try await feature.prepareSpeechModel(attempt: 1)
            XCTFail("The scratch store holds no model, so only a tried load can fail here")
        } catch {
            XCTAssertTrue(error is DictationFeatureError)
            XCTAssertEqual(OnboardingModelPreparation.Failure.classify(error), .unavailable)
        }
        XCTAssertEqual(system.installed.withLock { $0 }, [], "Installed files are not fetched again")
        XCTAssertFalse(feature.warmEngine.isHoldingModel)
    }

    func testOnboardingInstallsOnlyWhatIsMissing() async throws {
        let system = System()
        system.verified.withLock { $0 = [.speech] }
        let feature = try makeFeature(system)

        _ = try? await feature.prepareSpeechModel(attempt: 1)

        XCTAssertEqual(system.installed.withLock { $0 }, [.speechDetector])
        XCTAssertEqual(feature.modelState, .ready)
    }

    func testAFailedOnboardingInstallIsShownAsFailed() async throws {
        let system = System()
        system.verified.withLock { $0 = [] }
        system.failsToInstall.withLock { $0 = [.speech] }
        let feature = try makeFeature(system)

        do {
            try await feature.prepareSpeechModel(attempt: 1)
            XCTFail("The install fails")
        } catch {
            XCTAssertFalse(error is DictationFeatureError, "No load is tried without the files")
        }
        XCTAssertEqual(feature.modelState, .failed)
        XCTAssertEqual(system.installed.withLock { $0 }, [])
    }

    func testADisposableLaunchPreparesAtOnceOrRecoversOnTheSecondAttempt() async throws {
        let plain = try DictationFeature(
            usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: makeDefaults())
        try await plain.prepareSpeechModel(attempt: 1)

        let feature = try DictationFeature(
            usesTemporaryStore: true, arguments: ["-use-temp-store", "-simulate-onboarding-model-recovery"],
            defaults: makeDefaults())
        let preparation = OnboardingModelPreparation()
        await preparation.prepare { try await feature.prepareSpeechModel(attempt: preparation.attempt) }
        XCTAssertEqual(preparation.phase, .failed(.network))
        await preparation.prepare { try await feature.prepareSpeechModel(attempt: preparation.attempt) }
        XCTAssertEqual(preparation.phase, .ready)
        XCTAssertEqual(feature.modelState, .missing, "The fixture never touches a model")
    }

    func testTheRecoveryFixtureNeverStandsInForRealModels() async throws {
        let system = System()
        let feature = try makeFeature(system, arguments: ["-use-temp-store", "-simulate-onboarding-model-recovery"])

        do {
            try await feature.prepareSpeechModel(attempt: 1)
            XCTFail("The real path tries a load")
        } catch {
            XCTAssertTrue(error is DictationFeatureError)
        }
    }

    func testAPermissionRowNoticesAccessibilityGrantedInSystemSettings() async throws {
        let system = System()
        let feature = try makeFeature(system)
        XCTAssertFalse(feature.accessibilityIsGranted)

        system.accessibility.withLock { $0 = true }
        await feature.refreshPermissionsIfChanged()

        XCTAssertTrue(feature.accessibilityIsGranted)
    }

    func testTheOnboardingWindowHoldsThePracticeFieldLikeSettings() throws {
        let feature = try makeFeature()
        let onboarding = UUID()

        feature.practiceWindowChanged(onboarding, isKey: true)
        XCTAssertTrue(feature.practice.isArmed)
        feature.practiceWindowChanged(onboarding, isKey: false)
        XCTAssertFalse(feature.practice.isArmed)
        XCTAssertEqual(feature.practice.receive("Hola"), .verified)

        feature.settingsWindowChanged(isKey: true)
        feature.practiceWindowClosed(onboarding)
        XCTAssertEqual(feature.practice.text, "Hola", "Settings still shows the words")
        feature.settingsWindowClosed()
        XCTAssertEqual(feature.practice.text, "")
        XCTAssertFalse(feature.practice.isArmed)
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition())
    }
}

@MainActor
final class VerifiedModelRecordTests: XCTestCase {
    private func makeScratch() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("VerifiedModelRecordTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func manifest(pinning digit: String = "0") -> ModelManifest {
        ModelManifest(
            id: "test", displayName: "Test", resolveBase: URL(string: "https://example.invalid")!, revision: "a",
            artifacts: [ModelArtifact(path: "nested/model.bin", sha256: String(repeating: digit, count: 64), sizeBytes: 1)],
            minimumRAMGB: 1, license: "MIT")
    }

    func testAnyChangeToTheFilesChangesTheRecord() throws {
        let directory = try makeScratch()
        let file = directory.appendingPathComponent("nested/model.bin")
        XCTAssertNil(VerifiedModelRecord.fingerprint(of: manifest(), in: directory), "Nothing there yet")
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("a".utf8).write(to: file)

        let original = try XCTUnwrap(VerifiedModelRecord.fingerprint(of: manifest(), in: directory))
        XCTAssertEqual(VerifiedModelRecord.fingerprint(of: manifest(), in: directory), original)
        XCTAssertNotEqual(VerifiedModelRecord.fingerprint(of: manifest(pinning: "1"), in: directory), original)

        let handle = try FileHandle(forWritingTo: file)
        try handle.write(contentsOf: Data("b".utf8))
        try handle.close()
        let edited = try XCTUnwrap(VerifiedModelRecord.fingerprint(of: manifest(), in: directory))
        XCTAssertNotEqual(edited, original, "Same size, new bytes")

        // Moves only the change time, which is the one stamp a tool cannot set back.
        XCTAssertEqual(setxattr(file.path, "com.example.test", "a", 1, 0, 0), 0)
        let touched = try XCTUnwrap(VerifiedModelRecord.fingerprint(of: manifest(), in: directory))
        XCTAssertNotEqual(touched, edited)

        try Data().write(to: directory.appendingPathComponent("nested/added"))
        XCTAssertNotEqual(VerifiedModelRecord.fingerprint(of: manifest(), in: directory), touched, "An added entry")

        try FileManager.default.removeItem(at: file)
        XCTAssertNil(VerifiedModelRecord.fingerprint(of: manifest(), in: directory))
    }

    private func scratchDefaults() -> UserDefaults { scratchDefaults("VerifiedModelRecordTests") }

    func testCollectingRetiresAClaimOnAModelNoLongerPinned() async throws {
        let scratch = try makeScratch()
        let consumer = StoreConsumer(bundleID: "com.example.test", displayName: "Test")
        let store = try LocalModelStore(location: .directory(scratch), consumer: consumer)
        let version = scratch.appendingPathComponent("v1.noindex")
        let model = version.appendingPathComponent("models/old@rev-digest/payload")
        let claim = version.appendingPathComponent("claims/old@rev-digest/\(consumer.bundleID).json")
        try FileManager.default.createDirectory(at: model, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: claim.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("""
        {"consumer":"\(consumer.bundleID)","displayName":"Test",\
        "firstClaimedAt":"2026-11-02T12:00:00Z","lastUsedAt":"2026-11-02T12:00:00Z"}
        """.utf8).write(to: claim)
        let models = DictationModels.live(store: store, defaults: scratchDefaults(), seedRoot: try makeScratch())

        await models.collectUnused()

        let written = try JSONSerialization.jsonObject(with: Data(contentsOf: claim)) as? [String: Any]
        XCTAssertTrue(written?["retiredAt"] is String)
        XCTAssertTrue(FileManager.default.fileExists(atPath: model.path), "A retired claim keeps protecting the model")
    }

    func testCollectingClearsAModelNobodyClaims() async throws {
        let scratch = try makeScratch()
        let store = try LocalModelStore(
            location: .directory(scratch),
            consumer: StoreConsumer(bundleID: "com.example.test", displayName: "Test"))
        let model = scratch.appendingPathComponent("v1.noindex/models/old@rev-digest/payload")
        try FileManager.default.createDirectory(at: model, withIntermediateDirectories: true)
        let models = DictationModels.live(store: store, defaults: scratchDefaults(), seedRoot: try makeScratch())

        await models.collectUnused()

        XCTAssertFalse(FileManager.default.fileExists(atPath: model.path))
    }

    func testCollectingCreatesNothingWhenNoStoreExists() async throws {
        let scratch = try makeScratch().appendingPathComponent("never-created")
        let store = try LocalModelStore(
            location: .directory(scratch),
            consumer: StoreConsumer(bundleID: "com.example.test", displayName: "Test"))
        let models = DictationModels.live(store: store, defaults: scratchDefaults(), seedRoot: try makeScratch())

        await models.collectUnused()

        XCTAssertFalse(FileManager.default.fileExists(atPath: scratch.path))
    }

    func testTheLiveModelsRememberBetweenLaunchesOnlyWhatStaysUnchanged() async throws {
        let defaults = scratchDefaults()
        let store = try LocalModelStore(
            location: .directory(try makeScratch()),
            consumer: StoreConsumer(bundleID: "com.example.test", displayName: "Test"))
        let models = DictationModels.live(store: store, defaults: defaults, seedRoot: try makeScratch())
        let directory = try await store.directory(for: ModelCatalog.sileroVAD)
        for artifact in ModelCatalog.sileroVAD.artifacts {
            let file = directory.appendingPathComponent(artifact.path)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("a".utf8).write(to: file)
        }

        let wasVerifiedBefore = await models.wasVerified(.speechDetector)
        XCTAssertFalse(wasVerifiedBefore)
        await models.remember(.speechDetector, true)
        let wasVerified = await models.wasVerified(.speechDetector)
        XCTAssertTrue(wasVerified)
        let isVerified = await models.isVerified(.speechDetector)
        XCTAssertFalse(isVerified, "The record says nothing to a real hash")

        let otherLaunch = DictationModels.live(store: store, defaults: defaults, seedRoot: try makeScratch())
        let otherLaunchRemembers = await otherLaunch.wasVerified(.speechDetector)
        XCTAssertTrue(otherLaunchRemembers)

        await models.remember(.speechDetector, false)
        let forgotten = await models.wasVerified(.speechDetector)
        XCTAssertFalse(forgotten)

        await models.remember(.speechDetector, true)
        let file = directory.appendingPathComponent(try XCTUnwrap(ModelCatalog.sileroVAD.artifacts.first).path)
        try Data("b".utf8).write(to: file)
        let wasVerifiedAfterEdit = await models.wasVerified(.speechDetector)
        XCTAssertFalse(wasVerifiedAfterEdit)
    }

    func testEachPartSeedsFromItsPortavozFolder() throws {
        let root = try makeScratch()

        XCTAssertEqual(
            DictationModels.Part.speech.seed(in: root).standardizedFileURL.path,
            root.appendingPathComponent("parakeet-tdt-0.6b-v3").standardizedFileURL.path)
        XCTAssertEqual(
            DictationModels.Part.speechDetector.seed(in: root).standardizedFileURL.path,
            root.appendingPathComponent("silero-vad-coreml").standardizedFileURL.path)
        XCTAssertEqual(
            DictationModels.portavozModels.standardizedFileURL.path,
            URL.applicationSupportDirectory.appendingPathComponent("Portavoz/Models").standardizedFileURL.path)
    }

    func testInstallingLeavesTheSeedAsItWas() async throws {
        let seedRoot = try makeScratch()
        let artifact = try XCTUnwrap(ModelCatalog.sileroVAD.artifacts.first)
        let seeded = DictationModels.Part.speechDetector.seed(in: seedRoot).appendingPathComponent(artifact.path)
        try FileManager.default.createDirectory(
            at: seeded.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not the model".utf8).write(to: seeded)
        let models = DictationModels.live(store: try offlineStore(), defaults: scratchDefaults(), seedRoot: seedRoot)

        let installed: Void? = try? await models.install(.speechDetector) { _ in }

        XCTAssertNil(installed, "A seed that does not hash right is not the model")
        XCTAssertFalse(models.wasCopiedFromPortavoz(.speechDetector))
        XCTAssertEqual(try Data(contentsOf: seeded), Data("not the model".utf8))
    }

    func testInstallingOfflineTakesTheFilesFromTheSeed() async throws {
        let seedRoot = try makeScratch()
        let bytes = Data("model".utf8)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let pinned = ModelManifest(
            id: "seeded", displayName: "Seeded", resolveBase: URL(string: "https://example.invalid")!, revision: "a",
            artifacts: [ModelArtifact(path: "nested/model.bin", sha256: digest, sizeBytes: bytes.count)],
            minimumRAMGB: 1, license: "MIT")
        let seeded = DictationModels.Part.speechDetector.seed(in: seedRoot).appendingPathComponent("nested/model.bin")
        try FileManager.default.createDirectory(
            at: seeded.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: seeded)
        let models = DictationModels.live(
            store: try offlineStore(), defaults: scratchDefaults(), seedRoot: seedRoot, manifests: { _ in pinned })

        let comes = await models.comesFromPortavoz(.speechDetector)
        XCTAssertTrue(comes, "Known before the install, so the wait is called a copy")
        try await models.install(.speechDetector) { _ in }

        let isVerified = await models.isVerified(.speechDetector)
        XCTAssertTrue(isVerified, "Installed with no network, so from the seed")
        let again = await models.comesFromPortavoz(.speechDetector)
        XCTAssertFalse(again, "Installed files come first from then on")
        XCTAssertTrue(models.wasCopiedFromPortavoz(.speechDetector))
        XCTAssertFalse(models.wasCopiedFromPortavoz(.speech), "Only the part that was copied")
        XCTAssertEqual(try Data(contentsOf: seeded), bytes)
    }

    func testFilesTheStoreAlreadyKeptAreNotCalledACopy() async throws {
        let bytes = Data("model".utf8)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let pinned = ModelManifest(
            id: "kept", displayName: "Kept", resolveBase: URL(string: "https://example.invalid")!, revision: "a",
            artifacts: [ModelArtifact(path: "nested/model.bin", sha256: digest, sizeBytes: bytes.count)],
            minimumRAMGB: 1, license: "MIT")
        for seedBytes in [Data("not the model".utf8), bytes] {
            let seedRoot = try makeScratch()
            let seeded = DictationModels.Part.speechDetector.seed(in: seedRoot)
                .appendingPathComponent("nested/model.bin")
            try FileManager.default.createDirectory(
                at: seeded.deletingLastPathComponent(), withIntermediateDirectories: true)
            try seedBytes.write(to: seeded)
            let store = try offlineStore()
            // A download the store kept from an interrupted install, in its documented place.
            let version = try await store.directory(for: pinned)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let kept = version.appendingPathComponent("partial/\(pinned.shelfKey)/\(digest)")
            try FileManager.default.createDirectory(
                at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: kept)
            let models = DictationModels.live(
                store: store, defaults: scratchDefaults(), seedRoot: seedRoot, manifests: { _ in pinned })

            let comes = await models.comesFromPortavoz(.speechDetector)
            XCTAssertFalse(comes)
            try await models.install(.speechDetector) { _ in }

            let isVerified = await models.isVerified(.speechDetector)
            XCTAssertTrue(isVerified, "Installed with no network, from the kept download")
            XCTAssertFalse(models.wasCopiedFromPortavoz(.speechDetector), "seed of \(seedBytes.count) bytes")
        }
    }

    private func offlineStore() throws -> LocalModelStore {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OfflineURLProtocol.self]
        return try LocalModelStore(
            location: .directory(try makeScratch()),
            consumer: StoreConsumer(bundleID: "com.example.test", displayName: "Test"),
            session: URLSession(configuration: configuration))
    }
}

/// Fails every request, so a test can never download a model.
private final class OfflineURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}

@MainActor
final class WarmModelTests: XCTestCase {
    private struct Model: Sendable {}

    func testALoadThatEndsAfterOwnershipMovedIsNotKept() async throws {
        let mayKeep = Mutex(true)
        let loading = Mutex(false)
        let (gate, release) = AsyncStream.makeStream(of: Void.self)
        let warm = WarmModel<Model>(mayKeep: { mayKeep.withLock { $0 } }, load: {
            loading.withLock { $0 = true }
            for await _ in gate { break }
            return Model()
        })
        let acquired = Task { try await warm.acquire() }
        // Ownership must move while the load is running, not before it starts.
        guard await TestPolling.until({ loading.withLock { $0 } }) else {
            release.finish()
            return XCTFail("The load never started")
        }
        mayKeep.withLock { $0 = false }
        warm.release()
        release.finish()
        _ = try await acquired.value
        XCTAssertFalse(warm.isHoldingModel, "Two apps must not each keep a model warm")
    }

    func testALoadStartedBeforeAReleaseIsNotKeptOrShared() async throws {
        let loads = Mutex(0)
        let (gate, release) = AsyncStream.makeStream(of: Void.self)
        let warm = WarmModel<Model>(mayKeep: { true }, load: {
            let load = loads.withLock { $0 += 1; return $0 }
            if load == 1 { for await _ in gate { break } }
            return Model()
        })
        let earlier = Task { try await warm.acquire() }
        // The release must land after load 1 starts, or the next acquire becomes load 1 and waits on the gate.
        guard await TestPolling.until({ loads.withLock { $0 } == 1 }) else {
            release.finish()
            return XCTFail("The first load never started")
        }

        warm.release()
        _ = try await warm.acquire()
        release.finish()
        _ = try await earlier.value

        XCTAssertEqual(loads.withLock { $0 }, 2, "The acquire after the release loads afresh")
        warm.release()
        XCTAssertFalse(warm.isHoldingModel)
        _ = try await warm.acquire()
        XCTAssertEqual(loads.withLock { $0 }, 3)
    }

    func testAModelIsReusedAndGivenBackWhenIdle() async throws {
        let loads = Mutex(0)
        let warm = WarmModel<Model>(idleLimit: { .milliseconds(10) }, mayKeep: { true }, load: {
            loads.withLock { $0 += 1 }
            return Model()
        })
        _ = try await warm.acquire()
        _ = try await warm.acquire()
        XCTAssertEqual(loads.withLock { $0 }, 1)
        XCTAssertTrue(warm.isHoldingModel)

        warm.releaseWhenIdle()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(warm.isHoldingModel, "The other user still has it")

        warm.releaseWhenIdle()
        await waitForRelease(of: warm)
        XCTAssertFalse(warm.isHoldingModel)
    }

    func testAShorterLimitAppliesToAModelAlreadyWaiting() async throws {
        let limit = Mutex(Duration.seconds(3_600))
        let warm = WarmModel<Model>(idleLimit: { limit.withLock { $0 } }, mayKeep: { true }, load: { Model() })
        _ = try await warm.acquire()
        warm.releaseWhenIdle()

        limit.withLock { $0 = .milliseconds(10) }
        warm.idleLimitChanged()

        await waitForRelease(of: warm)
        XCTAssertFalse(warm.isHoldingModel)
    }

    func testAFailedLoadLeavesAModelFreeToBeGivenBack() async throws {
        let fails = Mutex(false)
        let warm = WarmModel<Model>(idleLimit: { .milliseconds(10) }, mayKeep: { true }, load: {
            if fails.withLock({ $0 }) { throw CancellationError() }
            return Model()
        })
        _ = try await warm.acquire()
        warm.release()
        fails.withLock { $0 = true }

        _ = try? await warm.acquire()
        fails.withLock { $0 = false }
        warm.releaseWhenIdle()
        _ = try await warm.acquire()
        warm.releaseWhenIdle()

        await waitForRelease(of: warm)
        XCTAssertFalse(warm.isHoldingModel)
    }

    private func waitForRelease(of warm: WarmModel<Model>) async {
        for _ in 0..<200 where warm.isHoldingModel {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}
