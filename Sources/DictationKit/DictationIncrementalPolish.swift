import Foundation

/// Policy inputs that determine whether a cached chunk rewrite may be reused.
public struct DictationPolishPolicyKey: Equatable, Hashable, Sendable {
    public let mode: DictationTextMode
    public let recipe: String?
    public let replacements: [DictationReplacement]
    public let vocabulary: [String]
    public let writesAmounts: Bool

    public init(
        mode: DictationTextMode,
        recipe: String? = nil,
        replacements: [DictationReplacement] = [],
        vocabulary: [String] = [],
        writesAmounts: Bool = true
    ) {
        self.mode = mode
        self.recipe = recipe
        self.replacements = replacements
        self.vocabulary = vocabulary
        self.writesAmounts = writesAmounts
    }

    func chunks(
        of cleanText: String, literalPhrases: [String], minCharacters: Int
    ) -> [DictationPolishChunker.Chunk] {
        DictationPolishChunker.chunk(
            cleanText, minCharacters: minCharacters,
            keepingWhole: replacements.map(\.replacement) + vocabulary + literalPhrases)
    }
}

public struct DictationIncrementalPolishResult: Equatable, Sendable {
    public let text: String
    public let chunkCount: Int
    public let polishedChunkCount: Int
    public let reusedChunkCount: Int
    public let fallbackReasons: [String]
    public let firstSkip: DictationPolishSkip?

    public init(
        text: String,
        chunkCount: Int,
        polishedChunkCount: Int,
        reusedChunkCount: Int,
        fallbackReasons: [String],
        firstSkip: DictationPolishSkip?
    ) {
        self.text = text
        self.chunkCount = chunkCount
        self.polishedChunkCount = polishedChunkCount
        self.reusedChunkCount = reusedChunkCount
        self.fallbackReasons = fallbackReasons
        self.firstSkip = firstSkip
    }
}

/// Sequential (max-1 concurrency) incremental Polish runner with prefix invalidation and cache reuse.
@MainActor
public final class DictationIncrementalPolish {
    public typealias ChunkPolisher = @Sendable (String, DictationPolishOptions) async -> DictationPolishOutcome

    private struct CacheKey: Hashable, Sendable {
        let text: String
        let policy: DictationPolishPolicyKey
        let literalPhrases: [String]
    }

    private struct PendingWork {
        let key: CacheKey
        let previousEntry: (chunk: DictationPolishChunker.Chunk, key: CacheKey)?
    }

    private struct PendingUpdate {
        let policy: DictationPolishPolicyKey
        let prepare: @Sendable () -> (cleanText: String, literalPhrases: [String])
    }

    private struct InFlight {
        let id: UUID
        let key: CacheKey
        let generation: Int
        let task: Task<DictationPolishOutcome?, Never>
    }

    private var policy: DictationPolishPolicyKey?
    private var cache: [CacheKey: DictationPolishOutcome] = [:]
    private var lastChunkTexts: [String] = []
    private var queue: [PendingWork] = []
    private var inFlight: InFlight?
    private var generation = 0
    private var activePolisher: ChunkPolisher?
    private var perChunkTimeout: Duration = PolishDictation.timeout
    private let streamsFrom: Int
    private let minCharacters: Int
    private let failurePause: Duration
    private var pausedUntil: ContinuousClock.Instant?
    private var dispatches = false
    private var preparing: Task<Void, Never>?
    private var pendingUpdate: PendingUpdate?

    public var isIdle: Bool {
        activePolisher == nil && cache.isEmpty && inFlight == nil && queue.isEmpty
    }

    /// Text up to `streamsFrom` characters waits for Stop and goes out whole, so a later sentence can still fix it.
    /// After a failure nothing is sent for `failurePause`: engines may limit requests made in a short window.
    public init(
        streamsFrom: Int = DictationPolishChunker.defaultTargetCharacters,
        minCharacters: Int = DictationPolishChunker.defaultMinimumCharacters,
        failurePause: Duration = .seconds(10)
    ) {
        self.streamsFrom = streamsFrom
        self.minCharacters = minCharacters
        self.failurePause = failurePause
    }

    public func configure(
        polisher: @escaping ChunkPolisher,
        perChunkTimeout: Duration = PolishDictation.timeout
    ) {
        cancel()
        activePolisher = polisher
        self.perChunkTimeout = perChunkTimeout
        pausedUntil = nil
        dispatches = true
    }

    /// Stop was requested: the running chunk may end, but nothing else starts until `finish`.
    public func stopDispatching() {
        stopPreparing()
        queue = []
        dispatches = false
    }

