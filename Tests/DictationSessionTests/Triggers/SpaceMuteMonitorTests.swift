import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Synchronization
import XCTest

@testable import DictationSession

final class SpaceMuteMonitorTests: XCTestCase {
    private struct RecordedEvent: Equatable {
        let type: CGEventType
        let keyCode: Int64
        let flags: UInt64
        let autorepeat: Int64
        let tag: Int64
    }

    private func makeKeyEvent(
        type: CGEventType,
        keyCode: Int,
        flags: CGEventFlags = [],
        autorepeat: Bool = false,
        tag: Int64 = 0
    ) throws -> CGEvent {
        let event = try XCTUnwrap(CGEvent(
            keyboardEventSource: nil,
            virtualKey: CGKeyCode(keyCode),
            keyDown: type != .keyUp))
        event.type = type
        event.flags = flags
        event.setIntegerValueField(.keyboardEventAutorepeat, value: autorepeat ? 1 : 0)
        if tag != 0 {
            event.setIntegerValueField(.eventSourceUserData, value: tag)
        }
        return event
    }

    private func makeMouseEvent(type: CGEventType) throws -> CGEvent {
        let button: CGMouseButton = switch type {
        case .rightMouseDown: .right
        case .otherMouseDown: .center
        default: .left
        }
        return try XCTUnwrap(CGEvent(
            mouseEventSource: nil,
            mouseType: type,
            mouseCursorPosition: .zero,
            mouseButton: button))
    }

