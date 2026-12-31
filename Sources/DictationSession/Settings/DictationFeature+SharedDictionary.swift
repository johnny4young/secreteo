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
    @ObservationIgnored var pendingReviveVocabularyKeys: Set<String> = []
    @ObservationIgnored var pendingReviveReplacementKeys: Set<String> = []
}

extension DictationFeature {
    static let sharedDictionaryPortavozKey = "sharedDictionaryPortavozEnabled"
    static let sharedDictionaryBaselineKey = "sharedDictionaryPortavozBaseline"

    var showsSharedDictionaryConsent: Bool {
        get { sharedDictionary.showsConsent }
        set { sharedDictionary.showsConsent = newValue }
    }

    var sharedDictionaryStatus: SharedDictionaryStatus {
        get { sharedDictionary.status }
        set { sharedDictionary.status = newValue }
    }

    var sharedDictionaryStore: DictationSharedDictionaryStore {
        get { sharedDictionary.store }
        set { sharedDictionary.store = newValue }
    }

    var isApplyingSharedDictionary: Bool {
        get { sharedDictionary.isApplyingRemote }
        set { sharedDictionary.isApplyingRemote = newValue }
    }

    var localDictionaryEpoch: Int {
        get { sharedDictionary.localEpoch }
        set { sharedDictionary.localEpoch = newValue }
    }

    var sharedDictionarySyncTask: Task<Void, Never>? {
        get { sharedDictionary.syncTask }
        set { sharedDictionary.syncTask = newValue }
    }

    var sharedDictionaryNeedsResync: Bool {
        get { sharedDictionary.needsResync }
        set { sharedDictionary.needsResync = newValue }
    }

