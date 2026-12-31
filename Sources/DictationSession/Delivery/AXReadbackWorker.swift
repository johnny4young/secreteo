import ApplicationServices
import Foundation
import os

/// Runs blocking Accessibility IPC for external processes on a dedicated serial
/// GCD queue so a hung app cannot stall `@MainActor` or Swift's cooperative pool.
final class AXReadbackWorker: Sendable {
    enum ReadOutcome<Value: Sendable>: Sendable {
        case value(Value)
        case empty
        case timedOut
        case cancelled
    }

    static let readBudget: Duration = .milliseconds(150)

    private let queue = DispatchQueue(label: "com.johnny4young.secreteo.ax-readback", qos: .userInitiated)
    private let inFlight = OSAllocatedUnfairLock(initialState: false)

    /// Accessibility answers queries about the calling process on the calling
    /// thread; self or mismatched PIDs must stay synchronous on `@MainActor`.
    static func shouldRunOffMain(
        expectedPID: pid_t?,
        elementPID: pid_t,
        ownPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> Bool {
        guard let expectedPID, expectedPID > 0, expectedPID != ownPID else { return false }
        return elementPID == expectedPID
    }

    @MainActor
    func read<Value: Sendable>(
        budget: Duration = AXReadbackWorker.readBudget,
        operation: @escaping @Sendable () -> ReadOutcome<Value>
    ) async -> ReadOutcome<Value> {
        guard !Task.isCancelled else { return .cancelled }
        let acquired = inFlight.withLock { active -> Bool in
            if active { return false }
            active = true
            return true
        }
        guard acquired else { return .timedOut }
        let queue = self.queue
        let inFlight = self.inFlight
        let task = Task<ReadOutcome<Value>, Never> {
            await withCheckedContinuation { continuation in
                queue.async {
                    let outcome: ReadOutcome<Value> = {
                        defer { inFlight.withLock { $0 = false } }
                        return operation()
                    }()
                    continuation.resume(returning: outcome)
                }
            }
        }
        let result = await DictationBoundedRace.awaitValue(task, budget: budget)
        guard !Task.isCancelled else { return .cancelled }
        return result ?? .timedOut
    }
}

extension AXReadbackWorker.ReadOutcome: Equatable where Value: Equatable {}