    func testPureGestureCoversTapHoldEarlyAutorepeatFlushCapsLockReconcileDisableAndDrain() {
        // Short tap (< 250 ms) replays Space and unmutes immediately without entering visual mute.
        var tap = SpaceMuteGesture()
        XCTAssertEqual(
            tap.step(.spaceDown(autorepeat: false)),
            .init(disposition: .consume, transitions: [.setAudioMuted(true)]))
        XCTAssertEqual(tap.state, .pending)
        XCTAssertEqual(
            tap.step(.spaceUp),
            .init(disposition: .replaySpaceTap, transitions: [.exitMute(delayAudioUnmute: false)]))
        XCTAssertEqual(tap.state, .idle)

        // Hold >= 250 ms enters visual mute, swallows autorepeats, and exits visual mute with delayed audio unmute.
        var hold = SpaceMuteGesture()
        _ = hold.step(.spaceDown(autorepeat: false))
        XCTAssertEqual(
            hold.step(.holdThresholdElapsed),
            .init(disposition: .passThrough, transitions: [.enterVisualMute]))
        XCTAssertEqual(hold.state, .holdingMute)
        XCTAssertEqual(hold.step(.spaceDown(autorepeat: true)), .init(disposition: .consume))
        XCTAssertEqual(
            hold.step(.spaceUp),
            .init(disposition: .consume, transitions: [.exitMute(delayAudioUnmute: true)]))
        XCTAssertEqual(hold.state, .idle)

        // Early autorepeat (~225 ms) promotes pending directly to holdingMute.
        var earlyRepeat = SpaceMuteGesture()
        _ = earlyRepeat.step(.spaceDown(autorepeat: false))
        XCTAssertEqual(
            earlyRepeat.step(.spaceDown(autorepeat: true)),
            .init(disposition: .consume, transitions: [.enterVisualMute]))
        XCTAssertEqual(earlyRepeat.state, .holdingMute)
        XCTAssertEqual(earlyRepeat.step(.holdThresholdElapsed), .init(disposition: .passThrough))

        // Any other input during pending flushes deferred Space first and swallows physical Space keyUp.
        var flushed = SpaceMuteGesture()
        _ = flushed.step(.spaceDown(autorepeat: false))
        XCTAssertEqual(
            flushed.step(.otherInput),
            .init(disposition: .flushDeferredSpaceThenCurrent, transitions: [.exitMute(delayAudioUnmute: false)]))
        XCTAssertEqual(flushed.state, .flushedUntilKeyUp)
        XCTAssertEqual(flushed.step(.otherInput), .init(disposition: .passThrough))
        XCTAssertEqual(flushed.step(.spaceDown(autorepeat: true)), .init(disposition: .consume))
        XCTAssertEqual(flushed.step(.spaceUp), .init(disposition: .consume))
        XCTAssertEqual(flushed.state, .idle)

        // Caps Lock (.maskAlphaShift) and rolling non-Space keyUp never block or cancel Space mute.
        XCTAssertEqual(
            SpaceMuteGesture.classify(
                type: .keyDown, keyCode: Int64(kVK_Space),
                flags: CGEventFlags.maskAlphaShift.rawValue, autorepeat: false),
            .spaceDown(autorepeat: false))
        XCTAssertNil(SpaceMuteGesture.classify(
            type: .keyUp, keyCode: Int64(kVK_ANSI_O), flags: 0, autorepeat: false))

        // End of capture during pending replays Space and drains until keyUp; during holdingMute it drains without Space.
        var endPending = SpaceMuteGesture()
        _ = endPending.step(.spaceDown(autorepeat: false))
        XCTAssertEqual(
            endPending.step(.endCapture),
            .init(disposition: .replaySpaceTap, transitions: [.exitMute(delayAudioUnmute: false)]))
        XCTAssertEqual(endPending.state, .drainingUntilKeyUp)
        XCTAssertFalse(endPending.isFinishedDraining)
        XCTAssertEqual(endPending.step(.spaceUp), .init(disposition: .consume))
        XCTAssertTrue(endPending.isFinishedDraining)
        // New presses after endCapture pass straight through.
        XCTAssertEqual(endPending.step(.spaceDown(autorepeat: false)), .init(disposition: .passThrough))

        var endHolding = SpaceMuteGesture()
        _ = endHolding.step(.spaceDown(autorepeat: false))
        _ = endHolding.step(.holdThresholdElapsed)
        XCTAssertEqual(
            endHolding.step(.endCapture),
            .init(disposition: .passThrough, transitions: [.exitMute(delayAudioUnmute: false)]))
        XCTAssertEqual(endHolding.state, .drainingUntilKeyUp)
        XCTAssertEqual(endHolding.step(.keyReleasedByReconciliation), .init(disposition: .passThrough))
        XCTAssertTrue(endHolding.isFinishedDraining)

        // tapDisabled checks real key state: held -> flushedUntilKeyUp without mute; released -> idle.
        // A Space still pending is replayed rather than dropped.
        var disabledHeld = SpaceMuteGesture()
        _ = disabledHeld.step(.spaceDown(autorepeat: false))
        _ = disabledHeld.step(.holdThresholdElapsed)
        XCTAssertEqual(
            disabledHeld.step(.tapDisabled(spaceStillDown: true)),
            .init(disposition: .passThrough, transitions: [.exitMute(delayAudioUnmute: false)]))
        XCTAssertEqual(disabledHeld.state, .flushedUntilKeyUp)

        var disabledUp = SpaceMuteGesture()
        _ = disabledUp.step(.spaceDown(autorepeat: false))
        XCTAssertEqual(
            disabledUp.step(.tapDisabled(spaceStillDown: false)),
            .init(disposition: .replaySpaceTap, transitions: [.exitMute(delayAudioUnmute: false)]))
        XCTAssertEqual(disabledUp.state, .idle)
    }

    func testHoldThresholdHasOneSourceAndDispatchIntervalIsDerivedFromIt() {
        XCTAssertEqual(SpaceMuteSetting.holdThreshold, .milliseconds(250))
        XCTAssertEqual(SpaceMuteTapRouter.Timing().holdThreshold, SpaceMuteSetting.holdThreshold)
        XCTAssertEqual(SpaceMuteTapRouter(onEvent: { _ in }).holdInterval, .milliseconds(250))
        let custom = SpaceMuteTapRouter(
            timing: SpaceMuteTapRouter.Timing(holdThreshold: .milliseconds(35)), onEvent: { _ in })
        XCTAssertEqual(custom.holdInterval, .milliseconds(35))
        XCTAssertEqual(SpaceMuteTapRouter.dispatchInterval(for: .seconds(10)), .seconds(10))
        XCTAssertEqual(SpaceMuteTapRouter.dispatchInterval(for: .seconds(Int64.max)), .never)
    }