    var lastSharedDictionaryTimestamp: Date? {
        get { sharedDictionary.lastTimestamp }
        set { sharedDictionary.lastTimestamp = newValue }
    }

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
        controller.onDictionaryLearned = { [weak self] in self?.localDictionaryDidLearn() }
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
                        self.showsSharedDictionaryConsent = true
                    }
                } else {
                    self.disableSharedDictionary()
                }
            })
    }

    var sharedDictionaryStatusMessage: String? {
        guard isSharedDictionaryEnabled else { return nil }
        switch sharedDictionaryStatus {
        case .idle, .synced:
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
        showsSharedDictionaryConsent = false
        store([Self.sharedDictionaryPortavozKey: true])
        scheduleSharedDictionarySync()
    }

    func cancelEnableSharedDictionary() {
        showsSharedDictionaryConsent = false
    }

    func disableSharedDictionary() {
        showsSharedDictionaryConsent = false
        localDictionaryEpoch += 1
        sharedDictionary.generation.bump()
        sharedDictionary.pendingReviveVocabularyKeys.removeAll()
        sharedDictionary.pendingReviveReplacementKeys.removeAll()
        store([Self.sharedDictionaryPortavozKey: false])
        clearSharedDictionaryBaseline()
        sharedDictionaryStatus = .idle
        sharedDictionaryNeedsResync = false
    }

    func localDictionaryDidChange() {
        localDictionaryEpoch += 1
        if isSharedDictionaryEnabled {
            scheduleSharedDictionarySync()
        }
    }

    func localDictionaryDidLearn() {
        localDictionaryEpoch += 1
        if isSharedDictionaryEnabled {
            scheduleSharedDictionarySync()
        }
    }

    func scheduleSharedDictionarySync() {
        guard isSharedDictionaryEnabled else { return }
        if sharedDictionarySyncTask != nil {
            sharedDictionaryNeedsResync = true
            return
        }
        sharedDictionarySyncTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.drainSharedDictionarySync()
        }
    }

    /// Waits until any in-flight sync and queued coalesced reruns finish.
    func syncSharedDictionaryNow() async {
        guard isSharedDictionaryEnabled else { return }
        if let existing = sharedDictionarySyncTask {
            sharedDictionaryNeedsResync = true
            await existing.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.drainSharedDictionarySync()
        }
        sharedDictionarySyncTask = task
        await task.value
    }

    private func drainSharedDictionarySync() async {
        let finished = pendingWrites.begin()
        defer {
            finished()
            sharedDictionarySyncTask = nil
        }
        repeat {
            sharedDictionaryNeedsResync = false
            guard isSharedDictionaryEnabled else { return }
            await runSingleSharedDictionarySync()
        } while sharedDictionaryNeedsResync && isSharedDictionaryEnabled
    }

    private func runSingleSharedDictionarySync() async {
        guard isSharedDictionaryEnabled else { return }
        let capturedEpoch = localDictionaryEpoch
        let generation = sharedDictionary.generation
        let capturedGeneration = generation.current
        let baseline = loadSharedDictionaryBaseline()
        let localVocabulary = DictationVocabularyNormalizer.parse(
            defaults.string(forKey: DictationController.vocabularyKey) ?? "")
        let storedReplacements = DictationTextPreferences.storedReplacements(in: defaults)
        let freezeReplacements = storedReplacements == nil
        let now = environment.now()
        let stamp = nextSharedTimestamp(now: now, baseline: baseline)
        let reviveVocab = sharedDictionary.pendingReviveVocabularyKeys
        let reviveRules = sharedDictionary.pendingReviveReplacementKeys
        let localDelta = Self.buildLocalDelta(
            vocabulary: localVocabulary,
            replacements: storedReplacements,
            baseline: baseline,
            timestamp: stamp,
            revive: .init(vocabularyKeys: reviveVocab, replacementKeys: reviveRules))

        let store = sharedDictionaryStore
        let result = await Task.detached(priority: .utility) {
            store.update(
                { current in
                    Self.mergeDelta(localDelta, freezeReplacements: freezeReplacements, into: current, now: now)
                },
                shouldWrite: { generation.current == capturedGeneration })
        }.value

        guard isSharedDictionaryEnabled,
              generation.current == capturedGeneration else { return }
        guard localDictionaryEpoch == capturedEpoch else {
            let tombstonedVocab = localDelta.vocabulary.filter(\.isTombstone).map(\.key)
            let tombstonedRules = localDelta.replacements.filter(\.isTombstone).map(\.key)
            sharedDictionary.pendingReviveVocabularyKeys.formUnion(tombstonedVocab)
            sharedDictionary.pendingReviveReplacementKeys.formUnion(tombstonedRules)
            sharedDictionaryNeedsResync = true
            return
        }

        switch result {
        case .failure(let reason):
            sharedDictionaryStatus = .unavailable(reason)
        case .success(let merged):
            sharedDictionary.pendingReviveVocabularyKeys.subtract(reviveVocab)
            if !freezeReplacements {
                sharedDictionary.pendingReviveReplacementKeys.subtract(reviveRules)
            }
            applyMergedSharedDictionary(
                merged,
                localVocabulary: localVocabulary,
                localReplacements: storedReplacements,
                priorBaseline: baseline,
                fallbackTimestamp: stamp)
            sharedDictionaryStatus = freezeReplacements ? .replacementsUnreadable : .synced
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
                fallbackTimestamp: fallbackTimestamp)
            if ruleOutcome.rules != DictationTextRules.canonical(localReplacements) {
                updates[DictationController.replacementsKey] = DictationTextRules.encode(ruleOutcome.rules)
            }
            nextBaseline.replacements = ruleOutcome.baseline
        }

        if !updates.isEmpty {
            isApplyingSharedDictionary = true
            defer { isApplyingSharedDictionary = false }
            store(updates)
        }
        saveSharedDictionaryBaseline(nextBaseline)
        recordHighestTimestamp(from: merged, fallback: fallbackTimestamp)
    }

    private func nextSharedTimestamp(now: Date, baseline: SharedDictionaryBaseline) -> Date {
        let baselineMax = [
            baseline.vocabulary.values.map(\.updatedAtMs).max(),
            baseline.replacements.values.map(\.updatedAtMs).max()
        ].compactMap { $0 }.max().map { Date(timeIntervalSince1970: Double($0) / 1_000.0) }
        let prior: Date?
        switch (lastSharedDictionaryTimestamp, baselineMax) {
        case (let lhs?, let rhs?): prior = max(lhs, rhs)
        case (let lhs?, nil): prior = lhs
        case (nil, let rhs?): prior = rhs
        case (nil, nil): prior = nil
        }
        let next = DictationSharedDictionary.monotonicTimestamp(now: now, after: prior)
        lastSharedDictionaryTimestamp = next
        return next
    }

    private func recordHighestTimestamp(from document: DictationSharedDictionary, fallback: Date) {
        let candidate = document.highestTimestamp ?? fallback
        if let existing = lastSharedDictionaryTimestamp {
            lastSharedDictionaryTimestamp = max(existing, candidate)
        } else {
            lastSharedDictionaryTimestamp = candidate
        }
    }

    private func loadSharedDictionaryBaseline() -> SharedDictionaryBaseline {
        guard let json = defaults.string(forKey: Self.sharedDictionaryBaselineKey),
              let decoded = try? JSONDecoder().decode(SharedDictionaryBaseline.self, from: Data(json.utf8)) else {
            return SharedDictionaryBaseline()
        }
        return decoded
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

    private struct ReviveKeys: Sendable {
        let vocabularyKeys: Set<String>
        let replacementKeys: Set<String>
    }

    nonisolated private static func buildLocalDelta(
        vocabulary: [String],
        replacements: [DictationReplacement]?,
        baseline: SharedDictionaryBaseline,
        timestamp: Date,
        revive: ReviveKeys
    ) -> DictationSharedDictionary {
        var vocabEntries: [DictationSharedDictionary.VocabularyEntry] = []
        var seenVocab = Set<String>()
        for term in vocabulary {
            let key = DictationDictionaryMerge.vocabularyKey(term)
            guard seenVocab.insert(key).inserted else { continue }
            let entryTimestamp: Date
            if !revive.vocabularyKeys.contains(key),
               let base = baseline.vocabulary[key],
               base.term == term {
                entryTimestamp = base.updatedAt
            } else {
                entryTimestamp = timestamp
            }
            vocabEntries.append(.init(key: key, term: term, updatedAt: entryTimestamp))
        }
        for (key, base) in baseline.vocabulary where !seenVocab.contains(key) {
            vocabEntries.append(.init(key: key, term: base.term, updatedAt: base.updatedAt, deletedAt: timestamp))
        }

        var ruleEntries: [DictationSharedDictionary.ReplacementEntry] = []
        if let replacements {
            var seenTriggers = Set<String>()
            for rule in DictationTextRules.canonical(replacements) {
                let key = DictationDictionaryMerge.triggerKey(rule.trigger)
                guard seenTriggers.insert(key).inserted else { continue }
                let entryTimestamp: Date
                if !revive.replacementKeys.contains(key),
                   let base = baseline.replacements[key],
                   base.trigger == rule.trigger,
                   base.replacement == rule.replacement {
                    entryTimestamp = base.updatedAt
                } else {
                    entryTimestamp = timestamp
                }
                ruleEntries.append(.init(
                    key: key, trigger: rule.trigger, replacement: rule.replacement, updatedAt: entryTimestamp))
            }
            for (key, base) in baseline.replacements where !seenTriggers.contains(key) {
                ruleEntries.append(.init(
                    key: key, trigger: base.trigger, replacement: base.replacement,
                    updatedAt: base.updatedAt, deletedAt: timestamp))
            }
        }
        return DictationSharedDictionary(vocabulary: vocabEntries, replacements: ruleEntries)
    }

    nonisolated private static func mergeDelta(
        _ delta: DictationSharedDictionary,
        freezeReplacements: Bool,
        into current: DictationSharedDictionary,
        now: Date
    ) -> DictationSharedDictionary {
        if freezeReplacements {
            let vocabOnly = DictationSharedDictionary(vocabulary: current.vocabulary, replacements: [])
                .merging(with: DictationSharedDictionary(vocabulary: delta.vocabulary, replacements: []),
                         pruningOlderThan: now)
            return DictationSharedDictionary(
                version: current.version,
                vocabulary: vocabOnly.vocabulary,
                replacements: current.replacements)
        }
        return current.merging(with: delta, pruningOlderThan: now)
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
                if let valid = DictationDictionaryBackup.validatedVocabularyTerm(entry.term),
                   DictationDictionaryMerge.vocabularyKey(valid) == key {
                    kept.append(valid)
                } else {
                    kept.append(term)
                }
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
                let candidate = DictationReplacement(trigger: entry.trigger, replacement: entry.replacement)
                if let valid = DictationDictionaryBackup.validatedReplacement(candidate),
                   DictationDictionaryMerge.triggerKey(valid.trigger) == key {
                    kept.append(valid)
                } else {
                    kept.append(rule)
                }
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

    var vocabulary: [String: VocabularyItem] = [:]
    var replacements: [String: ReplacementItem] = [:]
}
