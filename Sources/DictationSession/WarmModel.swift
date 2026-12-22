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
    /// Ends when every load started so far has, including those `release()` forgot.
    private var runningLoads: Task<Void, Never>?
    /// A prewarm refused beside a user, asked again once nobody has the model.
    private var refusedPrewarm: (@MainActor () -> Void)?
    private var idleRelease: Task<Void, Never>?
    /// Each `acquire` not yet matched by `releaseWhenIdle`. A model in use has no idle clock.
    private var users = 0
    /// Bumped by `release`, so a load that started before it is not kept or shared after it.
    private var generation = 0
    /// Counts every `acquire`, so `compileAhead` sees whether a session used the model meanwhile.
    private var acquisitions = 0

    var isHoldingModel: Bool { model != nil }
    var isLoading: Bool { loading != nil }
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
        // A load its callers abandoned still fills memory, so the next one waits instead of doubling it.
        let abandoned = users == 1 ? runningLoads : nil
        let task = Task { [load] in
            defer { if generation == started { loading = nil } }
            await abandoned?.value
            try Task.checkCancellation()
            let loaded = try await load()
            // The right to hold it can end during a load, and nothing later would release it.
            if mayKeep(), generation == started {
                model = loaded
                scheduleIdleRelease()
            }
            return loaded
        }
        loading = task
        // Its own task, so waiting for an older load never keeps this model alive.
        let ended = Task { _ = try? await task.value }
        runningLoads = Task { [runningLoads] in
            await runningLoads?.value
            await ended.value
        }
        return try await task.valueUnlessCancelled()
    }

    func releaseWhenIdle() {
        users = max(0, users - 1)
        scheduleIdleRelease()
        guard users == 0, let retry = refusedPrewarm else { return }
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
        // Nobody waits for it, so a load still queued behind another never starts.
        if users == 0 { loading?.cancel() }
        loading = nil
        generation += 1
        return held
    }

    /// Loads ahead of the next use and starts its idle clock when configured. Nil beside a session in use,
    /// which may hold a model `release()` let go: a load would make a second copy. `retry` then runs
    /// when the last user leaves no model behind.
    @discardableResult
    func prewarm(retry: (@MainActor () -> Void)? = nil) -> Task<Void, Never>? {
        guard users == 0 else {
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
        guard users == 0, model == nil, loading == nil else { return nil }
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
