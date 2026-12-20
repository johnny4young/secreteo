import Carbon.HIToolbox
import CoreGraphics
import Foundation
import LiveSpeech
import SpeechCore
import Synchronization
import XCTest

@testable import DictationSession

@MainActor
extension DictationControllerTests {
    func testAHeldKeyControlsOnlyTheDictationItStarted() async {
        for text in ["Envía el informe.", "Send the report."] {
            let harness = DictationControllerHarness(text: text)
            defer { harness.controller.cancel() }
            let start = { harness.controller.toggle(using: harness.dependencies) }

            start()
            let tapped = await awaitEventually { harness.controller.partialText == text }
            XCTAssertTrue(tapped)
            harness.now = harness.now.addingTimeInterval(1)
            harness.controller.handleModifier(.press, start: start)
            harness.controller.handleModifier(.release, start: start)
            try? await Task.sleep(for: .milliseconds(600))
            XCTAssertTrue(harness.insertions.isEmpty, "Fn during a tap-started dictation leaves it running")
            XCTAssertTrue(harness.controller.isActive)

            let owned = DictationControllerHarness(text: text)
            defer { owned.controller.cancel() }
            let startOwned = { owned.controller.toggle(using: owned.dependencies) }
            owned.controller.handleModifier(.press, start: startOwned)
            let held = await awaitEventually { owned.controller.partialText == text }
            XCTAssertTrue(held)
            owned.now = owned.now.addingTimeInterval(1)
            owned.controller.handleModifier(.release, start: startOwned)
            let delivered = await awaitEventually { owned.insertions == [text] }
            XCTAssertTrue(delivered, "releasing the key that started the dictation delivers it")
        }
    }

    func testDoubleTapStartsHandsFreeDictationAndAQuickTapAfterTheStopStartsNothing() async {
        let harness = DictationControllerHarness(text: "Dictado largo sin manos.")
        defer { harness.controller.cancel() }
        let toggle: @MainActor @Sendable () -> Void = {
            harness.controller.toggle(using: harness.dependencies)
        }
        let t0 = ContinuousClock.now

        // Single taps while idle never start dictation.
        harness.controller.handleModifierTap(at: t0, isDoubleTap: false, toggle: toggle)
        harness.controller.handleModifierTap(at: t0 + .milliseconds(400), isDoubleTap: false, toggle: toggle)
        XCTAssertFalse(harness.controller.isActive)

        // A double tap latches a hands-free session (ownsSession == false).
        let t2 = t0 + .seconds(2)
        harness.controller.handleModifierTap(at: t2, isDoubleTap: true, toggle: toggle)
        XCTAssertTrue(harness.controller.isActive)
        XCTAssertFalse(harness.controller.modifierTrigger.ownsSession)
        XCTAssertEqual(harness.controller.modifierTrigger.latchedSessionID, harness.controller.activeSessionID)

        // A third tap or a key bounce right after the double tap keeps the new session.
        harness.controller.handleModifierTap(at: t2 + .milliseconds(120), isDoubleTap: false, toggle: toggle)
        XCTAssertTrue(harness.controller.isActive)
        XCTAssertEqual(harness.controller.modifierTrigger.latchedSessionID, harness.controller.activeSessionID)

        let ready = await awaitEventually { harness.controller.partialText == harness.text }
        XCTAssertTrue(ready)
        harness.now = harness.now.addingTimeInterval(1)

        // The next isolated tap stops and delivers the latched session.
        let stopAt = t2 + .seconds(2)
        harness.controller.handleModifierTap(at: stopAt, isDoubleTap: false, toggle: toggle)
        let delivered = await awaitEventually { harness.insertions == [harness.text] && !harness.controller.isActive }
        XCTAssertTrue(delivered)
        XCTAssertNil(harness.controller.modifierTrigger.latchedSessionID)

        // A second tap right after the stop pairs into a double tap but must not reopen dictation.
        harness.controller.handleModifierTap(at: stopAt + .milliseconds(120), isDoubleTap: true, toggle: toggle)
        XCTAssertFalse(harness.controller.isActive)
    }

    func testLatchedSessionIgnoresHoldChordAndPostReleaseTapThenStopsOnIsolatedTap() async {
        let harness = DictationControllerHarness(text: "Revisión completa del PR.")
        defer { harness.controller.cancel() }
        let toggle: @MainActor @Sendable () -> Void = {
            harness.controller.toggle(using: harness.dependencies)
        }
        let t0 = ContinuousClock.now

        harness.controller.handleModifierTap(at: t0 + .milliseconds(100), isDoubleTap: true, toggle: toggle)
        let ready = await awaitEventually { harness.controller.partialText == harness.text }
        XCTAssertTrue(ready)
        XCTAssertFalse(harness.controller.modifierTrigger.ownsSession)

        // Hold + another key (onChord) while latched (ownsSession == false) is ignored and never cancels.
        let tChordHold = t0 + .seconds(1)
        harness.controller.handleModifier(.press, at: tChordHold, start: toggle)
        harness.controller.handleModifierChord(at: tChordHold + .milliseconds(80))
        XCTAssertTrue(harness.controller.isActive)
        XCTAssertTrue(harness.insertions.isEmpty)

        // Hold + release + a tap 100 ms later does not stop the latched session (only one tap followed a hold).
        let tHold = t0 + .seconds(2)
        let tRelease = tHold + .milliseconds(350)
        harness.controller.handleModifier(.press, at: tHold, start: toggle)
        harness.controller.handleModifier(.release, at: tRelease, start: toggle)
        harness.controller.handleModifierTap(at: tRelease + .milliseconds(100), isDoubleTap: false, toggle: toggle)
        XCTAssertTrue(harness.controller.isActive)
        XCTAssertTrue(harness.insertions.isEmpty)

        // An isolated tap later (> 300 ms after release) stops and delivers the latched session.
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.handleModifierTap(at: tRelease + .milliseconds(450), isDoubleTap: false, toggle: toggle)
        let delivered = await awaitEventually { harness.insertions == [harness.text] }
        XCTAssertTrue(delivered)
    }

