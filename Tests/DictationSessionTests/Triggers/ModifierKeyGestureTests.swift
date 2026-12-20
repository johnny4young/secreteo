import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Synchronization
import XCTest

@testable import DictationSession

final class ModifierKeyGestureTests: XCTestCase {
    func testHoldingAloneStartsAfterTheDelayAndReleaseDelivers() async {
        var gesture = ModifierKeyGesture()
        XCTAssertEqual(gesture.handle(.down), .scheduleStart)
        XCTAssertEqual(gesture.handle(.delayElapsed), .press)
        XCTAssertEqual(gesture.handle(.up), .release)
        XCTAssertEqual(gesture.handle(.down), .scheduleStart, "the next hold starts fresh")
    }

    func testShortcutsTypedWithTheKeyNeverDictate() async {
        var shortcut = ModifierKeyGesture()
        _ = shortcut.handle(.down)
        XCTAssertNil(shortcut.handle(.otherKey), "Fn+arrow before the delay opens nothing")
        XCTAssertNil(shortcut.handle(.delayElapsed), "a late timer cannot start it")
        XCTAssertNil(shortcut.handle(.up))

        var quickTap = ModifierKeyGesture()
        _ = quickTap.handle(.down)
        XCTAssertNil(quickTap.handle(.up))
        XCTAssertNil(quickTap.handle(.delayElapsed))

        var heldChord = ModifierKeyGesture()
        _ = heldChord.handle(.down)
        _ = heldChord.handle(.delayElapsed)
        XCTAssertEqual(heldChord.handle(.otherKey), .chord, "a shortcut after dictation began discards it")
        XCTAssertNil(heldChord.handle(.up), "its release must not deliver")
    }

    func testAnotherHeldModifierMeansAShortcutAndRightKeysStayApart() async throws {
        XCTAssertTrue(ModifierKeySetting.function.holdsOtherModifier(
            CGEventFlags([.maskSecondaryFn, .maskCommand]).rawValue))
        XCTAssertFalse(ModifierKeySetting.function.holdsOtherModifier(CGEventFlags.maskSecondaryFn.rawValue))
        XCTAssertFalse(ModifierKeySetting.rightOption.holdsOtherModifier(
            CGEventFlags.maskAlternate.rawValue | ModifierKeySetting.rightOption.flag))
        XCTAssertNotEqual(ModifierKeySetting.rightOption.flag, 0)
        XCTAssertNotEqual(ModifierKeySetting.rightOption.keyCode, ModifierKeySetting.rightCommand.keyCode)

        let suite = ScratchDefaults("modifier-key")
        defer { suite.remove() }
        let defaults = suite.defaults
        XCTAssertEqual(ModifierKeySetting.load(from: defaults), .function, "Holding Fn works out of the box")
        defaults.set("capsLock", forKey: ModifierKeySetting.defaultsKey)
        XCTAssertEqual(ModifierKeySetting.load(from: defaults), .function)
        defaults.set("off", forKey: ModifierKeySetting.defaultsKey)
        XCTAssertEqual(ModifierKeySetting.load(from: defaults), .off, "A key turned off stays off")
        defaults.set("rightOption", forKey: ModifierKeySetting.defaultsKey)
        XCTAssertEqual(ModifierKeySetting.load(from: defaults), .rightOption)
    }

    func testOnlyDoNothingLeavesTheGlobeKeyFree() {
        XCTAssertTrue(ModifierKeySetting.systemFnKeyIsFree(usage: 0))
        for usage in [nil, 1, 2, 3] {
            XCTAssertFalse(ModifierKeySetting.systemFnKeyIsFree(usage: usage), "\(String(describing: usage))")
        }
    }

