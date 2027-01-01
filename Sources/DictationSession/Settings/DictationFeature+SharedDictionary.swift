import DictationKit
import Foundation
import Observation
import SwiftUI
import Synchronization

enum SharedDictionaryStatus: Equatable {
    case idle
    case synced
    case unavailable(SharedDictionaryUnavailableReason)
    case replacementsUnreadable
}

final class SyncGeneration: Sendable {
    private let value = Mutex(0)

    var current: Int { value.withLock { $0 } }

    func bump() {
        value.withLock { $0 += 1 }
    }
}

@MainActor
@Observable
final class SharedDictionarySyncState {
    var showsConsent = false
    var status: SharedDictionaryStatus = .idle
    @ObservationIgnored var store = DictationSharedDictionaryStore(
        root: FileManager.default.temporaryDirectory
            .appendingPathComponent("shared-dictionary-unconfigured", isDirectory: true),
        isSandboxed: true)
    @ObservationIgnored var localEpoch = 0
    @ObservationIgnored let generation = SyncGeneration()
    @ObservationIgnored var isApplyingRemote = false
    @ObservationIgnored var syncTask: Task<Void, Never>?
    @ObservationIgnored var needsResync = false
    @ObservationIgnored var lastTimestamp: Date?
    @ObservationIgnored var retryTask: Task<Void, Never>?
    @ObservationIgnored var retryDelay = Duration.seconds(5)
    @ObservationIgnored var retries = 0

    func cancelRetry() {
        retryTask?.cancel()
        retryTask = nil
        retries = 0
    }
}

extension DictationFeature {
    static let sharedDictionaryPortavozKey = "sharedDictionaryPortavozEnabled"
    static let sharedDictionaryBaselineKey = "sharedDictionaryPortavozBaseline"

