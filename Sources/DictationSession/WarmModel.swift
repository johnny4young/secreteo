import Foundation

/// Keeps one loaded model ready for the next dictation, only while this app may hold it.
@MainActor
final class WarmModel<Model: Sendable> {
    private let idleLimit: @MainActor () -> Duration?
    private let mayKeep: @MainActor () -> Bool
    private let load: @Sendable () async throws -> Model
    private let sleep: @Sendable (Duration) async throws -> Void
    private var model: Model?
    private var loading: Task<Model, Error>?
    /// Loads still in memory, including any that `release()` let go of.
    private var runningLoads = 0
    /// A prewarm refused while busy, asked again once it would not make a second copy.
    private var refusedPrewarm: (@MainActor () -> Void)?
    private var idleRelease: Task<Void, Never>?
    /// Each `acquire` not yet matched by `releaseWhenIdle`. A model in use has no idle clock.
    private var users = 0
    /// Bumped by `release`, so a load that started before it is not kept or shared after it.
    private var generation = 0
    /// Counts every `acquire`, so `compileAhead` sees whether a session used the model meanwhile.
    private var acquisitions = 0

    var isHoldingModel: Bool { model != nil }
    /// No user, and no load running that a new one could not share.
    private var isFree: Bool { users == 0 && runningLoads == (loading == nil ? 0 : 1) }
    /// The wait the next idle period would get, or nil when the model stays resident.
    var currentIdleLimit: Duration? { idleLimit() }

    init(
        idleLimit: @escaping @MainActor () -> Duration? = { .seconds(600) },
        mayKeep: @escaping @MainActor () -> Bool,
        load: @escaping @Sendable () async throws -> Model,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.idleLimit = idleLimit
        self.mayKeep = mayKeep
        self.load = load
        self.sleep = sleep
    }

    /// Cancelling a caller's task unwinds immediately without discarding the shared in-flight load,
    /// so the model finishes loading in the background and serves the next attempt right away.
    func acquire() async throws -> Model {
        idleRelease?.cancel()
        idleRelease = nil
        users += 1
        acquisitions += 1
        do {
            return try await loadedModel()
        } catch {
            releaseWhenIdle()
            throw error
        }
    }

    private func loadedModel() async throws -> Model {
        if let model { return model }
        try Task.checkCancellation()
        if let loading { return try await loading.valueUnlessCancelled() }
        let started = generation
        runningLoads += 1
        let task = Task { [load] in
            defer {
                runningLoads -= 1
                if generation == started { loading = nil }
                retryRefusedPrewarm()
            }
            do {
                let loaded = try await load()
                // The right to hold it can end during a load, and nothing later would release it.
                if mayKeep(), generation == started {
                    model = loaded
                    scheduleIdleRelease()
                }
                return loaded
            } catch {
                // The same load would fail again; one asked for after a release may not.
                if generation == started, !(error is CancellationError) { refusedPrewarm = nil }
                throw error
            }
        }
        loading = task
        return try await task.valueUnlessCancelled()
    }

    func releaseWhenIdle() {
        users = max(0, users - 1)
        scheduleIdleRelease()
        retryRefusedPrewarm()
    }

    private func retryRefusedPrewarm() {
        guard isFree, let retry = refusedPrewarm else { return }
        refusedPrewarm = nil
        if model == nil { retry() }
    }

    /// A changed limit applies to a model already waiting, including transitions to or from pinned residency.
    func idleLimitChanged() {
        if model != nil, users == 0 { scheduleIdleRelease() }
    }

    private func scheduleIdleRelease() {
        idleRelease?.cancel()
        idleRelease = nil
        guard users == 0, model != nil, let limit = currentIdleLimit else { return }
        idleRelease = Task { [weak self, sleep] in
            try? await sleep(limit)
            guard !Task.isCancelled else { return }
            self?.model = nil
        }
    }

    /// Says whether it let go of a model or a load. An already-running load still delivers
    /// to sessions that started before `release()`, without caching or sharing it afterwards.
    @discardableResult
    func release() -> Bool {
        let held = model != nil || loading != nil
        idleRelease?.cancel()
        idleRelease = nil
        model = nil
        loading = nil
        generation += 1
        return held
    }

    /// Loads ahead of the next use and starts its idle clock when configured. Nil beside a session or a load
    /// that `release()` let go of: this one would make a second copy. `retry` then runs once both are gone,
    /// unless a model is held. Only a prewarm holds back; a session always loads at once.
    @discardableResult
    func prewarm(retry: (@MainActor () -> Void)? = nil) -> Task<Void, Never>? {
        guard isFree else {
            refusedPrewarm = retry
            return nil
        }
        refusedPrewarm = nil
        return Task {
            guard (try? await acquire()) != nil else { return }
            releaseWhenIdle()
        }
    }

    /// Loads once so Core ML compiles the model before the first dictation, then lets it go.
    /// A session that used the model during the load keeps its usual idle clock instead.
    /// The task says whether the load finished.
    @discardableResult
    func compileAhead() -> Task<Bool, Never>? {
        guard isFree, model == nil, loading == nil else { return nil }
        let before = acquisitions
        return Task {
            guard mayKeep(), (try? await acquire()) != nil else { return false }
            users = max(0, users - 1)
            guard users == 0 else { return true }
            if acquisitions == before + 1 { model = nil } else { scheduleIdleRelease() }
            return true
        }
    }
}
