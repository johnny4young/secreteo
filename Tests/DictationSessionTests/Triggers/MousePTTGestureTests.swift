import CoreGraphics
import Foundation
import os
import XCTest

@testable import DictationSession

final class MousePTTGestureTests: XCTestCase {
    func testPressStartsWhenIdleAndFinishesWhenListening() {
        XCTAssertEqual(
            MousePTTGesture.action(
                for: .press, isListening: false, mouseOwnsSession: false),
            .start)
        // Pressing during a hotkey-started session acts as the finish
        // gesture — one physical control always ends capture.
        XCTAssertEqual(
            MousePTTGesture.action(
                for: .press, isListening: true, mouseOwnsSession: false),
            .finish)
    }

    func testReleaseDeliversOnlyForTheSessionTheButtonStarted() {
        XCTAssertEqual(
            MousePTTGesture.action(
                for: .release, isListening: true, mouseOwnsSession: true),
            .finish)
        // A hotkey session must not be ended by a stray button release.
        XCTAssertEqual(
            MousePTTGesture.action(
                for: .release, isListening: true, mouseOwnsSession: false),
            .ignore)
    }

    func testReleaseAfterTheSessionEndedIsInert() {
        // The press already finished the session (or it failed): its
        // matching release arrives with listening off and must do nothing,
        // whoever owned the session.
        for owns in [true, false] {
            XCTAssertEqual(
                MousePTTGesture.action(
                    for: .release, isListening: false, mouseOwnsSession: owns),
                .ignore)
        }
    }

    func testTapRouterConsumesConfiguredButtonAndPassesOthersOffMainActor() {
        let events = OSAllocatedUnfairLock<[String]>(initialState: [])
        let pressDelivered = expectation(description: "press delivered on main")
        let releaseDelivered = expectation(description: "release delivered on main")
        let router = MouseButtonTapRouter(
            button: 3,
            onPress: {
                events.withLock { $0.append("press") }
                pressDelivered.fulfill()
            },
            onRelease: {
                events.withLock { $0.append("release") }
                releaseDelivered.fulfill()
            })

        let decisions = DispatchQueue.global(qos: .userInteractive).sync {
            [
                router.handleEvent(type: .otherMouseDown, button: 2),
                router.handleEvent(type: .otherMouseDown, button: 3),
                router.handleEvent(type: .otherMouseUp, button: 2),
                router.handleEvent(type: .otherMouseUp, button: 3),
            ]
        }
        XCTAssertEqual(decisions, [.passThrough, .consume, .passThrough, .consume])
        wait(for: [pressDelivered, releaseDelivered], timeout: 2)
        XCTAssertEqual(events.withLock { $0 }, ["press", "release"])
    }

    func testTapRouterRespondsWithoutWaitingForBlockedMainThread() {
        let delivered = expectation(description: "press delivered after main unblocks")
        let router = MouseButtonTapRouter(
            button: 4,
            onPress: { delivered.fulfill() },
            onRelease: {})

        let decisionLock = OSAllocatedUnfairLock<MouseButtonTapRouter.EventDecision?>(initialState: nil)
        let backgroundDone = DispatchSemaphore(value: 0)
        // Main blocks on the semaphore; if handleEvent hopped to main synchronously this would deadlock.
        DispatchQueue.global(qos: .userInteractive).async {
            let decision = router.handleEvent(type: .otherMouseDown, button: 4)
            decisionLock.withLock { $0 = decision }
            backgroundDone.signal()
        }
        XCTAssertEqual(backgroundDone.wait(timeout: .now() + .seconds(2)), .success)
        XCTAssertEqual(decisionLock.withLock { $0 }, .consume)
        wait(for: [delivered], timeout: 2)
    }