    /// Runs `prepare` off the main actor, then updates; text that arrives meanwhile replaces what waits.
    public func schedule(
        policy: DictationPolishPolicyKey,
        prepare: @escaping @Sendable () -> (cleanText: String, literalPhrases: [String])
    ) {
        guard dispatches else { return }
        pendingUpdate = PendingUpdate(policy: policy, prepare: prepare)
        guard preparing == nil else { return }
        preparing = Task { @MainActor [weak self] in
            while let next = self?.pendingUpdate {
                self?.pendingUpdate = nil
                guard let minCharacters = self?.minCharacters else { return }
                let input = await Task.detached {
                    let text = next.prepare()
                    let chunks = next.policy.chunks(
                        of: text.cleanText, literalPhrases: text.literalPhrases, minCharacters: minCharacters)
                    return (cleanText: text.cleanText, literalPhrases: text.literalPhrases, chunks: chunks)
                }.value
                guard !Task.isCancelled else { return }
                self?.update(
                    chunks: input.chunks, characters: input.cleanText.count,
                    literalPhrases: input.literalPhrases, policy: next.policy)
            }
            self?.preparing = nil
        }
    }

    private func stopPreparing() {
        preparing?.cancel()
        preparing = nil
        pendingUpdate = nil
    }

    /// Reconciles the latest confirmed clean prefix against cached/in-flight work.
    public func update(
        cleanText: String,
        literalPhrases: [String],
        policy nextPolicy: DictationPolishPolicyKey
    ) {
        update(
            chunks: nextPolicy.chunks(of: cleanText, literalPhrases: literalPhrases, minCharacters: minCharacters),
            characters: cleanText.count, literalPhrases: literalPhrases, policy: nextPolicy)
    }

    private func update(
        chunks: [DictationPolishChunker.Chunk],
        characters: Int,
        literalPhrases: [String],
        policy nextPolicy: DictationPolishPolicyKey
    ) {
        guard dispatches, characters > streamsFrom else { return }
        if policy != nextPolicy {
            invalidateCacheAndInFlight()
            policy = nextPolicy
        }
        guard !chunks.isEmpty else {
            invalidateCacheAndInFlight()
            return
        }
        var eligible: [(chunk: DictationPolishChunker.Chunk, key: CacheKey)] = []
        for index in chunks.indices {
            let chunk = chunks[index]
            let isFollowed = index < chunks.count - 1
            let isClosedChunk = chunk.endsSentence && chunk.text.count >= minCharacters
            guard isFollowed || isClosedChunk else { continue }
            eligible.append((chunk, makeKey(text: chunk.text, policy: nextPolicy, literalPhrases: literalPhrases)))
        }
        // When an earlier chunk changes mid-session, evict downstream cache/in-flight so stale context is dropped.
        let firstChanged = eligible.indices.first {
            $0 >= lastChunkTexts.count || eligible[$0].chunk.text != lastChunkTexts[$0]
        } ?? eligible.count
        let validKeys = Set(eligible.prefix(firstChanged).map(\.key))
        cache = cache.filter { validKeys.contains($0.key) }
        if let current = inFlight, !validKeys.contains(current.key) {
            cancelInFlight()
        }
        lastChunkTexts = eligible.map(\.chunk.text)
        queue = []
        for index in eligible.indices {
            let entry = eligible[index]
            if cache[entry.key] != nil || inFlight?.key == entry.key { continue }
            let previousEntry = index > 0 ? eligible[index - 1] : nil
            queue.append(PendingWork(key: entry.key, previousEntry: previousEntry))
        }
        pumpQueue()
    }

    public func invalidate() {
        stopPreparing()
        invalidateCacheAndInFlight()
        policy = nil
    }

    public func cancel() {
        stopPreparing()
        invalidateCacheAndInFlight()
        policy = nil
        activePolisher = nil
        dispatches = false
    }

