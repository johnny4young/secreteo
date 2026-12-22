import Foundation

/// Keeps one loaded model ready for the next dictation, only while this app may hold it.
@MainActor
final class WarmModel<Model: Sendable> {
    private let idleLimit: @MainActor () -> Duration?
    private let mayKeep: @MainActor () -> Bool
    private let load: @Sendable () async throws -> Model
    private let sleep: @Sendable (Duration) async throws -> Void
    private var model: Model?
    private var loading: Task<Void, Never>?
    private var waitersByGeneration: [Int: [UUID: CheckedContinuation<Model, Error>]] = [:]
    private var idleRelease: Task<Void, Never>?
    /// Each `acquire` not yet matched by `releaseWhenIdle`. A model in use has no idle clock.
    private var users = 0
    /// Bumped by `release`, so a load that started before it is not kept or shared after it.
    private var generation = 0
    /// Counts every `acquire`, so `compileAhead` sees whether a session used the model meanwhile.
    private var acquisitions = 0

    var isHoldingModel: Bool { model != nil }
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
            users = max(0, users - 1)
            scheduleIdleRelease()
            throw error
        }
    }

    private func loadedModel() async throws -> Model {
        if let model { return model }
        try Task.checkCancellation()
        let loadGeneration = ensureLoading()
        let waiterID = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if let model, generation == loadGeneration {
                    continuation.resume(returning: model)
                    return
                }
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                waitersByGeneration[loadGeneration, default: [:]][waiterID] = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelWaiter(waiterID, generation: loadGeneration)
            }
        }
    }

    private func ensureLoading() -> Int {
        let started = generation
        guard loading == nil else { return started }
        loading = Task { [weak self, load] in
            do {
                let loaded = try await load()
                self?.finishLoad(.success(loaded), generation: started)
            } catch {
                self?.finishLoad(.failure(error), generation: started)
            }
        }
        return started
    }

    private func finishLoad(_ result: Result<Model, Error>, generation started: Int) {
        let pending = waitersByGeneration.removeValue(forKey: started) ?? [:]
        let isCurrent = generation == started
        if isCurrent { loading = nil }
        switch result {
        case .success(let loaded):
            // The right to hold it can end during a load, and nothing later would release it.
            if isCurrent, mayKeep() {
                model = loaded
                scheduleIdleRelease()
            }
            for continuation in pending.values {
                continuation.resume(returning: loaded)
            }
        case .failure(let error):
            for continuation in pending.values {
                continuation.resume(throwing: error)
            }
        }
    }

    private func cancelWaiter(_ id: UUID, generation loadGeneration: Int) {
        guard let continuation = waitersByGeneration[loadGeneration]?.removeValue(forKey: id) else { return }
        if waitersByGeneration[loadGeneration]?.isEmpty == true {
            waitersByGeneration.removeValue(forKey: loadGeneration)
        }
        continuation.resume(throwing: CancellationError())
    }

    func releaseWhenIdle() {
        users = max(0, users - 1)
        scheduleIdleRelease()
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

    /// Loads ahead of the next use and starts its idle clock when configured. Nil beside a session in use,
    /// which may hold a model `release()` let go: a load would make a second copy.
    @discardableResult
    func prewarm() -> Task<Void, Never>? {
        guard users == 0 else { return nil }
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