    func testTapRouterDeterministicFIFOFlushAcrossShiftCommandLetterMouseAndEscape() throws {
        let tapPosted = Mutex<[RecordedEvent]>([])
        let muteEvents = Mutex<[SpaceMuteEvent]>([])
        let delivery = DispatchQueue(label: "test.space-mute.fifo")
        let router = SpaceMuteTapRouter(
            timing: SpaceMuteTapRouter.Timing(
                holdThreshold: .milliseconds(250),
                reconcileInterval: .seconds(10),
                releaseUnmuteInterval: .milliseconds(50)),
            poster: SpaceMuteTapRouter.EventPoster(
                postFromTap: { _, events in
                    tapPosted.withLock { log in
                        for item in events {
                            log.append(RecordedEvent(
                                type: item.type,
                                keyCode: item.getIntegerValueField(.keyboardEventKeycode),
                                flags: item.flags.rawValue,
                                autorepeat: item.getIntegerValueField(.keyboardEventAutorepeat),
                                tag: item.getIntegerValueField(.eventSourceUserData)))
                        }
                    }
                },
                postToSession: { _ in }),
            deliveryQueue: delivery,
            onEvent: { event in muteEvents.withLock { $0.append(event) } })
        defer { router.invalidate() }

        let triggers: [(name: String, event: CGEvent)] = [
            ("Shift ('the World')", try makeKeyEvent(type: .flagsChanged, keyCode: kVK_Shift, flags: .maskShift)),
            ("Command ('foo ⌘S')", try makeKeyEvent(type: .flagsChanged, keyCode: kVK_Command, flags: .maskCommand)),
            ("Letter ('a')", try makeKeyEvent(type: .keyDown, keyCode: kVK_ANSI_A)),
            ("Mouse click", try makeMouseEvent(type: .leftMouseDown)),
            ("Escape", try makeKeyEvent(type: .keyDown, keyCode: kVK_Escape))
        ]

        for (name, trigger) in triggers {
            tapPosted.withLock { $0.removeAll() }
            muteEvents.withLock { $0.removeAll() }

            let spaceDown = try makeKeyEvent(type: .keyDown, keyCode: kVK_Space)
            let spaceUp = try makeKeyEvent(type: .keyUp, keyCode: kVK_Space)
            XCTAssertFalse(router.handleTapEvent(proxy: nil, type: .keyDown, event: spaceDown).passThrough, name)
            XCTAssertFalse(router.handleTapEvent(proxy: nil, type: trigger.type, event: trigger).passThrough, name)
            XCTAssertFalse(router.handleTapEvent(proxy: nil, type: .keyUp, event: spaceUp).passThrough, name)
            delivery.sync {}

            let posted = tapPosted.withLock { $0 }
            XCTAssertEqual(posted.count, 3, "\(name) must post [Space↓, Space↑, trigger] in exact FIFO order")
            if posted.count == 3 {
                XCTAssertEqual(posted[0].type, .keyDown, name)
                XCTAssertEqual(posted[0].keyCode, Int64(kVK_Space), name)
                XCTAssertEqual(posted[1].type, .keyUp, name)
                XCTAssertEqual(posted[1].keyCode, Int64(kVK_Space), name)
                XCTAssertEqual(posted[2].type, trigger.type, name)
                XCTAssertTrue(posted.allSatisfy { $0.tag == SpaceMuteSetting.syntheticEventTag }, name)
            }
            XCTAssertEqual(muteEvents.withLock { $0 }, [.setAudioMuted(true), .setAudioMuted(false)], name)
        }

        // Non-zero eventSourceUserData from third-party input tools is preserved on the forwarded non-Space event.
        tapPosted.withLock { $0.removeAll() }
        let spaceDown = try makeKeyEvent(type: .keyDown, keyCode: kVK_Space)
        let customTagged = try makeKeyEvent(type: .keyDown, keyCode: kVK_ANSI_B)
        customTagged.setIntegerValueField(.eventSourceUserData, value: 0x1234)
        _ = router.handleTapEvent(proxy: nil, type: .keyDown, event: spaceDown)
        _ = router.handleTapEvent(proxy: nil, type: .keyDown, event: customTagged)
        _ = router.handleTapEvent(proxy: nil, type: .keyUp, event: try makeKeyEvent(type: .keyUp, keyCode: kVK_Space))
        XCTAssertEqual(tapPosted.withLock { $0.last?.tag }, 0x1234)
    }

