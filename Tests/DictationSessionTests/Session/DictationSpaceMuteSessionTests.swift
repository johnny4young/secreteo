import Foundation
import LiveSpeech
import SpeechCore
import Synchronization
import XCTest

@testable import DictationSession

@MainActor
final class DictationSpaceMuteSessionTests: XCTestCase {
    private final class FakeSpaceMuteMonitor: SpaceMuteMonitoring {
        let onEvent: @MainActor (SpaceMuteEvent) -> Void
        var drainsImmediately = true
        private(set) var endCaptureCalls = 0
        private(set) var invalidateCalls = 0
        private var drainCallback: (@MainActor () -> Void)?

        init(onEvent: @escaping @MainActor (SpaceMuteEvent) -> Void) {
            self.onEvent = onEvent
        }

        func endCapture(onDrained: @escaping @MainActor () -> Void) {
            endCaptureCalls += 1
            if drainsImmediately {
                onDrained()
            } else {
                drainCallback = onDrained
            }
        }

        func finishDraining() {
            let callback = drainCallback
            drainCallback = nil
            callback?()
        }

        func invalidate() { invalidateCalls += 1 }
    }

    func testHandsFreePredicateArmsSpaceMuteOnlyDuringHandsFreeListeningAndResetsMicrophoneOnNextSession() async {
        let harness = DictationControllerHarness(text: "Envía el resumen.")
        defer { harness.controller.cancel() }
        harness.defaults.set(true, forKey: SpaceMuteSetting.defaultsKey)

        var monitors: [FakeSpaceMuteMonitor] = []
        var triggersMayArm = true
        let releaseModel = PreparationGate()
        defer { releaseModel.release() }
        var holdNextModelLoad = true

        var dependencies = harness.dependencies
        dependencies.storesPreferencesTemporarily = false
        dependencies.triggersMayArm = { triggersMayArm }
        dependencies.makeSpaceMuteMonitor = { handler in
            let monitor = FakeSpaceMuteMonitor(onEvent: handler)
            monitors.append(monitor)
            return monitor
        }
        let baseAcquire = dependencies.acquireRuntime
        dependencies.acquireRuntime = {
            if holdNextModelLoad {
                holdNextModelLoad = false
                await releaseModel.wait()
            }
            return try await baseAcquire()
        }

        // 1. Short ⌃⌥⌘D press enters .listening while model still loads and hotkey is still pressed:
        // SpaceMute must NOT arm during isLoadingModel or while pressedSessionID == activeSessionID.
        harness.controller.handleHotkeyPress(using: dependencies, atUptime: 10.0)
        let enteredListening = await TestPolling.untilAsync {
            harness.controller.phase == .listening && harness.controller.isLoadingModel
        }
        XCTAssertTrue(enteredListening)
        XCTAssertTrue(monitors.isEmpty, "never arms while isLoadingModel is true")

        // Model finishes loading while ⌃⌥⌘D is still physically down (< 0.5 s): still not armed until key release.
        releaseModel.release()
        let captionArrived = await TestPolling.untilAsync {
            !harness.controller.isLoadingModel && harness.controller.partialText == "Envía el resumen."
        }
        XCTAssertTrue(captionArrived)
        XCTAssertTrue(monitors.isEmpty, "still waiting to see whether ⌃⌥⌘D is a tap or a hold")

        // Releasing ⌃⌥⌘D at +120 ms (< 0.5 s) confirms a hands-free tap and arms SpaceMute immediately.
        harness.controller.handleHotkeyRelease(atUptime: 10.12)
        XCTAssertEqual(monitors.count, 1)

        // Drive mute transitions through the monitor callback and verify microphone setMuted + auto-stop protection.
        let activeMonitor = try? XCTUnwrap(monitors.first)
        activeMonitor?.onEvent(.setAudioMuted(true))
        XCTAssertTrue(harness.microphone.isMuted)
        XCTAssertFalse(harness.controller.isSpaceMuted, "visual mute waits for 250 ms confirmation")

        activeMonitor?.onEvent(.enterVisualMute)
        XCTAssertTrue(harness.controller.isSpaceMuted)
        if let sessionID = harness.controller.activeSessionID {
            harness.now = harness.now.addingTimeInterval(3)
            harness.controller.stopAfterPause(sessionID: sessionID)
            XCTAssertNil(harness.controller.stopTask, "stopAfterPause never cuts an actively muted session")
        }

        activeMonitor?.onEvent(.exitVisualMute)
        XCTAssertFalse(harness.controller.isSpaceMuted, "visual exit is immediate")
        XCTAssertTrue(harness.microphone.isMuted, "audio stays muted during 50 ms release tail")
        activeMonitor?.onEvent(.setAudioMuted(false))
        XCTAssertFalse(harness.microphone.isMuted)

        // Leave muted at finish to verify finishAndInsert disarms + unmutes, and next session starts unmuted.
        activeMonitor?.onEvent(.enterVisualMute)
        XCTAssertTrue(harness.microphone.isMuted)
        harness.now = harness.now.addingTimeInterval(2)
        harness.controller.toggle(using: dependencies)
        let delivered = await TestPolling.untilAsync { harness.insertions == ["Envía el resumen."] }
        XCTAssertTrue(delivered)
        XCTAssertEqual(activeMonitor?.endCaptureCalls, 1)
        XCTAssertFalse(harness.microphone.isMuted)

        // 2. Even if a reused/prewarmed AudioCaptureSource starts with isMuted == true, start() resets setMuted(false).
        harness.microphone.setMuted(true)
        XCTAssertTrue(harness.microphone.isMuted)

        // Hold-to-talk modifier session (ownsSession == true) never arms SpaceMute, but still resets setMuted(false).
        harness.controller.handleModifier(.press) {
            harness.controller.toggle(using: dependencies)
        }
        let heldListening = await TestPolling.untilAsync {
            harness.controller.phase == .listening && !harness.controller.isLoadingModel
        }
        XCTAssertTrue(heldListening)
        XCTAssertFalse(harness.microphone.isMuted, "new session resets setMuted(false) before capture starts")
        XCTAssertEqual(monitors.count, 1, "hold-to-talk modifier session must never arm SpaceMute")
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.handleModifier(.release) {}
        let heldDelivered = await TestPolling.untilAsync { harness.insertions.count == 2 }
        XCTAssertTrue(heldDelivered)

        // 3. Double-tap modifier hands-free session arms SpaceMute when triggersMayArm == true, and disarms if false.
        let t0 = ContinuousClock.now
        harness.controller.handleModifierTap(at: t0, isDoubleTap: true) {
            harness.controller.toggle(using: dependencies)
        }
        let doubleTapListening = await TestPolling.untilAsync {
            harness.controller.phase == .listening && !harness.controller.isLoadingModel
        }
        XCTAssertTrue(doubleTapListening)
        XCTAssertEqual(monitors.count, 2)

        triggersMayArm = false
        harness.controller.syncSpaceMuteForActiveSession()
        XCTAssertEqual(monitors.last?.endCaptureCalls, 1, "ownership loss disarms SpaceMute immediately")
    }

