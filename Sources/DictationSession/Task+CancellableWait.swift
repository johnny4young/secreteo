extension Task where Failure == any Error {
    /// Waits for the value, but throws as soon as the caller is cancelled and leaves the task running.
    func valueUnlessCancelled() async throws -> Success {
        let (values, continuation) = AsyncThrowingStream<Success, any Error>.makeStream()
        Task<Void, Never> {
            do {
                continuation.yield(try await value)
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        for try await value in values { return value }
        throw _Concurrency.CancellationError()
    }
}