    func testTapRouterHoldVisualTimingReleaseUnmuteDelaySecureInputReconciliationAndCCallback() async throws {
        let t0 = ContinuousClock.now
        let clock = Mutex(t0)
        let spaceDownPhysical = Mutex(true)
        let sessionPosted = Mutex<[CGEventType]>([])
        let muteEvents = Mutex<[SpaceMuteEvent]>([])
        let drained = Mutex(false)
        let delivery = DispatchQueue(label: "test.space-mute.timing")

        let router = SpaceMuteTapRouter(
            timing: SpaceMuteTapRouter.Timing(
                holdThreshold: .milliseconds(35),
                reconcileInterval: .milliseconds(35),
                releaseUnmuteInterval: .milliseconds(250),
                now: { clock.withLock { $0 } },
                isSpacePhysicallyDown: { spaceDownPhysical.withLock { $0 } }),
            poster: SpaceMuteTapRouter.EventPoster(
                postFromTap: { _, _ in },
                postToSession: { events in
                    sessionPosted.withLock { $0.append(contentsOf: events.map(\.type)) }
                }),
            deliveryQueue: delivery,
            onEvent: { event in muteEvents.withLock { $0.append(event) } },
            onDrained: { drained.withLock { $0 = true } })
        let handles = EventTapThread.spaceMute(router: router)

        func invokeCCallback(
            type: CGEventType,
            keyCode: Int,
            flags: CGEventFlags = [],
            autorepeat: Bool = false,
            tag: Int64 = 0
        ) -> Bool {
            let done = DispatchSemaphore(value: 0)
            let passed = Mutex(false)
            let thread = Thread {
                guard !Thread.isMainThread,
                      let proxy = OpaquePointer(bitPattern: 1),
                      let event = CGEvent(
                          keyboardEventSource: nil,
                          virtualKey: CGKeyCode(keyCode),
                          keyDown: type != .keyUp)
                else {
                    done.signal()
                    return
                }
                event.type = type
                event.flags = flags
                event.setIntegerValueField(.keyboardEventAutorepeat, value: autorepeat ? 1 : 0)
                if tag != 0 {
                    event.setIntegerValueField(.eventSourceUserData, value: tag)
                }
                let userInfo = Unmanaged.passUnretained(handles).toOpaque()
                let result = EventTapThread.eventTapCallback(proxy, type, event, userInfo)
                passed.withLock { $0 = (result != nil) }
                done.signal()
            }
            thread.start()
            done.wait()
            return passed.withLock { $0 }
        }

        // Synthetic tagged events always pass straight through without entering pending.
        XCTAssertTrue(invokeCCallback(type: .keyDown, keyCode: kVK_Space, tag: SpaceMuteSetting.syntheticEventTag))
        delivery.sync {}
        XCTAssertEqual(muteEvents.withLock { $0 }, [])

        // Hold >= threshold enters visual mute; release exits visual mute at 0 ms and unmutes audio after delay.
        spaceDownPhysical.withLock { $0 = true }
        XCTAssertFalse(invokeCCallback(type: .keyDown, keyCode: kVK_Space))
        let sawVisualMute = await TestPolling.until {
            delivery.sync {}
            return muteEvents.withLock { $0 == [.setAudioMuted(true), .enterVisualMute] }
        }
        XCTAssertTrue(sawVisualMute)

        clock.withLock { $0 += .milliseconds(40) }
        XCTAssertFalse(invokeCCallback(type: .keyUp, keyCode: kVK_Space))
        delivery.sync {}
        XCTAssertEqual(
            muteEvents.withLock { $0 },
            [.setAudioMuted(true), .enterVisualMute, .exitVisualMute],
            "visual exit is immediate on Space↑ while acoustic unmute waits for the release click tail")

        let sawDelayedUnmute = await TestPolling.until {
            delivery.sync {}
            return muteEvents.withLock {
                $0 == [.setAudioMuted(true), .enterVisualMute, .exitVisualMute, .setAudioMuted(false)]
            }
        }
        XCTAssertTrue(sawDelayedUnmute)
        muteEvents.withLock { $0.removeAll() }

        // Secure Input swallows keyUp: periodic keyState reconciliation unmutes automatically.
        spaceDownPhysical.withLock { $0 = true }
        XCTAssertFalse(invokeCCallback(type: .keyDown, keyCode: kVK_Space))
        let mutedAgain = await TestPolling.until {
            delivery.sync {}
            return muteEvents.withLock { $0.contains(.enterVisualMute) }
        }
        XCTAssertTrue(mutedAgain)
        spaceDownPhysical.withLock { $0 = false }
        let reconciled = await TestPolling.until {
            delivery.sync {}
            return muteEvents.withLock {
                $0 == [.setAudioMuted(true), .enterVisualMute, .exitVisualMute, .setAudioMuted(false)]
            }
        }
        XCTAssertTrue(reconciled)
        muteEvents.withLock { $0.removeAll() }

        // End of capture while Space is pending (< 250 ms) posts [Space↓, Space↑] to session and drains on keyUp.
        spaceDownPhysical.withLock { $0 = true }
        XCTAssertFalse(invokeCCallback(type: .keyDown, keyCode: kVK_Space))
        router.endCapture()
        XCTAssertEqual(sessionPosted.withLock { $0 }, [.keyDown, .keyUp])
        XCTAssertFalse(drained.withLock { $0 })
        XCTAssertFalse(invokeCCallback(type: .keyUp, keyCode: kVK_Space))
        XCTAssertTrue(drained.withLock { $0 })
        handles.stop()
        router.invalidate()
    }