    /// Completes any missing or revised chunks within `releaseDeadline` and stitches the output.
    public func finish(
        cleanText: String,
        literalPhrases: [String],
        policy nextPolicy: DictationPolishPolicyKey,
        polisher fallbackPolisher: ChunkPolisher? = nil,
        releaseDeadline: Duration = .seconds(5)
    ) async -> DictationIncrementalPolishResult {
        let polisher = activePolisher ?? fallbackPolisher
        let deadline = ContinuousClock.now.advanced(by: releaseDeadline)
        stopDispatching()
        if policy != nextPolicy {
            invalidateCacheAndInFlight()
            policy = nextPolicy
        }
        let sentences = nextPolicy.chunks(
            of: cleanText, literalPhrases: literalPhrases, minCharacters: minCharacters)
        func key(for chunk: DictationPolishChunker.Chunk) -> CacheKey {
            makeKey(text: chunk.text, policy: nextPolicy, literalPhrases: literalPhrases)
        }
        // Taken before waiting: a session that starts meanwhile bumps it and ends this release.
        let startedGeneration = generation
        await settleInFlight(neededBy: Set(sentences.map(key(for:))), deadline: deadline)
        let chunks = DictationPolishChunker.coalescing(sentences) { cache[key(for: $0)] != nil }
        guard !chunks.isEmpty else {
            return DictationIncrementalPolishResult(
                text: cleanText, chunkCount: 0, polishedChunkCount: 0,
                reusedChunkCount: 0, fallbackReasons: [], firstSkip: nil)
        }
        let context = FinishContext(
            policy: nextPolicy,
            polisher: polisher,
            preExistingKeys: Set(cache.keys),
            generation: startedGeneration,
            deadline: deadline)
        var resolvedTexts: [String] = []
        var polishedCount = 0
        var reusedCount = 0
        var fallbackReasons: [String] = []
        var firstSkip: DictationPolishSkip?

        for index in chunks.indices {
            guard !Task.isCancelled, generation == context.generation else { break }
            let chunk = chunks[index]
            let previousContext = index > 0
                ? DictationPolishChunker.contextTail(from: resolvedTexts[index - 1])
                : nil
            let step = await resolveChunk(key: key(for: chunk), previousContext: previousContext, context: context)
            guard !Task.isCancelled, generation == context.generation else { break }
            if step.reused { reusedCount += 1 }
            switch step.outcome {
            case .polished(let text):
                polishedCount += 1
                resolvedTexts.append(text)
            case .kept(let skip):
                resolvedTexts.append(chunk.text)
                fallbackReasons.append(skip.diagnosticTag)
                if firstSkip == nil { firstSkip = skip }
            }
        }
        guard resolvedTexts.count == chunks.count else {
            return DictationIncrementalPolishResult(
                text: cleanText, chunkCount: chunks.count, polishedChunkCount: 0,
                reusedChunkCount: reusedCount, fallbackReasons: fallbackReasons, firstSkip: firstSkip ?? .failed)
        }
        return DictationIncrementalPolishResult(
            text: DictationPolishChunker.stitch(chunks, texts: resolvedTexts),
            chunkCount: chunks.count, polishedChunkCount: polishedCount,
            reusedChunkCount: reusedCount, fallbackReasons: fallbackReasons, firstSkip: firstSkip)
    }

    private struct FinishContext {
        let policy: DictationPolishPolicyKey
        let polisher: ChunkPolisher?
        let preExistingKeys: Set<CacheKey>
        let generation: Int
        let deadline: ContinuousClock.Instant
    }

    private func resolveChunk(
        key: CacheKey,
        previousContext: String?,
        context: FinishContext
    ) async -> (outcome: DictationPolishOutcome, reused: Bool) {
        guard !Task.isCancelled, generation == context.generation else { return (.kept(.failed), false) }
        if let cached = cache[key] {
            return (cached, context.preExistingKeys.contains(key))
        }
        guard let polisher = context.polisher else { return (.kept(.failed), false) }
        let remaining = ContinuousClock.now.duration(to: context.deadline)
        guard !Task.isCancelled, remaining > .zero else { return (.kept(.timedOut), false) }
        let options = makeOptions(
            policy: context.policy, literalPhrases: key.literalPhrases, previousContext: previousContext)
        let task = launchTask(
            text: key.text, options: options, writesAmounts: context.policy.writesAmounts, polisher: polisher)
        let taskID = UUID()
        inFlight = InFlight(id: taskID, key: key, generation: generation, task: task)
        let result = await awaitWithDeadline(task, limit: min(perChunkTimeout, remaining))
        if inFlight?.id == taskID { inFlight = nil }
        guard let result else { return (.kept(.timedOut), false) }
        if generation == context.generation { cache[key] = result }
        return (result, false)
    }