    func testExternalStopClearsLatchedStateAndTurningKeyOffPreservesDoubleTapPreference() async {
        let harness = DictationControllerHarness(text: "Listo para enviar.")
        defer { harness.controller.cancel() }
        let toggle: @MainActor @Sendable () -> Void = {
            harness.controller.toggle(using: harness.dependencies)
        }
        let t0 = ContinuousClock.now

        // Ending a latched session externally (Escape / cancel) leaves no stale state for hold-to-talk.
        harness.controller.handleModifierTap(at: t0 + .milliseconds(90), isDoubleTap: true, toggle: toggle)
        XCTAssertTrue(harness.controller.isActive)
        harness.controller.cancel()
        XCTAssertNil(harness.controller.modifierTrigger.latchedSessionID)

        harness.controller.handleModifier(.press, at: t0 + .seconds(1), start: toggle)
        let held = await awaitEventually { harness.controller.partialText == harness.text }
        XCTAssertTrue(held)
        XCTAssertTrue(harness.controller.modifierTrigger.ownsSession)
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.handleModifier(.release, at: t0 + .seconds(2), start: toggle)
        let delivered = await awaitEventually { harness.insertions == [harness.text] }
        XCTAssertTrue(delivered)

        // Turning the modifier key Off hides double-tap without wiping its saved preference.
        let suite = ScratchDefaults("modifier-double-tap-pref")
        defer { suite.remove() }
        let defaults = suite.defaults
        defaults.set(true, forKey: DictationController.defaultsKey)
        defaults.set(ModifierKeySetting.function.rawValue, forKey: ModifierKeySetting.defaultsKey)
        defaults.set(true, forKey: ModifierKeySetting.doubleTapDefaultsKey)

        let armed = DictationController.resolvedModifierConfiguration(triggersMayArm: true, in: defaults)
        XCTAssertEqual(armed.setting, .function)
        XCTAssertTrue(armed.allowsDoubleTap)

        defaults.set(ModifierKeySetting.off.rawValue, forKey: ModifierKeySetting.defaultsKey)
        let hidden = DictationController.resolvedModifierConfiguration(triggersMayArm: true, in: defaults)
        XCTAssertEqual(hidden.setting, .off)
        XCTAssertFalse(hidden.allowsDoubleTap)
        XCTAssertTrue(ModifierKeySetting.doubleTapEnabled(in: defaults), "saved preference stays intact while Off")

        defaults.set(ModifierKeySetting.rightOption.rawValue, forKey: ModifierKeySetting.defaultsKey)
        let restored = DictationController.resolvedModifierConfiguration(triggersMayArm: true, in: defaults)
        XCTAssertEqual(restored.setting, .rightOption)
        XCTAssertTrue(restored.allowsDoubleTap, "selecting a key again restores the saved double-tap preference")
    }