    func testEndCaptureCancelsPendingReleaseUnmuteTimer() async throws {
        let t0 = ContinuousClock.now
        let clock = Mutex(t0)
        let muteEvents = Mutex<[SpaceMuteEvent]>([])
        let delivery = DispatchQueue(label: "test.space-mute.end-unmute")
        let router = SpaceMuteTapRouter(
            timing: SpaceMuteTapRouter.Timing(
                holdThreshold: .milliseconds(20),
                reconcileInterval: .seconds(10),
                releaseUnmuteInterval: .milliseconds(80),
                now: { clock.withLock { $0 } },
                isSpacePhysicallyDown: { true }),
            poster: SpaceMuteTapRouter.EventPoster(postFromTap: { _, _ in }, postToSession: { _ in }),
            deliveryQueue: delivery,
            onEvent: { event in muteEvents.withLock { $0.append(event) } })
        defer { router.invalidate() }

        _ = router.handleTapEvent(
            proxy: nil, type: .keyDown, event: try makeKeyEvent(type: .keyDown, keyCode: kVK_Space))
        clock.withLock { $0 += .milliseconds(30) }
        _ = router.handleTapEvent(
            proxy: nil, type: .keyUp, event: try makeKeyEvent(type: .keyUp, keyCode: kVK_Space))
        // Before the 80 ms delayed unmute fires, capture ends: orphaned timer must never emit .setAudioMuted(false).
        router.endCapture()
        try? await Task.sleep(for: .milliseconds(140))
        delivery.sync {}
        let recorded = muteEvents.withLock { $0 }
        XCTAssertFalse(recorded.contains(.setAudioMuted(false)))
    }