    /// Waits for the running chunk when the final text still has it, so its work is not thrown away.
    private func settleInFlight(neededBy keys: Set<CacheKey>, deadline: ContinuousClock.Instant) async {
        if let current = inFlight, keys.contains(current.key) {
            let settledGeneration = generation
            let result = await awaitWithDeadline(current.task, limit: ContinuousClock.now.duration(to: deadline))
            guard generation == settledGeneration else { return }
            if let result { cache[current.key] = result }
        }
        clearInFlight()
        // A model that was cold or busy while listening gets another try.
        cache = cache.filter { !$0.value.mayPassOnRetry }
    }

    private func pumpQueue() {
        guard dispatches, inFlight == nil,
              pausedUntil.map({ $0 <= .now }) ?? true,
              let polisher = activePolisher,
              let currentPolicy = policy,
              !queue.isEmpty else { return }
        let work = queue.removeFirst()
        let previousContext = work.previousEntry.flatMap {
            DictationPolishChunker.contextTail(from: bestText(for: $0))
        }
        let options = makeOptions(
            policy: currentPolicy,
            literalPhrases: work.key.literalPhrases,
            previousContext: previousContext)
        let taskID = UUID()
        let currentGeneration = generation
        let task = launchTask(
            text: work.key.text, options: options,
            writesAmounts: currentPolicy.writesAmounts, polisher: polisher)
        inFlight = InFlight(id: taskID, key: work.key, generation: currentGeneration, task: task)
        Task { @MainActor [weak self] in
            let result = await task.value
            guard let self,
                  self.generation == currentGeneration,
                  self.inFlight?.id == taskID else { return }
            self.inFlight = nil
            if let result {
                self.cache[work.key] = result
                if result.mayPassOnRetry { self.pausedUntil = .now.advanced(by: self.failurePause) }
            }
            self.pumpQueue()
        }
    }

    private func launchTask(
        text: String,
        options: DictationPolishOptions,
        writesAmounts: Bool,
        polisher: @escaping ChunkPolisher
    ) -> Task<DictationPolishOutcome?, Never> {
        // Best-effort max-1 backend execution: relies on cooperative cancellation; late results are dropped.
        Task.detached {
            guard !Task.isCancelled else { return nil }
            let outcome = await PolishDictation.$writesAmounts.withValue(writesAmounts) {
                await polisher(text, options)
            }
            return Task.isCancelled ? nil : outcome
        }
    }

    /// Nil when the deadline wins. The group waits for `task`, so only cancelling it lets the deadline hold.
    private func awaitWithDeadline(
        _ task: Task<DictationPolishOutcome?, Never>,
        limit: Duration
    ) async -> DictationPolishOutcome? {
        guard limit > .zero, !Task.isCancelled else {
            task.cancel()
            return nil
        }
        return await withTaskGroup(of: DictationPolishOutcome?.self) { group in
            group.addTask { await task.value }
            group.addTask {
                try? await Task.sleep(for: limit)
                return nil
            }
            let first = await group.next().flatMap { $0 }
            if first == nil { task.cancel() }
            group.cancelAll()
            return first
        }
    }

    private func makeKey(
        text: String,
        policy: DictationPolishPolicyKey,
        literalPhrases: [String]
    ) -> CacheKey {
        let filtered = literalPhrases.filter {
            DictationPolishFidelity.containsWord($0, in: text, caseSensitive: false)
        }
        return CacheKey(text: text, policy: policy, literalPhrases: filtered)
    }

    private func makeOptions(
        policy: DictationPolishPolicyKey,
        literalPhrases: [String],
        previousContext: String?
    ) -> DictationPolishOptions {
        DictationPolishOptions(
            protectedTerms: policy.replacements.map(\.replacement),
            vocabulary: policy.vocabulary,
            literalPhrases: literalPhrases,
            recipe: policy.recipe,
            accentCorrections: policy.replacements,
            previousContext: previousContext)
    }

    private func bestText(for entry: (chunk: DictationPolishChunker.Chunk, key: CacheKey)) -> String {
        if case .polished(let text) = cache[entry.key] { return text }
        return entry.chunk.text
    }

    private func invalidateCacheAndInFlight() {
        generation += 1
        queue = []
        cache = [:]
        lastChunkTexts = []
        inFlight?.task.cancel()
        inFlight = nil
    }

    private func clearInFlight() {
        inFlight?.task.cancel()
        inFlight = nil
    }

    private func cancelInFlight() {
        generation += 1
        clearInFlight()
    }
}

private extension DictationPolishOutcome {
    /// False for a rewrite and for a rejection the same text would meet again.
    var mayPassOnRetry: Bool {
        switch self {
        case .kept(.timedOut), .kept(.failed), .kept(.unavailable): true
        case .polished, .kept: false
        }
    }
}