    func testTappedEventsMapToTheGestureForOnlyTheChosenKey() async {
        func input(_ type: CGEventType, _ keyCode: Int, _ flags: CGEventFlags, _ setting: ModifierKeySetting = .function)
            -> ModifierKeyGesture.Input {
            ModifierKeyGesture.input(for: type, keyCode: Int64(keyCode), flags: flags.rawValue, setting: setting)
        }
        XCTAssertEqual(input(.flagsChanged, kVK_Function, .maskSecondaryFn), .down)
        XCTAssertEqual(input(.flagsChanged, kVK_Function, []), .up)
        XCTAssertEqual(input(.flagsChanged, kVK_Function, [.maskSecondaryFn, .maskShift]), .otherKey,
                       "Fn pressed while Shift is held is a shortcut")
        XCTAssertEqual(input(.keyDown, kVK_RightArrow, .maskSecondaryFn), .otherKey)
        XCTAssertEqual(input(.flagsChanged, kVK_Shift, .maskShift), .otherKey)
        let rightOption = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | ModifierKeySetting.rightOption.flag)
        XCTAssertEqual(input(.flagsChanged, kVK_RightOption, rightOption, .rightOption), .down)
        XCTAssertEqual(input(.flagsChanged, kVK_Option, .maskAlternate, .rightOption), .otherKey,
                       "the left Option key is not the trigger")
        XCTAssertEqual(input(.flagsChanged, kVK_RightOption, .maskAlternate, .rightOption), .up,
                       "left Option still held while the right one is released ends the hold")
    }

    func testTapRouterFastPathHoldChordDisableAndInvalidate() async {
        let events = Mutex<[String]>([])
        let delivery = DispatchQueue(label: "test.modifier-ptt-delivery")
        let router = ModifierKeyTapRouter(
            setting: .function,
            startDelay: .milliseconds(25),
            deliveryQueue: delivery,
            onPress: { events.withLock { $0.append("press") } },
            onRelease: { events.withLock { $0.append("release") } },
            onChord: { events.withLock { $0.append("chord") } })
        let fnFlag = CGEventFlags.maskSecondaryFn.rawValue

        // Unrelated typing while idle exits on the fast path with no callbacks.
        XCTAssertFalse(router.handleEvent(type: .keyDown, keyCode: Int64(kVK_ANSI_A), flags: 0))
        XCTAssertFalse(router.handleEvent(
            type: .flagsChanged, keyCode: Int64(kVK_Shift), flags: CGEventFlags.maskShift.rawValue))
        delivery.sync {}
        XCTAssertEqual(events.withLock { $0 }, [])

        // Quick release before delay and chord during pending both cancel the start.
        XCTAssertFalse(router.handleEvent(type: .flagsChanged, keyCode: Int64(kVK_Function), flags: fnFlag))
        XCTAssertFalse(router.handleEvent(type: .flagsChanged, keyCode: Int64(kVK_Function), flags: 0))
        XCTAssertFalse(router.handleEvent(type: .flagsChanged, keyCode: Int64(kVK_Function), flags: fnFlag))
        XCTAssertFalse(router.handleEvent(type: .keyDown, keyCode: Int64(kVK_RightArrow), flags: fnFlag))
        XCTAssertFalse(router.handleEvent(type: .flagsChanged, keyCode: Int64(kVK_Function), flags: 0))
        try? await Task.sleep(for: .milliseconds(50))
        delivery.sync {}
        XCTAssertEqual(events.withLock { $0 }, [], "quick taps and pending chords must never fire")

        // Holding Fn past the delay fires press, and releasing fires release in FIFO order.
        XCTAssertFalse(router.handleEvent(type: .flagsChanged, keyCode: Int64(kVK_Function), flags: fnFlag))
        let pressed = await TestPolling.until { events.withLock { $0 } == ["press"] }
        XCTAssertTrue(pressed)
        XCTAssertFalse(router.handleEvent(type: .flagsChanged, keyCode: Int64(kVK_Function), flags: 0))
        delivery.sync {}
        XCTAssertEqual(events.withLock { $0 }, ["press", "release"])

        // Typing another key while held fires chord and ignores the trailing release.
        XCTAssertFalse(router.handleEvent(type: .flagsChanged, keyCode: Int64(kVK_Function), flags: fnFlag))
        let heldForChord = await TestPolling.until { events.withLock { $0.count == 3 } }
        XCTAssertTrue(heldForChord)
        XCTAssertFalse(router.handleEvent(type: .keyDown, keyCode: Int64(kVK_RightArrow), flags: fnFlag))
        XCTAssertFalse(router.handleEvent(type: .flagsChanged, keyCode: Int64(kVK_Function), flags: 0))
        delivery.sync {}
        XCTAssertEqual(events.withLock { $0 }, ["press", "release", "press", "chord"])

        // Tap disable ends an active hold and requests re-enablement.
        XCTAssertFalse(router.handleEvent(type: .flagsChanged, keyCode: Int64(kVK_Function), flags: fnFlag))
        let pressedAgain = await TestPolling.until { events.withLock { $0.count == 5 } }
        XCTAssertTrue(pressedAgain)
        XCTAssertTrue(router.handleEvent(type: .tapDisabledByTimeout, keyCode: 0, flags: 0))
        delivery.sync {}
        XCTAssertEqual(events.withLock { $0 }, ["press", "release", "press", "chord", "press", "release"])

        // Invalidating cancels a pending start timer and suppresses future events.
        XCTAssertFalse(router.handleEvent(type: .flagsChanged, keyCode: Int64(kVK_Function), flags: fnFlag))
        router.invalidate()
        try? await Task.sleep(for: .milliseconds(60))
        XCTAssertFalse(router.handleEvent(type: .flagsChanged, keyCode: Int64(kVK_Function), flags: 0))
        delivery.sync {}
        XCTAssertEqual(events.withLock { $0 }, ["press", "release", "press", "chord", "press", "release"])
    }

    func testEventTapCallbackRunsOffMainThread() async throws {
        let events = Mutex<[String]>([])
        let delivery = DispatchQueue(label: "test.modifier-ptt-callback-delivery")
        let router = ModifierKeyTapRouter(
            setting: .function,
            startDelay: .milliseconds(25),
            deliveryQueue: delivery,
            onPress: { events.withLock { $0.append("press") } },
            onRelease: { events.withLock { $0.append("release") } },
            onChord: { events.withLock { $0.append("chord") } })
        let handles = ModifierTapHandles(router: router)

        func dispatchOnBackgroundThread(
            type: CGEventType,
            keyCode: Int,
            flags: CGEventFlags,
            passUserInfo: Bool = true
        ) -> Bool {
            let done = DispatchSemaphore(value: 0)
            let passedThrough = Mutex(false)
            let thread = Thread {
                guard !Thread.isMainThread,
                      let proxy = OpaquePointer(bitPattern: 1),
                      let event = CGEvent(
                          keyboardEventSource: nil,
                          virtualKey: CGKeyCode(keyCode),
                          keyDown: true)
                else {
                    done.signal()
                    return
                }
                event.type = type
                event.flags = flags
                let userInfo = passUserInfo ? Unmanaged.passUnretained(handles).toOpaque() : nil
                let returned = ModifierTapHandles.eventTapCallback(proxy, type, event, userInfo)
                passedThrough.withLock { $0 = (returned?.takeUnretainedValue() === event) }
                done.signal()
            }
            thread.start()
            done.wait()
            return passedThrough.withLock { $0 }
        }

        // Nil userInfo passes the event through without touching the router.
        XCTAssertTrue(dispatchOnBackgroundThread(
            type: .flagsChanged, keyCode: kVK_Function, flags: .maskSecondaryFn, passUserInfo: false))
        delivery.sync {}
        XCTAssertEqual(events.withLock { $0 }, [])

        // Real hold and release through the C event-tap callback off the main thread.
        XCTAssertTrue(dispatchOnBackgroundThread(
            type: .flagsChanged, keyCode: kVK_Function, flags: .maskSecondaryFn))
        let pressed = await TestPolling.until { events.withLock { $0 } == ["press"] }
        XCTAssertTrue(pressed)
        XCTAssertTrue(dispatchOnBackgroundThread(
            type: .flagsChanged, keyCode: kVK_Function, flags: []))
        delivery.sync {}
        XCTAssertEqual(events.withLock { $0 }, ["press", "release"])

        // Tap-disabled notification ends an active hold safely even without a live port.
        XCTAssertTrue(dispatchOnBackgroundThread(
            type: .flagsChanged, keyCode: kVK_Function, flags: .maskSecondaryFn))
        let pressedAgain = await TestPolling.until { events.withLock { $0.count == 3 } }
        XCTAssertTrue(pressedAgain)
        XCTAssertTrue(dispatchOnBackgroundThread(
            type: .tapDisabledByTimeout, keyCode: 0, flags: []))
        delivery.sync {}
        XCTAssertEqual(events.withLock { $0 }, ["press", "release", "press", "release"])

        // Stopped handles cannot be started later.
        handles.stop()
        XCTAssertFalse(handles.installAndStart())
        router.invalidate()
    }

    func testDoubleTapGestureEmitsTapAndCancelTapOnlyWhenEnabled() {
        var disabled = ModifierKeyGesture(allowsDoubleTap: false)
        XCTAssertEqual(disabled.handle(.down), .scheduleStart)
        XCTAssertNil(disabled.handle(.up))
        XCTAssertEqual(disabled.handle(.down), .scheduleStart)
        XCTAssertNil(disabled.handle(.otherKey))
        XCTAssertNil(disabled.handle(.up))

        var enabled = ModifierKeyGesture(allowsDoubleTap: true)
        XCTAssertEqual(enabled.handle(.down), .scheduleStart)
        XCTAssertEqual(enabled.handle(.up), .tap, "short press emits one tap")
        XCTAssertNil(enabled.handle(.delayElapsed), "late timer after tap opens nothing")

        // Typing accented letters with Right Option (down -> otherKey -> up) cancels tap cleanly.
        XCTAssertEqual(enabled.handle(.down), .scheduleStart)
        XCTAssertEqual(enabled.handle(.otherKey), .cancelTap)
        XCTAssertNil(enabled.handle(.up))

        // Tap-disabled reset during pending never fabricates a tap; during held it still releases.
        XCTAssertEqual(enabled.handle(.down), .scheduleStart)
        XCTAssertNil(enabled.handle(.reset))
        XCTAssertEqual(enabled.handle(.down), .scheduleStart)
        XCTAssertEqual(enabled.handle(.delayElapsed), .press)
        XCTAssertEqual(enabled.handle(.reset), .release)
    }

    func testTapRouterDoubleTapFastPathInterveningKeyTimerJitterAndDisable() async {
        let t0 = ContinuousClock.now
        let clock = Mutex(t0)
        let events = Mutex<[String]>([])
        let tapInstants = Mutex<[ContinuousClock.Instant]>([])
        let delivery = DispatchQueue(label: "test.modifier-ptt-double-tap")
        let router = ModifierKeyTapRouter(
            setting: .rightOption,
            allowsDoubleTap: true,
            timing: ModifierKeyTapRouter.Timing(
                startDelay: .milliseconds(80),
                doubleTapWindow: .milliseconds(300),
                now: { clock.withLock { $0 } }),
            deliveryQueue: delivery,
            callbacks: ModifierKeyTapRouter.Callbacks(
                onPress: { _ in events.withLock { $0.append("press") } },
                onRelease: { _ in events.withLock { $0.append("release") } },
                onChord: { _ in events.withLock { $0.append("chord") } },
                onTap: { instant in
                    events.withLock { $0.append("tap") }
                    tapInstants.withLock { $0.append(instant) }
                },
                onCancelTap: { events.withLock { $0.append("cancelTap") } }))
        let rightOpt = CGEventFlags.maskAlternate.rawValue | ModifierKeySetting.rightOption.flag

        // Normal typing while idle with no recent tap stays on the zero-callback fast path.
        XCTAssertFalse(router.handleEvent(type: .keyDown, keyCode: Int64(kVK_ANSI_E), flags: 0))
        delivery.sync {}
        XCTAssertEqual(events.withLock { $0 }, [])

        // Two clean taps within 300 ms arrive in FIFO order carrying their physical event-tap instants,
        // even when the delivery queue is stalled until much later.
        delivery.suspend()
        XCTAssertFalse(router.handleEvent(type: .flagsChanged, keyCode: Int64(kVK_RightOption), flags: rightOpt))
        clock.withLock { $0 += .milliseconds(30) }
        XCTAssertFalse(router.handleEvent(type: .flagsChanged, keyCode: Int64(kVK_RightOption), flags: 0))
        clock.withLock { $0 += .milliseconds(120) }
        XCTAssertFalse(router.handleEvent(type: .flagsChanged, keyCode: Int64(kVK_RightOption), flags: rightOpt))
        clock.withLock { $0 += .milliseconds(25) }
        XCTAssertFalse(router.handleEvent(type: .flagsChanged, keyCode: Int64(kVK_RightOption), flags: 0))
        clock.withLock { $0 += .seconds(1) }
        delivery.resume()
        delivery.sync {}
        XCTAssertEqual(events.withLock { $0 }, ["tap", "tap"])
        XCTAssertEqual(tapInstants.withLock { $0 }, [t0 + .milliseconds(30), t0 + .milliseconds(175)])
        events.withLock { $0.removeAll() }

        // An intervening key within 300 ms cancels the recent tap once, then restores the idle fast path.
        XCTAssertFalse(router.handleEvent(type: .flagsChanged, keyCode: Int64(kVK_RightOption), flags: rightOpt))
        clock.withLock { $0 += .milliseconds(20) }
        XCTAssertFalse(router.handleEvent(type: .flagsChanged, keyCode: Int64(kVK_RightOption), flags: 0))
        clock.withLock { $0 += .milliseconds(50) }
        XCTAssertFalse(router.handleEvent(type: .keyDown, keyCode: Int64(kVK_ANSI_N), flags: 0))
        XCTAssertFalse(router.handleEvent(type: .keyDown, keyCode: Int64(kVK_ANSI_A), flags: 0))
        delivery.sync {}
        XCTAssertEqual(events.withLock { $0 }, ["tap", "cancelTap"])
        events.withLock { $0.removeAll() }

        // Once the 300 ms window has already expired, normal typing clears the deadline silently.
        XCTAssertFalse(router.handleEvent(type: .flagsChanged, keyCode: Int64(kVK_RightOption), flags: rightOpt))
        clock.withLock { $0 += .milliseconds(20) }
        XCTAssertFalse(router.handleEvent(type: .flagsChanged, keyCode: Int64(kVK_RightOption), flags: 0))
        clock.withLock { $0 += .milliseconds(400) }
        XCTAssertFalse(router.handleEvent(type: .keyDown, keyCode: Int64(kVK_ANSI_A), flags: 0))
        delivery.sync {}
        XCTAssertEqual(events.withLock { $0 }, ["tap"])
        events.withLock { $0.removeAll() }

        // A hold lasting >= startDelay whose timer callback has not fired yet must not masquerade as a tap.
        XCTAssertFalse(router.handleEvent(type: .flagsChanged, keyCode: Int64(kVK_RightOption), flags: rightOpt))
        clock.withLock { $0 += .milliseconds(120) }
        XCTAssertFalse(router.handleEvent(type: .flagsChanged, keyCode: Int64(kVK_RightOption), flags: 0))
        delivery.sync {}
        XCTAssertEqual(events.withLock { $0 }, [])

        // Tap disable while pending never emits a synthetic tap, and cancels any armed recent tap.
        XCTAssertFalse(router.handleEvent(type: .flagsChanged, keyCode: Int64(kVK_RightOption), flags: rightOpt))
        clock.withLock { $0 += .milliseconds(20) }
        XCTAssertFalse(router.handleEvent(type: .flagsChanged, keyCode: Int64(kVK_RightOption), flags: 0))
        clock.withLock { $0 += .milliseconds(40) }
        XCTAssertFalse(router.handleEvent(type: .flagsChanged, keyCode: Int64(kVK_RightOption), flags: rightOpt))
        XCTAssertTrue(router.handleEvent(type: .tapDisabledByTimeout, keyCode: 0, flags: 0))
        delivery.sync {}
        XCTAssertEqual(events.withLock { $0 }, ["tap", "cancelTap"])
        router.invalidate()
    }
}
