import Foundation

/// Session-owned model acquisition that runs beside microphone capture. Its
/// lease is always adopted or finished, including one that resolves after
/// the session was cancelled, without blocking session teardown on a slow loader.
@MainActor
final class DictationRuntimeAcquisition {
    private let acquire: () async throws -> LiveTranscriptionRuntime
    private var task: Task<Void, Never>?
    private var outcome: Result<LiveTranscriptionRuntime, Error>?
    private var waiter: CheckedContinuation<LiveTranscriptionRuntime, Error>?
    private var adopted: LiveTranscriptionRuntime?
    private var settled = false

    init(acquire: @escaping () async throws -> LiveTranscriptionRuntime) {
        self.acquire = acquire
    }

    func start() {
        guard task == nil, outcome == nil, !settled else { return }
        let acquire = acquire
        task = Task {
            let result: Result<LiveTranscriptionRuntime, Error>
            do {
                result = .success(try await acquire())
            } catch {
                result = .failure(error)
            }
            self.complete(result)
        }
    }

    /// Cancelling the waiting session cancels the load request and unwinds immediately
    /// even if an underlying loader ignores cancellation; `settle()` retires any late result.
    func runtime() async throws -> LiveTranscriptionRuntime {
        start()
        if let outcome {
            try Task.checkCancellation()
            let runtime = try outcome.get()
            self.outcome = nil
            adopted = runtime
            return runtime
        }
        let runtime = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if let outcome {
                    self.outcome = nil
                    continuation.resume(with: outcome)
                    return
                }
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                waiter = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelPending()
            }
        }
        adopted = runtime
        return runtime
    }

    /// Finishes an adopted runtime synchronously; a cancelled load still in flight
    /// retires its late runtime when it completes instead of holding the session lease.
    func settle() {
        settled = true
        if let adopted {
            self.adopted = nil
            adopted.finish()
            return
        }
        if case .success(let late) = outcome {
            outcome = nil
            late.finish()
            return
        }
        outcome = nil
        cancelPending()
    }

    private func cancelPending() {
        task?.cancel()
        guard let waiter else { return }
        self.waiter = nil
        waiter.resume(throwing: CancellationError())
    }

    private func complete(_ result: Result<LiveTranscriptionRuntime, Error>) {
        task = nil
        if let waiter {
            self.waiter = nil
            waiter.resume(with: result)
            return
        }
        if settled {
            if case .success(let late) = result { late.finish() }
            return
        }
        outcome = result
    }
}