    func testUnavailableFlagMarksFailedEventTapCreationWhenEnabled() async {
        let harness = DictationControllerHarness(text: "Prueba")
        defer { harness.controller.cancel() }
        harness.defaults.set(true, forKey: SpaceMuteSetting.defaultsKey)
        var dependencies = harness.dependencies
        dependencies.storesPreferencesTemporarily = false
        dependencies.makeSpaceMuteMonitor = { _ in nil }

        harness.controller.toggle(using: dependencies)
        let listening = await TestPolling.untilAsync {
            harness.controller.phase == .listening && !harness.controller.isLoadingModel
        }
        XCTAssertTrue(listening)
        XCTAssertTrue(harness.controller.spaceMute.unavailable)
    }

    func testReplacedMonitorFenceStopTailMuteRetentionAndDrainingRelease() async throws {
        let harness = DictationControllerHarness(text: "Mantén silencio.")
        defer { harness.controller.cancel() }
        harness.defaults.set(true, forKey: SpaceMuteSetting.defaultsKey)

        var monitors: [FakeSpaceMuteMonitor] = []
        var triggersMayArm = true
        let releaseStopTail = PreparationGate()
        defer { releaseStopTail.release() }

        var dependencies = harness.dependencies
        dependencies.storesPreferencesTemporarily = false
        dependencies.triggersMayArm = { triggersMayArm }
        dependencies.waitForStopTail = { _ in await releaseStopTail.wait() }
        dependencies.makeSpaceMuteMonitor = { handler in
            let monitor = FakeSpaceMuteMonitor(onEvent: handler)
            monitor.drainsImmediately = false
            monitors.append(monitor)
            return monitor
        }

        harness.controller.toggle(using: dependencies)
        let listening = await TestPolling.untilAsync {
            harness.controller.phase == .listening && !harness.controller.isLoadingModel
        }
        XCTAssertTrue(listening)
        let sessionID = try XCTUnwrap(harness.controller.activeSessionID)
        let firstMonitor = try XCTUnwrap(monitors.first)

        // Bounce triggersMayArm on the same session: M1 moves to drainingMonitor and M2 arms.
        triggersMayArm = false
        harness.controller.syncSpaceMuteForActiveSession()
        XCTAssertTrue(harness.controller.spaceMute.drainingMonitor === firstMonitor)
        triggersMayArm = true
        harness.controller.syncSpaceMuteForActiveSession()
        XCTAssertEqual(monitors.count, 2)
        let secondMonitor = try XCTUnwrap(monitors.last)

        // User holds Space on M2; stale callbacks from disarmed M1 must be fenced out completely.
        secondMonitor.onEvent(.enterVisualMute)
        XCTAssertTrue(harness.microphone.isMuted)
        firstMonitor.onEvent(.setAudioMuted(false))
        firstMonitor.onEvent(.exitVisualMute)
        XCTAssertTrue(harness.microphone.isMuted, "stale callback from disarmed monitor must not unmute M2")
        XCTAssertTrue(harness.controller.isSpaceMuted)

        // Stopping while muted keeps the microphone muted throughout the 250 ms stopTail, then unmutes before stop.
        harness.now = harness.now.addingTimeInterval(2)
        harness.controller.finishAndInsert()
        let enteredStopTail = await TestPolling.untilAsync { releaseStopTail.started }
        XCTAssertTrue(enteredStopTail)
        XCTAssertFalse(harness.controller.isSpaceMuted, "visual mute clears immediately on stop")
        XCTAssertTrue(harness.microphone.isMuted, "microphone stays muted during stopTail so muted noise is not taped")
        XCTAssertTrue(harness.controller.spaceMute.drainingMonitor === secondMonitor)
        harness.controller.syncSpaceMuteForActiveSession()
        XCTAssertTrue(harness.microphone.isMuted, "a trigger re-sync during the stop tail keeps the mute")

        releaseStopTail.release()
        let delivered = await TestPolling.untilAsync { harness.insertions == ["Mantén silencio."] }
        XCTAssertTrue(delivered)
        XCTAssertFalse(harness.microphone.isMuted)
        XCTAssertNotEqual(harness.controller.activeSessionID, sessionID)

        // Space still held after delivery: the draining tap keeps swallowing it until keyUp.
        XCTAssertEqual(secondMonitor.invalidateCalls, 0)
        XCTAssertTrue(harness.controller.spaceMute.drainingMonitor === secondMonitor)
        secondMonitor.finishDraining()
        XCTAssertNil(harness.controller.spaceMute.drainingMonitor, "drainingMonitor clears as soon as keyUp drains")
    }