    func configureSharedDictionary(identifier: String, usesTemporaryStore: Bool, arguments: [String]) {
        let usesRealShared = DictationOwnershipCoordinator.usesRealOwner(
            identifier: identifier, usesTemporaryStore: usesTemporaryStore)
        let sharedScratchRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("shared-dictionary-\(UUID().uuidString)", isDirectory: true)
        let resolvedSharedRoot = environment.sharedDictionaryRoot
            ?? (usesRealShared ? DictationSharedDictionaryStore.defaultRoot : sharedScratchRoot)
        if usesTemporaryStore, !usesRealShared, arguments.contains("-seed-dictation-corrupt-shared-dictionary") {
            try? FileManager.default.createDirectory(
                at: resolvedSharedRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? Data("{".utf8).write(
                to: resolvedSharedRoot.appendingPathComponent(DictationSharedDictionaryStore.fileName))
        }
        sharedDictionary.store = DictationSharedDictionaryStore(
            root: resolvedSharedRoot,
            isSandboxed: environment.sharedDictionaryIsSandboxed)
        controller.onDictionaryLearned = { [weak self] in self?.localDictionaryDidChange() }
    }

    var isSharedDictionaryEnabled: Bool {
        _ = preferenceRevision
        return defaults.bool(forKey: Self.sharedDictionaryPortavozKey)
    }

    var sharedDictionaryBinding: Binding<Bool> {
        Binding(
            get: { self.isSharedDictionaryEnabled },
            set: { enabled in
                if enabled {
                    if !self.isSharedDictionaryEnabled {
                        self.sharedDictionary.showsConsent = true
                    }
                } else {
                    self.disableSharedDictionary()
                }
            })
    }

    var sharedDictionaryStatusMessage: String? {
        guard isSharedDictionaryEnabled else { return nil }
        switch sharedDictionary.status {
        case .idle, .synced, .unavailable(.cancelled):
            return nil
        case .replacementsUnreadable:
            return L10n.text(
                "Vocabulary is syncing, but Text Replacements paused until you reset the unreadable list.")
        case .unavailable(.newerVersion):
            return L10n.text("Shared dictionary requires a newer version of Secreteo.")
        case .unavailable(.sandboxed):
            return L10n.text("Shared dictionary is unavailable in this sandboxed build.")
        case .unavailable(.lockUnsupported):
            return L10n.text("Shared dictionary locking is not supported on this volume.")
        case .unavailable(.lockBusy):
            return L10n.text("Shared dictionary is busy. Secreteo will try again.")
        case .unavailable(.corruptFile):
            return L10n.text("The shared dictionary file could not be read and was left unchanged.")
        case .unavailable(.ioError):
            return L10n.text("Could not access the shared dictionary file.")
        }
    }

    func confirmEnableSharedDictionary() {
        sharedDictionary.showsConsent = false
        store([Self.sharedDictionaryPortavozKey: true])
        scheduleSharedDictionarySync()
    }

    func cancelEnableSharedDictionary() {
        sharedDictionary.showsConsent = false
    }

    func disableSharedDictionary() {
        sharedDictionary.showsConsent = false
        sharedDictionary.localEpoch += 1
        sharedDictionary.generation.bump()
        sharedDictionary.cancelRetry()
        store([Self.sharedDictionaryPortavozKey: false])
        pauseSharedDictionaryBaseline()
        sharedDictionary.status = .idle
        sharedDictionary.needsResync = false
    }

    func localDictionaryDidChange() {
        sharedDictionary.localEpoch += 1
        // While sharing is off this only dates the edit, and only if a paused baseline exists.
        guard var baseline = storedSharedDictionaryBaseline
            ?? (isSharedDictionaryEnabled ? SharedDictionaryBaseline() : nil) else { return }
        if baseline.isPaused { forgetMissingEntries(in: &baseline) }
        baseline.editedAtMs = DictationSharedDictionary.milliseconds(of: environment.now())
        saveSharedDictionaryBaseline(baseline)
        scheduleSharedDictionarySync()
    }

    /// A reset empties an unreadable list; it deletes no rule, so the shared ones come back.
    func forgetSharedReplacements() {
        guard var baseline = storedSharedDictionaryBaseline else { return }
        baseline.replacements = nil
        saveSharedDictionaryBaseline(baseline)
    }

    /// Joins an in-flight sync by asking it to run once more; the task ends when no rerun is left.
    @discardableResult
    func scheduleSharedDictionarySync() -> Task<Void, Never>? {
        guard isSharedDictionaryEnabled else { return nil }
        if let running = sharedDictionary.syncTask {
            sharedDictionary.needsResync = true
            return running
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.drainSharedDictionarySync()
        }
        sharedDictionary.syncTask = task
        return task
    }

    private func drainSharedDictionarySync() async {
        let finished = pendingWrites.begin()
        defer {
            finished()
            sharedDictionary.syncTask = nil
        }
        repeat {
            sharedDictionary.needsResync = false
            await runSingleSharedDictionarySync()
        } while sharedDictionary.needsResync
    }

    /// Bounded: later edits and activations also sync, so a lock nobody releases must not poll forever.
    private func retrySharedDictionarySync() {
        guard sharedDictionary.retries < 5 else { return }
        sharedDictionary.retries += 1
        sharedDictionary.retryTask?.cancel()
        let delay = sharedDictionary.retryDelay
        sharedDictionary.retryTask = Task { @MainActor [weak self] in
            guard (try? await Task.sleep(for: delay)) != nil else { return }
            await self?.scheduleSharedDictionarySync()?.value
        }
    }

    private func runSingleSharedDictionarySync() async {
        guard isSharedDictionaryEnabled else { return }
        let capturedEpoch = sharedDictionary.localEpoch
        let generation = sharedDictionary.generation
        let capturedGeneration = generation.current
        let baseline = resumedSharedDictionaryBaseline()
        let localVocabulary = DictationVocabularyNormalizer.parse(
            defaults.string(forKey: DictationController.vocabularyKey) ?? "")
        let storedReplacements = DictationTextPreferences.storedReplacements(in: defaults)
        let freezeReplacements = storedReplacements == nil
        let now = environment.now()
        let stamp = nextSharedTimestamp(now: baseline.editedAt ?? now, baseline: baseline)
        let localDelta = Self.buildLocalDelta(
            vocabulary: localVocabulary,
            replacements: storedReplacements,
            baseline: baseline,
            timestamp: stamp)

        let store = sharedDictionary.store
        let result = await Task.detached(priority: .utility) {
            store.update(
                { Self.mergeDelta(localDelta, baseline: baseline, into: $0) },
                prune: { Self.prune($0, now: now, local: localDelta, rulesAreUnreadable: freezeReplacements) },
                isActive: { generation.current == capturedGeneration })
        }.value

        guard isSharedDictionaryEnabled, generation.current == capturedGeneration else { return }
        switch result {
        case .failure(let reason):
            sharedDictionary.status = .unavailable(reason)
            if reason == .lockBusy {
                retrySharedDictionarySync()
            } else {
                sharedDictionary.cancelRetry()
            }
        case .success(let merged) where sharedDictionary.localEpoch != capturedEpoch:
            // The file already holds this delta, so the rerun must compare the newer local edits against it.
            var published = SharedDictionaryBaseline(published: localDelta, in: merged)
            let latest = storedSharedDictionaryBaseline
            published.editedAtMs = latest?.editedAtMs
            if freezeReplacements { published.replacements = latest?.replacements }
            saveSharedDictionaryBaseline(published)
            recordHighestTimestamp(from: merged, fallback: stamp)
            sharedDictionary.cancelRetry()
        case .success(let merged):
            applyMergedSharedDictionary(
                merged,
                localVocabulary: localVocabulary,
                localReplacements: storedReplacements,
                priorBaseline: baseline,
                fallbackTimestamp: stamp)
            sharedDictionary.status = freezeReplacements ? .replacementsUnreadable : .synced
            sharedDictionary.cancelRetry()
        }
    }

    private func applyMergedSharedDictionary(
        _ merged: DictationSharedDictionary,
        localVocabulary: [String],
        localReplacements: [DictationReplacement]?,
        priorBaseline: SharedDictionaryBaseline,
        fallbackTimestamp: Date
    ) {
        let vocabOutcome = Self.reconcileVocabulary(
            local: localVocabulary,
            merged: merged.vocabulary,
            fallbackTimestamp: fallbackTimestamp)
        var updates: [String: Any] = [:]
        if vocabOutcome.terms != localVocabulary {
            updates[DictationController.vocabularyKey] = vocabOutcome.terms.joined(separator: ", ")
        }
        var nextBaseline = SharedDictionaryBaseline(
            vocabulary: vocabOutcome.baseline,
            replacements: priorBaseline.replacements)

        if let localReplacements {
            let ruleOutcome = Self.reconcileReplacements(
                local: localReplacements,
                merged: merged.replacements,
                prior: priorBaseline.replacements ?? [:],
                fallbackTimestamp: fallbackTimestamp)
            if ruleOutcome.rules != DictationTextRules.canonical(localReplacements) {
                updates[DictationController.replacementsKey] = DictationTextRules.encode(ruleOutcome.rules)
            }
            nextBaseline.replacements = ruleOutcome.baseline
        }

        if !updates.isEmpty {
            sharedDictionary.isApplyingRemote = true
            defer { sharedDictionary.isApplyingRemote = false }
            store(updates)
        }
        saveSharedDictionaryBaseline(nextBaseline)
        recordHighestTimestamp(from: merged, fallback: fallbackTimestamp)
    }

    private func nextSharedTimestamp(now: Date, baseline: SharedDictionaryBaseline) -> Date {
        let baselineMax = [
            baseline.vocabulary?.values.map(\.updatedAtMs).max(),
            baseline.replacements?.values.map(\.updatedAtMs).max()
        ].compactMap { $0 }.max().map { Date(timeIntervalSince1970: Double($0) / 1_000.0) }
        let prior: Date?
        switch (sharedDictionary.lastTimestamp, baselineMax) {
        case (let lhs?, let rhs?): prior = max(lhs, rhs)
        case (let lhs?, nil): prior = lhs
        case (nil, let rhs?): prior = rhs
        case (nil, nil): prior = nil
        }
        let next = DictationSharedDictionary.monotonicTimestamp(now: now, after: prior)
        sharedDictionary.lastTimestamp = next
        return next
    }

    private func recordHighestTimestamp(from document: DictationSharedDictionary, fallback: Date) {
        let candidate = document.highestTimestamp ?? fallback
        if let existing = sharedDictionary.lastTimestamp {
            sharedDictionary.lastTimestamp = max(existing, candidate)
        } else {
            sharedDictionary.lastTimestamp = candidate
        }
    }

    private var storedSharedDictionaryBaseline: SharedDictionaryBaseline? {
        defaults.string(forKey: Self.sharedDictionaryBaselineKey).flatMap {
            try? JSONDecoder().decode(SharedDictionaryBaseline.self, from: Data($0.utf8))
        }
    }

    /// Kept while sharing is off, so turning it on again can tell newer peer changes from unchanged local entries.
    private func pauseSharedDictionaryBaseline() {
        guard var baseline = storedSharedDictionaryBaseline,
              baseline.vocabulary != nil || baseline.replacements != nil else {
            return clearSharedDictionaryBaseline()
        }
        baseline.isPaused = true
        saveSharedDictionaryBaseline(baseline)
    }

    private func resumedSharedDictionaryBaseline() -> SharedDictionaryBaseline {
        guard var baseline = storedSharedDictionaryBaseline else { return SharedDictionaryBaseline() }
        guard baseline.isPaused else { return baseline }
        forgetMissingEntries(in: &baseline)
        baseline.isPaused = false
        saveSharedDictionaryBaseline(baseline)
        return baseline
    }

    /// An entry deleted while sharing is off leaves the baseline, so it never becomes a tombstone.
    private func forgetMissingEntries(in baseline: inout SharedDictionaryBaseline) {
        let terms = DictationVocabularyNormalizer.parse(
            defaults.string(forKey: DictationController.vocabularyKey) ?? "")
        let termKeys = Set(terms.map(DictationDictionaryMerge.vocabularyKey))
        baseline.vocabulary = baseline.vocabulary?.filter { termKeys.contains($0.key) }
        guard let rules = DictationTextPreferences.storedReplacements(in: defaults) else {
            baseline.replacements = nil
            return
        }
        let ruleKeys = Set(DictationTextRules.canonical(rules).map { DictationDictionaryMerge.triggerKey($0.trigger) })
        baseline.replacements = baseline.replacements?.filter { ruleKeys.contains($0.key) }
    }

    private func saveSharedDictionaryBaseline(_ baseline: SharedDictionaryBaseline) {
        guard let data = try? JSONEncoder().encode(baseline),
              let json = String(bytes: data, encoding: .utf8) else { return }
        Self.store([Self.sharedDictionaryBaselineKey: json], in: defaults, temporary: usesTemporaryMeetingStore)
    }

    private func clearSharedDictionaryBaseline() {
        var domain = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        domain.removeValue(forKey: Self.sharedDictionaryBaselineKey)
        defaults.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
        if !usesTemporaryMeetingStore {
            defaults.removeObject(forKey: Self.sharedDictionaryBaselineKey)
        }
    }

    nonisolated private static func buildLocalDelta(
        vocabulary: [String],
        replacements: [DictationReplacement]?,
        baseline: SharedDictionaryBaseline,
        timestamp: Date
    ) -> DictationSharedDictionary {
        var vocabEntries: [DictationSharedDictionary.VocabularyEntry] = []
        var seenVocab = Set<String>()
        for term in vocabulary {
            let key = DictationDictionaryMerge.vocabularyKey(term)
            guard seenVocab.insert(key).inserted else { continue }
            let entryTimestamp: Date
            if let base = baseline.vocabulary?[key],
               base.term == term {
                entryTimestamp = base.updatedAt
            } else {
                entryTimestamp = timestamp
            }
            vocabEntries.append(.init(key: key, term: term, updatedAt: entryTimestamp))
        }
        for (key, base) in baseline.vocabulary ?? [:] where !seenVocab.contains(key) {
            vocabEntries.append(.init(key: key, term: base.term, updatedAt: base.updatedAt, deletedAt: timestamp))
        }

        var ruleEntries: [DictationSharedDictionary.ReplacementEntry] = []
        if let replacements {
            var seenTriggers = Set<String>()
            for rule in DictationTextRules.canonical(replacements) {
                let key = DictationDictionaryMerge.triggerKey(rule.trigger)
                guard seenTriggers.insert(key).inserted else { continue }
                let entryTimestamp: Date
                if let base = baseline.replacements?[key],
                   base.trigger == rule.trigger,
                   base.replacement == rule.replacement {
                    entryTimestamp = base.updatedAt
                } else {
                    entryTimestamp = timestamp
                }
                ruleEntries.append(.init(
                    key: key, trigger: rule.trigger, replacement: rule.replacement, updatedAt: entryTimestamp))
            }
            for (key, base) in baseline.replacements ?? [:] where !seenTriggers.contains(key) {
                ruleEntries.append(.init(
                    key: key, trigger: base.trigger, replacement: "",
                    updatedAt: base.updatedAt, deletedAt: timestamp))
            }
        }
        return DictationSharedDictionary(vocabulary: vocabEntries, replacements: ruleEntries)
    }

    /// Leaves out what this participant cannot judge: rules whose shared text does not fit its limits.
    /// An unreadable local list has no replacement delta at all.
    nonisolated private static func mergeDelta(
        _ delta: DictationSharedDictionary,
        baseline: SharedDictionaryBaseline,
        into current: DictationSharedDictionary
    ) -> DictationSharedDictionary {
        let unusableKeys = Set(current.replacements.filter {
            !$0.isTombstone && usableRule($0) == nil && baseline.replacements?[$0.key]?.replacement != $0.replacement
        }.map(\.key))
        var publishable = delta
        publishable.replacements.removeAll { unusableKeys.contains($0.key) }
        if baseline.vocabulary == nil { publishable.yieldVocabulary(to: current) }
        if baseline.replacements == nil { publishable.yieldReplacements(to: current) }
        return current.merging(with: publishable)
    }

    /// A tombstone leaves the file only once the local list has applied it. Otherwise an edit during the write,
    /// or a list that cannot be read, would leave a copy that the next sync publishes as live.
    nonisolated private static func prune(
        _ document: DictationSharedDictionary,
        now: Date,
        local: DictationSharedDictionary,
        rulesAreUnreadable: Bool
    ) -> DictationSharedDictionary {
        let heldRules = rulesAreUnreadable ? document.replacements : local.replacements.filter { !$0.isTombstone }
        return document.pruned(
            now: now,
            unappliedVocabulary: Set(local.vocabulary.filter { !$0.isTombstone }.map(\.key)),
            unappliedReplacements: Set(heldRules.map(\.key)))
    }

    nonisolated private static func usableRule(
        _ entry: DictationSharedDictionary.ReplacementEntry
    ) -> DictationReplacement? {
        DictationDictionaryBackup.validatedReplacement(
            DictationReplacement(trigger: entry.trigger, replacement: entry.replacement))
    }

    nonisolated private static func reconcileVocabulary(
        local: [String],
        merged: [DictationSharedDictionary.VocabularyEntry],
        fallbackTimestamp: Date
    ) -> (terms: [String], baseline: [String: SharedDictionaryBaseline.VocabularyItem]) {
        let mergedByKey = Dictionary(uniqueKeysWithValues: merged.map { ($0.key, $0) })
        var kept: [String] = []
        var seen = Set<String>()
        for term in local {
            let key = DictationDictionaryMerge.vocabularyKey(term)
            guard seen.insert(key).inserted else { continue }
            if let entry = mergedByKey[key] {
                if entry.isTombstone { continue }
                kept.append(entry.term)
            } else {
                kept.append(term)
            }
        }
        let incoming = merged.filter { !$0.isTombstone && !seen.contains($0.key) }.map(\.term)
        let mergeResult = DictationDictionaryMerge.merge(
            vocabulary: incoming,
            replacements: [],
            intoVocabulary: kept.joined(separator: ", "),
            replacements: [])
        let finalTerms = DictationVocabularyNormalizer.parse(mergeResult.vocabulary)
        var baseline: [String: SharedDictionaryBaseline.VocabularyItem] = [:]
        for term in finalTerms {
            let key = DictationDictionaryMerge.vocabularyKey(term)
            let updatedAt = mergedByKey[key]?.updatedAt ?? fallbackTimestamp
            baseline[key] = .init(term: term, updatedAtMs: DictationSharedDictionary.milliseconds(of: updatedAt))
        }
        return (finalTerms, baseline)
    }

    nonisolated private static func reconcileReplacements(
        local: [DictationReplacement],
        merged: [DictationSharedDictionary.ReplacementEntry],
        prior: [String: SharedDictionaryBaseline.ReplacementItem],
        fallbackTimestamp: Date
    ) -> (rules: [DictationReplacement], baseline: [String: SharedDictionaryBaseline.ReplacementItem]) {
        let mergedByKey = Dictionary(uniqueKeysWithValues: merged.map { ($0.key, $0) })
        var kept: [DictationReplacement] = []
        var seen = Set<String>()
        for rule in DictationTextRules.canonical(local) {
            let key = DictationDictionaryMerge.triggerKey(rule.trigger)
            guard seen.insert(key).inserted else { continue }
            if let entry = mergedByKey[key] {
                if entry.isTombstone { continue }
                kept.append(usableRule(entry) ?? rule)
            } else {
                kept.append(rule)
            }
        }
        let incoming = merged
            .filter { !$0.isTombstone && !seen.contains($0.key) }
            .map { DictationReplacement(trigger: $0.trigger, replacement: $0.replacement) }
        let mergeResult = DictationDictionaryMerge.merge(
            vocabulary: [],
            replacements: incoming,
            intoVocabulary: "",
            replacements: kept)
        var baseline: [String: SharedDictionaryBaseline.ReplacementItem] = [:]
        for rule in mergeResult.replacements {
            let key = DictationDictionaryMerge.triggerKey(rule.trigger)
            // The local rule stands in for a peer rule that does not fit, so it must not take that rule's timestamp.
            if let entry = mergedByKey[key], usableRule(entry) == nil, entry.replacement != rule.replacement {
                baseline[key] = prior[key] ?? .init(rule, olderThan: entry)
                continue
            }
            let updatedAt = mergedByKey[key]?.updatedAt ?? fallbackTimestamp
            baseline[key] = .init(
                trigger: rule.trigger,
                replacement: rule.replacement,
                updatedAtMs: DictationSharedDictionary.milliseconds(of: updatedAt))
        }
        return (mergeResult.replacements, baseline)
    }
}

private struct SharedDictionaryBaseline: Codable, Equatable, Sendable {
    struct VocabularyItem: Codable, Equatable, Sendable {
        let term: String
        let updatedAtMs: Int64

