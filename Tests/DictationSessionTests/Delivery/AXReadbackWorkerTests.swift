import Dispatch
import Foundation
import os
import XCTest

@testable import DictationSession

@MainActor
final class AXReadbackWorkerTests: XCTestCase {
    func testShouldRunOffMainRejectsSelfZeroAndMismatchedPID() {
        let ownPID: pid_t = 4242
        XCTAssertFalse(AXReadbackWorker.shouldRunOffMain(expectedPID: nil, elementPID: 9001, ownPID: ownPID))
        XCTAssertFalse(AXReadbackWorker.shouldRunOffMain(expectedPID: 0, elementPID: 0, ownPID: ownPID))
        XCTAssertFalse(AXReadbackWorker.shouldRunOffMain(expectedPID: -5, elementPID: -5, ownPID: ownPID))
        XCTAssertFalse(AXReadbackWorker.shouldRunOffMain(expectedPID: ownPID, elementPID: ownPID, ownPID: ownPID))
        XCTAssertFalse(AXReadbackWorker.shouldRunOffMain(expectedPID: 9001, elementPID: 9002, ownPID: ownPID))
        XCTAssertFalse(AXReadbackWorker.shouldRunOffMain(expectedPID: 9001, elementPID: ownPID, ownPID: ownPID))
        XCTAssertTrue(AXReadbackWorker.shouldRunOffMain(expectedPID: 9001, elementPID: 9001, ownPID: ownPID))
    }

    func testSlowOperationTimesOutWithoutBlockingMainActor() async {
        let worker = AXReadbackWorker()
        let release = DispatchSemaphore(value: 0)
        let entered = OSAllocatedUnfairLock(initialState: false)
        var ticks = 0
        let ticker = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))
                if !Task.isCancelled { ticks += 1 }
            }
        }
        defer {
            ticker.cancel()
            release.signal()
        }

        let outcome = await worker.read(budget: .milliseconds(50)) { () -> AXReadbackWorker.ReadOutcome<String> in
            entered.withLock { $0 = true }
            _ = release.wait(timeout: .now() + .seconds(5))
            return .value("late")
        }
        XCTAssertEqual(outcome, .timedOut)
        let didEnter = await waitUntil { entered.withLock { $0 } }
        XCTAssertTrue(didEnter)
        XCTAssertGreaterThan(ticks, 0, "MainActor must keep running while AX IPC is blocked")
    }

    func testSingleFlightRejectsConcurrentReadWhileStalled() async {
        let worker = AXReadbackWorker()
        let release = DispatchSemaphore(value: 0)
        let entered = OSAllocatedUnfairLock(initialState: false)
        let invocations = OSAllocatedUnfairLock(initialState: 0)
        defer { release.signal() }

        let first = await worker.read(budget: .milliseconds(30)) { () -> AXReadbackWorker.ReadOutcome<String> in
            invocations.withLock { $0 += 1 }
            entered.withLock { $0 = true }
            _ = release.wait(timeout: .now() + .seconds(5))
            return .value("first")
        }
        XCTAssertEqual(first, .timedOut)
        let didEnter = await waitUntil { entered.withLock { $0 } }
        XCTAssertTrue(didEnter)

        let second = await worker.read(budget: .milliseconds(100)) { () -> AXReadbackWorker.ReadOutcome<String> in
            invocations.withLock { $0 += 1 }
            return .value("second")
        }
        XCTAssertEqual(second, .timedOut)
        XCTAssertEqual(invocations.withLock { $0 }, 1, "Must not queue a second blocking call behind a stalled app")
    }

    func testCancellationReturnsCancelledWithoutLeakingGate() async {
        let worker = AXReadbackWorker()
        let release = DispatchSemaphore(value: 0)
        let entered = OSAllocatedUnfairLock(initialState: false)
        defer { release.signal() }

        let task = Task { @MainActor in
            await worker.read(budget: .seconds(2)) { () -> AXReadbackWorker.ReadOutcome<String> in
                entered.withLock { $0 = true }
                _ = release.wait(timeout: .now() + .seconds(5))
                return .value("late")
            }
        }
        let didEnter = await waitUntil { entered.withLock { $0 } }
        XCTAssertTrue(didEnter)
        task.cancel()
        let outcome = await task.value
        XCTAssertEqual(outcome, .cancelled)

        release.signal()
        let recovered = await waitForRecovery(worker, expected: "ok")
        XCTAssertEqual(recovered, .value("ok"))
    }

    func testRecoversAfterStalledOperationFinishes() async {
        let worker = AXReadbackWorker()
        let release = DispatchSemaphore(value: 0)
        let entered = OSAllocatedUnfairLock(initialState: false)
        defer { release.signal() }

        let stalled = await worker.read(budget: .milliseconds(30)) { () -> AXReadbackWorker.ReadOutcome<String> in
            entered.withLock { $0 = true }
            _ = release.wait(timeout: .now() + .seconds(5))
            return .value("stalled")
        }
        XCTAssertEqual(stalled, .timedOut)
        let didEnter = await waitUntil { entered.withLock { $0 } }
        XCTAssertTrue(didEnter)

        release.signal()
        let recovered = await waitForRecovery(worker, expected: "fresh")
        XCTAssertEqual(recovered, .value("fresh"))
    }

    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    private func waitForRecovery(
        _ worker: AXReadbackWorker, expected: String
    ) async -> AXReadbackWorker.ReadOutcome<String> {
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        var latest: AXReadbackWorker.ReadOutcome<String> = .timedOut
        while ContinuousClock.now < deadline {
            latest = await worker.read(budget: .milliseconds(100)) { .value(expected) }
            if latest == .value(expected) { return latest }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return latest
    }
}