    func testSuppressedPauseDuringSpaceMuteRearmsAutoStopForRestOfSession() async throws {
        let harness = DictationControllerHarness(text: "Sigue activo.")
        defer { harness.controller.cancel() }
        harness.defaults.set(true, forKey: SpaceMuteSetting.defaultsKey)

        var monitors: [FakeSpaceMuteMonitor] = []
        var dependencies = harness.dependencies
        dependencies.storesPreferencesTemporarily = false
        dependencies.makePauseDetector = { onPause in
            DictationPauseDetector(
                pause: 0.5,
                load: { { chunk in .init(speech: chunk.samples.contains { $0 > 0 }) } },
                onPause: onPause)
        }
        dependencies.makeSpaceMuteMonitor = { handler in
            let monitor = FakeSpaceMuteMonitor(onEvent: handler)
            monitors.append(monitor)
            return monitor
        }

        harness.controller.toggle(using: dependencies)
        let listening = await TestPolling.untilAsync {
            harness.controller.phase == .listening && !harness.controller.isLoadingModel
        }
        XCTAssertTrue(listening)
        let monitor = try XCTUnwrap(monitors.first)

        // Spoken chunk followed by >= 0.5 s unmuted silence landing right after Space mute turns on.
        monitor.onEvent(.setAudioMuted(true))
        harness.controller.analysis.pause?.offer(AudioChunk(
            channel: .microphone, samples: [Float](repeating: 0.2, count: 4_000), sampleRate: 16_000, timestamp: 1.0))
        harness.controller.analysis.pause?.offer(AudioChunk(
            channel: .microphone, samples: [Float](repeating: 0, count: 16_000), sampleRate: 16_000, timestamp: 1.25))
        try? await Task.sleep(for: .milliseconds(60))
        XCTAssertNil(harness.controller.stopTask, "pause suppressed while muted")

        // After unmuting, a fresh >= 0.5 s unmuted silence window still auto-stops and delivers the dictation.
        monitor.onEvent(.setAudioMuted(false))
        harness.now = harness.now.addingTimeInterval(2)
        harness.controller.analysis.pause?.offer(AudioChunk(
            channel: .microphone, samples: [Float](repeating: 0, count: 16_000), sampleRate: 16_000, timestamp: 2.5))
        let autoStopped = await TestPolling.untilAsync { harness.insertions == ["Sigue activo."] }
        XCTAssertTrue(autoStopped, "rearmed pause detector must auto-stop on a subsequent unmuted pause")
    }
}
