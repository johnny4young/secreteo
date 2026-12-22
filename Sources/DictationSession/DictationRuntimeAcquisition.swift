import Foundation

/// Session-owned model acquisition that runs beside microphone capture. Its
/// lease is always adopted or finished, including one that resolves after
/// the session was cancelled.
@MainActor
final class DictationRuntimeAcquisition {
    private let acquire: () async throws -> LiveTranscriptionRuntime
    private var task: Task<LiveTranscriptionRuntime, Error>?
    private var adopted: LiveTranscriptionRuntime?

    init(acquire: @escaping () async throws -> LiveTranscriptionRuntime) {
        self.acquire = acquire
    }

    func start() {
        guard task == nil else { return }
        let acquire = acquire
        task = Task { try await acquire() }
    }

    /// Cancelling the waiting session also cancels the load request, without waiting for it to return.
    func runtime() async throws -> LiveTranscriptionRuntime {
        start()
        guard let task else { throw CancellationError() }
        let runtime = try await withTaskCancellationHandler {
            try await task.valueUnlessCancelled()
        } onCancel: {
            task.cancel()
        }
        adopted = runtime
        return runtime
    }

    /// Never waits for a load still in flight, which would keep the capture lease from the next session.
    func settle() {
        if let adopted {
            self.adopted = nil
            adopted.finish()
            return
        }
        guard let task else { return }
        self.task = nil
        task.cancel()
        Task {
            if let late = try? await task.value { late.finish() }
        }
    }
}