    func testPendingSpaceSurvivesTapLossAndModifiedRepeatsStayConsumedWhileHeld() async throws {
        let sessionPosted = Mutex<[CGEventType]>([])
        let spaceDownPhysical = Mutex(true)
        func makeRouter(reconcile: DispatchTimeInterval) -> SpaceMuteTapRouter {
            SpaceMuteTapRouter(
                timing: SpaceMuteTapRouter.Timing(
                    holdThreshold: .seconds(10),
                    reconcileInterval: reconcile,
                    releaseUnmuteInterval: .milliseconds(50),
                    isSpacePhysicallyDown: { spaceDownPhysical.withLock { $0 } }),
                poster: SpaceMuteTapRouter.EventPoster(
                    postFromTap: { _, _ in },
                    postToSession: { events in
                        sessionPosted.withLock { $0.append(contentsOf: events.map(\.type)) }
                    }),
                deliveryQueue: DispatchQueue(label: "test.space-mute.loss"),
                onEvent: { _ in })
        }
        func send(_ router: SpaceMuteTapRouter, _ type: CGEventType, _ keyCode: Int,
                  flags: CGEventFlags = [], autorepeat: Bool = false) throws -> Bool {
            router.handleTapEvent(
                proxy: nil, type: type,
                event: try makeKeyEvent(type: type, keyCode: keyCode, flags: flags, autorepeat: autorepeat)
            ).passThrough
        }

        // A typed Space still pending when the tap times out is replayed, not dropped.
        let disabled = makeRouter(reconcile: .seconds(10))
        defer { disabled.invalidate() }
        XCTAssertFalse(try send(disabled, .keyDown, kVK_Space))
        _ = disabled.handleTapEvent(
            proxy: nil, type: .tapDisabledByTimeout, event: try makeKeyEvent(type: .keyDown, keyCode: kVK_Space))
        XCTAssertEqual(sessionPosted.withLock { $0 }, [.keyDown, .keyUp])
        XCTAssertFalse(try send(disabled, .keyUp, kVK_Space))

        // A pending Space whose keyUp was hidden is replayed by reconciliation.
        sessionPosted.withLock { $0.removeAll() }
        let reconciled = makeRouter(reconcile: .milliseconds(20))
        defer { reconciled.invalidate() }
        XCTAssertFalse(try send(reconciled, .keyDown, kVK_Space))
        spaceDownPhysical.withLock { $0 = false }
        let replayed = await TestPolling.until { sessionPosted.withLock { $0 } == [.keyDown, .keyUp] }
        XCTAssertTrue(replayed)

        // While holding, repeats that pick up Command or Shift stay swallowed; the modifier itself passes.
        spaceDownPhysical.withLock { $0 = true }
        let holding = makeRouter(reconcile: .seconds(10))
        defer { holding.invalidate() }
        XCTAssertFalse(try send(holding, .keyDown, kVK_Space))
        XCTAssertFalse(try send(holding, .keyDown, kVK_Space, autorepeat: true))
        XCTAssertTrue(try send(holding, .flagsChanged, kVK_Command, flags: .maskCommand))
        XCTAssertFalse(try send(holding, .keyDown, kVK_Space, flags: .maskCommand, autorepeat: true))
        XCTAssertFalse(try send(holding, .keyDown, kVK_Space, flags: .maskShift, autorepeat: true))
        XCTAssertFalse(try send(holding, .keyUp, kVK_Space, flags: .maskCommand))
        // A fresh modified press from idle is never intercepted.
        XCTAssertTrue(try send(holding, .keyDown, kVK_Space, flags: .maskCommand))
    }
}