    func testRouterToControllerTimestampsSurviveMainQueueStallAndNoOpStopKeepsLatch() async {
        let harness = DictationControllerHarness(text: "Sin falsos positivos.")
        defer { harness.controller.cancel() }
        let toggle: @MainActor @Sendable () -> Void = {
            harness.controller.toggle(using: harness.dependencies)
        }
        let clock = Mutex(ContinuousClock.now)
        let delivery = DispatchQueue(label: "test.router-to-controller")
        let router = ModifierKeyTapRouter(
            setting: .rightOption,
            allowsDoubleTap: true,
            timing: ModifierKeyTapRouter.Timing(
                startDelay: .milliseconds(80),
                doubleTapWindow: .milliseconds(300),
                now: { clock.withLock { $0 } }),
            deliveryQueue: delivery,
            callbacks: ModifierKeyTapRouter.Callbacks(
                onPress: { _ in },
                onRelease: { _ in },
                onChord: { _ in },
                onTap: { instant, isDoubleTap in
                    Task { @MainActor in
                        harness.controller.handleModifierTap(at: instant, isDoubleTap: isDoubleTap, toggle: toggle)
                    }
                }))
        defer { router.invalidate() }
        let rightOpt = CGEventFlags.maskAlternate.rawValue | ModifierKeySetting.rightOption.flag

        // Tap 1 at t=20 ms, main delivery stalled until t=250 ms, typing at t=330 ms (> 300 ms after tap 1),
        // then single tap at t=400 ms (380 ms after tap 1) must NOT false-latch.
        delivery.suspend()
        _ = router.handleEvent(type: .flagsChanged, keyCode: Int64(kVK_RightOption), flags: rightOpt)
        clock.withLock { $0 += .milliseconds(20) }
        _ = router.handleEvent(type: .flagsChanged, keyCode: Int64(kVK_RightOption), flags: 0)
        clock.withLock { $0 += .milliseconds(230) }
        delivery.resume()
        delivery.sync {}
        try? await Task.sleep(for: .milliseconds(20))

        clock.withLock { $0 += .milliseconds(80) }
        _ = router.handleEvent(type: .keyDown, keyCode: Int64(kVK_ANSI_A), flags: 0)
        clock.withLock { $0 += .milliseconds(50) }
        _ = router.handleEvent(type: .flagsChanged, keyCode: Int64(kVK_RightOption), flags: rightOpt)
        clock.withLock { $0 += .milliseconds(20) }
        _ = router.handleEvent(type: .flagsChanged, keyCode: Int64(kVK_RightOption), flags: 0)
        delivery.sync {}
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertFalse(harness.controller.isActive, "stalled tap 1 must not pair with a tap 380 ms later")

        // Another tap 100 ms later DOES pair with the t=400 ms tap and latches.
        clock.withLock { $0 += .milliseconds(80) }
        _ = router.handleEvent(type: .flagsChanged, keyCode: Int64(kVK_RightOption), flags: rightOpt)
        clock.withLock { $0 += .milliseconds(20) }
        _ = router.handleEvent(type: .flagsChanged, keyCode: Int64(kVK_RightOption), flags: 0)
        delivery.sync {}
        let active = await awaitEventually { harness.controller.partialText == harness.text }
        XCTAssertTrue(active)

        // If a stop callback declines to stop while the session stays active, latchedSessionID survives.
        let stopAt = clock.withLock { $0 + .seconds(1) }
        harness.controller.handleModifierTap(at: stopAt, isDoubleTap: false, toggle: {})
        XCTAssertEqual(harness.controller.modifierTrigger.latchedSessionID, harness.controller.activeSessionID)

        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.handleModifierTap(at: stopAt + .milliseconds(400), isDoubleTap: false, toggle: toggle)
        let delivered = await awaitEventually { harness.insertions == [harness.text] }
        XCTAssertTrue(delivered)
    }

    func testPracticeWindowLatchedSessionIgnoresChordAndCancelsWhenPracticeWindowCloses() async throws {
        let suite = ScratchDefaults("practice-double-tap")
        defer { suite.remove() }
        let defaults = suite.defaults
        defaults.set(true, forKey: DictationController.defaultsKey)
        defaults.set(true, forKey: ModifierKeySetting.doubleTapDefaultsKey)
        let feature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: ["-seed-dictation", "-seed-dictation-delivery"],
            defaults: defaults)
        feature.start()
        defer { feature.controller.cancel() }
        let holder = UUID()
        feature.practiceWindowChanged(holder, isKey: true)

        let t0 = ContinuousClock.now
        feature.handlePracticeTap(at: t0 + .milliseconds(100), isDoubleTap: true)
        XCTAssertTrue(feature.controller.isActive)
        XCTAssertFalse(feature.controller.modifierTrigger.ownsSession)
        XCTAssertEqual(feature.controller.modifierTrigger.latchedSessionID, feature.controller.activeSessionID)

        feature.handlePracticeChord(at: t0 + .milliseconds(500))
        XCTAssertTrue(feature.controller.isActive)

        feature.practiceWindowClosed(holder)
        XCTAssertFalse(feature.controller.isActive, "closing the last practice window cancels an un-armed latch")
        XCTAssertNil(feature.controller.modifierTrigger.latchedSessionID)
    }

    func testPracticeLatchEndsWhenNoPracticeWindowHasFocus() async throws {
        let suite = ScratchDefaults("practice-double-tap-focus")
        defer { suite.remove() }
        let defaults = suite.defaults
        defaults.set(true, forKey: DictationController.defaultsKey)
        defaults.set(true, forKey: ModifierKeySetting.doubleTapDefaultsKey)
        let feature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: ["-seed-dictation", "-seed-dictation-delivery"],
            defaults: defaults)
        feature.start()
        defer { feature.controller.cancel() }
        let holder = UUID()
        feature.practiceWindowChanged(holder, isKey: true)
        feature.handlePracticeTap(at: .now, isDoubleTap: true)
        XCTAssertEqual(feature.controller.modifierTrigger.latchedSessionID, feature.controller.activeSessionID)

        // The window that takes focus never sees the stop tap, so the latch ends like a hold does.
        feature.practiceWindowChanged(holder, isKey: false)
        let ended = await awaitEventually { !feature.controller.isActive }
        XCTAssertTrue(ended, "a practice latch must not keep listening behind another window")
    }
}
