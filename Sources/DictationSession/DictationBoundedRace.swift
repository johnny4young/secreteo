import Foundation

/// Races an already-started `Task` against a deadline without waiting for the task
/// to honor cancellation. When the budget expires, the task throws, or the caller is
/// cancelled, returns `nil` immediately and cancels the task.
@MainActor
enum DictationBoundedRace {
    @MainActor
    private final class Gate<Value: Sendable> {
        private var continuation: CheckedContinuation<Value?, Never>?
        private var timer: Task<Void, Never>?
        private var settled = false
        private var pendingValue: Value?

        func arm(
            _ continuation: CheckedContinuation<Value?, Never>,
            timer: Task<Void, Never>
        ) {
            if settled {
                timer.cancel()
                continuation.resume(returning: pendingValue)
                return
            }
            self.continuation = continuation
            self.timer = timer
        }

        func finish(_ value: Value?) {
            guard !settled else { return }
            settled = true
            timer?.cancel()
            timer = nil
            if let continuation {
                self.continuation = nil
                continuation.resume(returning: value)
            } else {
                pendingValue = value
            }
        }
    }

    static func awaitValue<Value: Sendable>(
        _ task: Task<Value, Never>,
        budget: Duration
    ) async -> Value? {
        guard !Task.isCancelled else {
            task.cancel()
            return nil
        }
        let gate = Gate<Value>()
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let timer = Task.detached {
                    try? await Task.sleep(for: budget)
                    await gate.finish(nil)
                }
                gate.arm(continuation, timer: timer)
                Task.detached {
                    let value = await task.value
                    await gate.finish(value)
                }
            }
        } onCancel: {
            task.cancel()
            Task { @MainActor in
                gate.finish(nil)
            }
        }
        guard !Task.isCancelled else {
            task.cancel()
            return nil
        }
        if result == nil { task.cancel() }
        return result
    }

    static func awaitValue<Value: Sendable>(
        _ task: Task<Value, Error>,
        budget: Duration
    ) async -> Value? {
        guard !Task.isCancelled else {
            task.cancel()
            return nil
        }
        let gate = Gate<Value>()
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let timer = Task.detached {
                    try? await Task.sleep(for: budget)
                    await gate.finish(nil)
                }
                gate.arm(continuation, timer: timer)
                Task.detached {
                    let value = try? await task.value
                    await gate.finish(value)
                }
            }
        } onCancel: {
            task.cancel()
            Task { @MainActor in
                gate.finish(nil)
            }
        }
        guard !Task.isCancelled else {
            task.cancel()
            return nil
        }
        if result == nil { task.cancel() }
        return result
    }
}
