import CoreGraphics
import Foundation
import Synchronization
import XCTest

@testable import DictationSession

final class EventTapThreadTests: XCTestCase {
    /// Unchecked because every field is read and written only under `lock`.
    private final class PortRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var ports: [CFMachPort] = []
        private var installCount = 0
        private var attemptCount = 0

        var installs: Int { lock.withLock { installCount } }
        func recordInstall() { lock.withLock { installCount += 1 } }
        var attempts: Int { lock.withLock { attemptCount } }
        var allValid: Bool { lock.withLock { !ports.isEmpty && ports.allSatisfy(CFMachPortIsValid) } }
        var anyValid: Bool { lock.withLock { ports.contains(where: CFMachPortIsValid) } }

        /// A plain Mach port stands in for the tap, which needs Accessibility trust.
        func makePort(fail: Bool) -> CFMachPort? {
            lock.withLock { attemptCount += 1 }
            guard !fail, let port = CFMachPortCreate(kCFAllocatorDefault, { _, _, _, _ in }, nil, nil) else { return nil }
            lock.withLock { ports.append(port) }
            return port
        }
    }

    private func makeThread(recorder: PortRecorder, failTap: Bool = false) -> EventTapThread {
        EventTapThread(
            threadName: "com.johnny4young.secreteo.test-tap",
            events: [.keyDown],
            makeTap: { _, _, _ in recorder.makePort(fail: failTap) },
            onInstalled: { _ in recorder.recordInstall() },
            handler: { _, _, _ in EventTapThread.Response(passThrough: true, reenableTap: false) })
    }

    func testStartServesTheTapUntilStopTearsItDown() async {
        let recorder = PortRecorder()
        let thread = makeThread(recorder: recorder)

        XCTAssertTrue(thread.installAndStart())
        XCTAssertEqual(recorder.installs, 1)
        XCTAssertTrue(recorder.allValid)
        XCTAssertFalse(thread.installAndStart())
        XCTAssertEqual(recorder.attempts, 1)

        thread.stop()
        thread.stop()
        let tornDown = await TestPolling.until { !recorder.anyValid }
        XCTAssertTrue(tornDown)
        XCTAssertFalse(thread.installAndStart())
        XCTAssertEqual(recorder.attempts, 1)
    }

    func testStopBeforeStartBlocksEveryLaterStart() {
        let recorder = PortRecorder()
        let thread = makeThread(recorder: recorder)

        thread.stop()
        thread.stop()
        XCTAssertFalse(thread.installAndStart())
        XCTAssertEqual(recorder.attempts, 0)
        XCTAssertEqual(recorder.installs, 0)
    }

    func testFailedTapCreationSkipsTheInstallHookAndCannotRetry() {
        let recorder = PortRecorder()
        let thread = makeThread(recorder: recorder, failTap: true)

        XCTAssertFalse(thread.installAndStart())
        XCTAssertFalse(thread.installAndStart())
        XCTAssertEqual(recorder.attempts, 1)
        XCTAssertEqual(recorder.installs, 0)
        thread.stop()
    }

    func testCallbackRoutesThroughTheHandler() {
        let consume = Mutex(false)
        let calls = Mutex(0)
        let thread = EventTapThread(threadName: "com.johnny4young.secreteo.test-tap", events: [.keyDown]) { _, _, _ in
            calls.withLock { $0 += 1 }
            return EventTapThread.Response(passThrough: !consume.withLock { $0 }, reenableTap: true)
        }
        guard let proxy = OpaquePointer(bitPattern: 1),
              let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)
        else { return XCTFail("could not build a synthetic event") }
        let userInfo = Unmanaged.passUnretained(thread).toOpaque()

        XCTAssertTrue(EventTapThread.eventTapCallback(proxy, .keyDown, event, nil)?.takeUnretainedValue() === event)
        XCTAssertEqual(calls.withLock { $0 }, 0)
        XCTAssertTrue(EventTapThread.eventTapCallback(proxy, .keyDown, event, userInfo)?.takeUnretainedValue() === event)
        consume.withLock { $0 = true }
        XCTAssertNil(EventTapThread.eventTapCallback(proxy, .keyDown, event, userInfo))
        XCTAssertEqual(calls.withLock { $0 }, 2)
    }
}