    func testTapDisabledReenablesAndReleasesActiveHoldOnce() {
        let releases = OSAllocatedUnfairLock(initialState: 0)
        let firstRelease = expectation(description: "tap loss releases held button")
        let router = MouseButtonTapRouter(
            button: 3,
            onPress: {},
            onRelease: {
                let count = releases.withLock { value -> Int in
                    value += 1
                    return value
                }
                if count == 1 { firstRelease.fulfill() }
            })

        let decisions = DispatchQueue.global(qos: .userInteractive).sync {
            [
                router.handleEvent(type: .otherMouseDown, button: 3),
                router.handleEvent(type: .tapDisabledByTimeout, button: 0),
                router.handleEvent(type: .tapDisabledByUserInput, button: 0),
            ]
        }
        XCTAssertEqual(decisions, [.consume, .reenableTap, .reenableTap])
        wait(for: [firstRelease], timeout: 2)
        // Drain the main queue to ensure the second tapDisabled did not enqueue a duplicate release.
        let drained = expectation(description: "main queue drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 2)
        XCTAssertEqual(releases.withLock { $0 }, 1)
    }

    func testInvalidatedRouterPassesEventsThroughAndDropsCallbacks() {
        let fired = OSAllocatedUnfairLock(initialState: 0)
        let router = MouseButtonTapRouter(
            button: 3,
            onPress: { fired.withLock { $0 += 1 } },
            onRelease: { fired.withLock { $0 += 1 } })

        router.invalidate()
        let decisions = DispatchQueue.global(qos: .userInteractive).sync {
            [
                router.handleEvent(type: .otherMouseDown, button: 3),
                router.handleEvent(type: .otherMouseUp, button: 3),
                router.handleEvent(type: .tapDisabledByTimeout, button: 0),
            ]
        }
        XCTAssertEqual(decisions, [.passThrough, .passThrough, .passThrough])
        let drained = expectation(description: "main queue drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 2)
        XCTAssertEqual(fired.withLock { $0 }, 0)
    }

    func testInvalidationReleasesActiveHoldAndPreservesQueuedRelease() {
        let events = OSAllocatedUnfairLock<[String]>(initialState: [])
        let released = expectation(description: "invalidate releases active hold")
        let router = MouseButtonTapRouter(
            button: 3,
            onPress: { events.withLock { $0.append("press") } },
            onRelease: {
                events.withLock { $0.append("release") }
                released.fulfill()
            })

        _ = DispatchQueue.global(qos: .userInteractive).sync {
            router.handleEvent(type: .otherMouseDown, button: 3)
        }
        router.invalidate()
        wait(for: [released], timeout: 2)
        XCTAssertEqual(events.withLock { $0 }, ["release"])

        // A release already queued before invalidate() must still reach the controller.
        let queuedEvents = OSAllocatedUnfairLock<[String]>(initialState: [])
        let queuedRelease = expectation(description: "queued release still runs after invalidate")
        weak var weakProbe: MouseButtonTapRouter?
        // The router is dropped before main drains, as when the controller lets go of it.
        autoreleasepool {
            let queuedRouter = MouseButtonTapRouter(
                button: 3,
                onPress: { queuedEvents.withLock { $0.append("press") } },
                onRelease: {
                    queuedEvents.withLock { $0.append("release") }
                    queuedRelease.fulfill()
                })
            DispatchQueue.global(qos: .userInteractive).sync {
                _ = queuedRouter.handleEvent(type: .otherMouseDown, button: 3)
                _ = queuedRouter.handleEvent(type: .otherMouseUp, button: 3)
            }
            queuedRouter.invalidate()
            weakProbe = queuedRouter
        }
        XCTAssertNil(weakProbe, "router still alive")
        wait(for: [queuedRelease], timeout: 2)
        XCTAssertEqual(queuedEvents.withLock { $0 }, ["release"])
    }

    func testMouseTapThreadStopIsIdempotentAndBlocksLaterStart() {
        let router = MouseButtonTapRouter(button: 3, onPress: {}, onRelease: {})
        let handles = EventTapThread.mousePTT(router: router)
        handles.stop()
        handles.stop()
        XCTAssertFalse(handles.installAndStart())
    }

    func testMouseTapCallbackConsumesOnlyTheConfiguredButton() {
        let pressed = expectation(description: "press reaches main")
        let released = expectation(description: "release reaches main")
        let router = MouseButtonTapRouter(
            button: 3, onPress: { pressed.fulfill() }, onRelease: { released.fulfill() })
        let handles = EventTapThread.mousePTT(router: router)

        func passesThrough(_ type: CGEventType, button: Int64) -> Bool {
            DispatchQueue.global(qos: .userInteractive).sync {
                guard let proxy = OpaquePointer(bitPattern: 1),
                      let event = CGEvent(
                          mouseEventSource: nil, mouseType: .otherMouseDown,
                          mouseCursorPosition: .zero, mouseButton: .center)
                else { return false }
                event.type = type
                event.setIntegerValueField(.mouseEventButtonNumber, value: button)
                let userInfo = Unmanaged.passUnretained(handles).toOpaque()
                let returned = EventTapThread.eventTapCallback(proxy, type, event, userInfo)
                return returned?.takeUnretainedValue() === event
            }
        }

        XCTAssertFalse(passesThrough(.otherMouseDown, button: 3))
        XCTAssertFalse(passesThrough(.otherMouseUp, button: 3))
        wait(for: [pressed, released], timeout: 2, enforceOrder: true)
        XCTAssertTrue(passesThrough(.otherMouseDown, button: 4))
        XCTAssertTrue(passesThrough(.otherMouseUp, button: 4))
        XCTAssertTrue(passesThrough(.tapDisabledByTimeout, button: 0))
        router.invalidate()
    }
}