        var updatedAt: Date {
            Date(timeIntervalSince1970: Double(updatedAtMs) / 1_000.0)
        }
    }

    struct ReplacementItem: Codable, Equatable, Sendable {
        let trigger: String
        let replacement: String
        let updatedAtMs: Int64

        var updatedAt: Date {
            Date(timeIntervalSince1970: Double(updatedAtMs) / 1_000.0)
        }
    }

    /// `nil` until the list syncs for the first time.
    var vocabulary: [String: VocabularyItem]?
    var replacements: [String: ReplacementItem]?
    /// The last local edit not known to be published, so a late sync does not date it as new.
    var editedAtMs: Int64?
    /// Sharing is off. The entries stay, and local deletions leave them instead of becoming tombstones.
    var isPaused = false

    var editedAt: Date? {
        editedAtMs.map { Date(timeIntervalSince1970: Double($0) / 1_000.0) }
    }
}

extension SharedDictionaryBaseline {
    /// What this participant holds once `delta` reaches the shared file, which then contains `merged`.
    init(published delta: DictationSharedDictionary, in merged: DictationSharedDictionary) {
        let terms = Dictionary(uniqueKeysWithValues: merged.vocabulary.map { ($0.key, $0) })
        vocabulary = [:]
        for entry in delta.vocabulary where !entry.isTombstone {
            guard let shared = terms[entry.key] else { continue }
            let isShared = !shared.isTombstone && shared.term == entry.term
            vocabulary?[entry.key] = .init(
                term: entry.term,
                updatedAtMs: isShared
                    ? DictationSharedDictionary.milliseconds(of: shared.updatedAt)
                    : Self.milliseconds(before: shared.updatedAt, shared.deletedAt))
        }
        let rules = Dictionary(uniqueKeysWithValues: merged.replacements.map { ($0.key, $0) })
        replacements = [:]
        for entry in delta.replacements where !entry.isTombstone {
            guard let shared = rules[entry.key] else { continue }
            let rule = DictationReplacement(trigger: entry.trigger, replacement: entry.replacement)
            let isShared = !shared.isTombstone && shared.trigger == rule.trigger
                && shared.replacement == rule.replacement
            replacements?[entry.key] = isShared
                ? .init(
                    trigger: rule.trigger, replacement: rule.replacement,
                    updatedAtMs: DictationSharedDictionary.milliseconds(of: shared.updatedAt))
                : .init(rule, olderThan: shared)
        }
    }

    /// Dates a local text the shared file did not take, so what the file holds stays newer.
    fileprivate static func milliseconds(before updatedAt: Date, _ deletedAt: Date?) -> Int64 {
        DictationSharedDictionary.milliseconds(of: max(updatedAt, deletedAt ?? updatedAt)) - 1
    }
}

extension SharedDictionaryBaseline.ReplacementItem {
    fileprivate init(_ rule: DictationReplacement, olderThan shared: DictationSharedDictionary.ReplacementEntry) {
        self.init(
            trigger: rule.trigger, replacement: rule.replacement,
            updatedAtMs: SharedDictionaryBaseline.milliseconds(before: shared.updatedAt, shared.deletedAt))
    }
}
