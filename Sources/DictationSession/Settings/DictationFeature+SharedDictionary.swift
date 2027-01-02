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
    /// Shared entries the last sync had no room for.
    var unusedTerms = 0
    var unusedReplacements = 0
    @ObservationIgnored var store = DictationSharedDictionaryStore(
        root: FileManager.default.temporaryDirectory
            .appendingPathComponent("shared-dictionary-unconfigured", isDirectory: true),
        isSandboxed: true)
    @ObservationIgnored var localEpoch = 0
    @ObservationIgnored let generation = SyncGeneration()
    @ObservationIgnored var isApplyingRemote = false
    @ObservationIgnored var syncTask: Task<Void, Never>?
    @ObservationIgnored var needsResync = false
    /// The file the last sync read or wrote; `nil` until one gets that far.
    @ObservationIgnored var syncedVersion: SharedDictionaryFileVersion?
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
        if usesTemporaryStore, !usesRealShared {
            Self.seedSharedDictionary(at: resolvedSharedRoot, arguments: arguments)
        }
        sharedDictionary.store = DictationSharedDictionaryStore(
            root: resolvedSharedRoot,
            isSandboxed: environment.sharedDictionaryIsSandboxed)
        controller.onDictionaryLearned = { [weak self] in self?.localDictionaryDidChange() }
    }

    private static func seedSharedDictionary(at root: URL, arguments: [String]) {
        let content: Data?
        if arguments.contains("-seed-dictation-corrupt-shared-dictionary") {
            content = Data("{".utf8)
        } else if arguments.contains("-seed-dictation-oversized-shared-dictionary") {
            let terms = (1...DictationDictionaryBackup.maximumVocabularyTerms + 20).map {
                DictationSharedDictionary.VocabularyEntry(
                    term: String(format: "Term%03d", $0), updatedAt: Date(timeIntervalSince1970: 1_777_000_000))
            }
            content = try? DictationSharedDictionary(vocabulary: terms).encode()
        } else {
            return
        }
        try? FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? content?.write(to: root.appendingPathComponent(DictationSharedDictionaryStore.fileName))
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
            return unusedSharedEntriesMessage
        case .replacementsUnreadable:
            let paused = L10n.text(
                "Vocabulary is syncing, but Text Replacements paused until you reset the unreadable list.")
            return [paused, unusedSharedEntriesMessage].compactMap(\.self).joined(separator: " ")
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

    private var unusedSharedEntriesMessage: String? {
        var messages: [String] = []
        if sharedDictionary.unusedTerms > 0 {
            messages.append(L10n.format("Shared terms not in use: %d.", sharedDictionary.unusedTerms))
        }
        if sharedDictionary.unusedReplacements > 0 {
            messages.append(L10n.format("Shared replacements not in use: %d.", sharedDictionary.unusedReplacements))
        }
        return messages.isEmpty ? nil : messages.joined(separator: " ")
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
        sharedDictionary.unusedTerms = 0
        sharedDictionary.unusedReplacements = 0
        sharedDictionary.needsResync = false
        sharedDictionary.syncedVersion = nil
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
        baseline.replacementDeletions = nil
        baseline.freedReplacementSlots = nil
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

    /// Dictating never activates the app, so each session looks for peer changes without waiting for the file.
    @discardableResult
    func syncSharedDictionaryIfChanged() -> Task<Void, Never>? {
        guard isSharedDictionaryEnabled else { return nil }
        let store = sharedDictionary.store
        let generation = sharedDictionary.generation
        let capturedGeneration = generation.current
        return Task { [weak self] in
            let version = await Task.detached(priority: .utility) {
                generation.current == capturedGeneration ? store.currentVersion() : nil
            }.value
            guard let self, let version, generation.current == capturedGeneration,
                  version != self.sharedDictionary.syncedVersion else { return }
            await self.scheduleSharedDictionarySync()?.value
        }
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
    func retrySharedDictionarySync() {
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
        let clock = environment.now
        let stamp = baseline.editedAt ?? clock()
        let localDelta = Self.buildLocalDelta(
            vocabulary: localVocabulary,
            replacements: storedReplacements,
            baseline: baseline,
            timestamp: stamp)

        let store = sharedDictionary.store
        let (result, version) = await Task.detached(priority: .utility) {
            var version: SharedDictionaryFileVersion?
            let result = store.update(
                { Self.mergeDelta(localDelta, baseline: baseline, into: $0, now: clock()) },
                prune: { Self.prune($0, now: clock(), local: localDelta, rulesAreUnreadable: freezeReplacements) },
                isActive: { generation.current == capturedGeneration },
                settled: { version = $0 })
            return (result, version)
        }.value

        guard isSharedDictionaryEnabled, generation.current == capturedGeneration else { return }
        if let version { sharedDictionary.syncedVersion = version }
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
            let latest = storedSharedDictionaryBaseline
            var published = SharedDictionaryBaseline(published: localDelta, in: merged, after: latest)
            published.editedAtMs = latest?.editedAtMs
            published.freedVocabularySlots = baseline.freedVocabularySlots(local: localVocabulary)
            published.freedReplacementSlots = storedReplacements.map(baseline.freedReplacementSlots(local:))
                ?? latest?.freedReplacementSlots
            if freezeReplacements {
                published.replacements = latest?.replacements
                published.replacementDeletions = latest?.replacementDeletions
            }
            saveSharedDictionaryBaseline(published)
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
            freedSlots: priorBaseline.freedVocabularySlots(local: localVocabulary),
            fallbackTimestamp: fallbackTimestamp)
        var updates: [String: Any] = [:]
        if vocabOutcome.entries != localVocabulary {
            updates[DictationController.vocabularyKey] = vocabOutcome.entries.joined(separator: ", ")
        }
        var nextBaseline = SharedDictionaryBaseline(
            vocabulary: vocabOutcome.baseline,
            replacements: priorBaseline.replacements,
            vocabularyDeletions: SharedDictionaryBaseline.deletions(in: merged.vocabulary),
            replacementDeletions: priorBaseline.replacementDeletions,
            freedVocabularySlots: vocabOutcome.freedSlots,
            freedReplacementSlots: priorBaseline.freedReplacementSlots)
        sharedDictionary.unusedTerms = vocabOutcome.unused
        sharedDictionary.unusedReplacements = 0

        if let localReplacements {
            let ruleOutcome = Self.reconcileReplacements(
                local: localReplacements,
                merged: merged.replacements,
                prior: priorBaseline.replacements ?? [:],
                freedSlots: priorBaseline.freedReplacementSlots(local: localReplacements),
                fallbackTimestamp: fallbackTimestamp)
            if ruleOutcome.entries != DictationTextRules.canonical(localReplacements) {
                updates[DictationController.replacementsKey] = DictationTextRules.encode(ruleOutcome.entries)
            }
            nextBaseline.replacements = ruleOutcome.baseline
            nextBaseline.replacementDeletions = SharedDictionaryBaseline.deletions(in: merged.replacements)
            nextBaseline.freedReplacementSlots = ruleOutcome.freedSlots
            sharedDictionary.unusedReplacements = ruleOutcome.unused
        }

        if !updates.isEmpty {
            sharedDictionary.isApplyingRemote = true
            defer { sharedDictionary.isApplyingRemote = false }
            store(updates)
        }
        saveSharedDictionaryBaseline(nextBaseline)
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
        // Turning sharing on again is how the user asks for the shared entries left out.
        baseline.freedVocabularySlots = nil
        baseline.freedReplacementSlots = nil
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
        baseline.forgetExpiredDeletions(now: environment.now())
        let terms = DictationVocabularyNormalizer.parse(
            defaults.string(forKey: DictationController.vocabularyKey) ?? "")
        let termKeys = Set(terms.map(DictationDictionaryMerge.vocabularyKey))
        baseline.vocabulary = baseline.vocabulary?.filter { termKeys.contains($0.key) }
        guard let rules = DictationTextPreferences.storedReplacements(in: defaults) else {
            baseline.replacements = nil
            baseline.replacementDeletions = nil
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
        func later(than previous: Date) -> Date {
            DictationSharedDictionary.monotonicTimestamp(now: timestamp, after: previous)
        }
        /// An entry added back is newer than the deletion this list knew, even if the clock has moved back since.
        func added(afterDeletion deletedAtMs: Int64?) -> Date {
            deletedAtMs.map { later(than: Date(timeIntervalSince1970: Double($0) / 1_000.0)) } ?? timestamp
        }
        var vocabEntries: [DictationSharedDictionary.VocabularyEntry] = []
        var seenVocab = Set<String>()
        for term in vocabulary {
            let key = DictationDictionaryMerge.vocabularyKey(term)
            guard seenVocab.insert(key).inserted else { continue }
            let base = baseline.vocabulary?[key]
            vocabEntries.append(.init(
                key: key, term: term,
                updatedAt: base.map { $0.term == term ? $0.updatedAt : later(than: $0.updatedAt) }
                    ?? added(afterDeletion: baseline.vocabularyDeletions?[key])))
        }
        for (key, base) in baseline.vocabulary ?? [:] where !seenVocab.contains(key) {
            vocabEntries.append(.init(
                key: key, term: base.term, updatedAt: base.updatedAt, deletedAt: later(than: base.updatedAt)))
        }

        var ruleEntries: [DictationSharedDictionary.ReplacementEntry] = []
        if let replacements {
            var seenTriggers = Set<String>()
            for rule in DictationTextRules.canonical(replacements) {
                let key = DictationDictionaryMerge.triggerKey(rule.trigger)
                guard seenTriggers.insert(key).inserted else { continue }
                let base = baseline.replacements?[key]
                ruleEntries.append(.init(
                    key: key, trigger: rule.trigger, replacement: rule.replacement,
                    updatedAt: base.map { $0.holds(rule) ? $0.updatedAt : later(than: $0.updatedAt) }
                        ?? added(afterDeletion: baseline.replacementDeletions?[key])))
            }
            for (key, base) in baseline.replacements ?? [:] where !seenTriggers.contains(key) {
                ruleEntries.append(.init(
                    key: key, trigger: base.trigger, replacement: "",
                    updatedAt: base.updatedAt, deletedAt: later(than: base.updatedAt)))
            }
        }
        return DictationSharedDictionary(vocabulary: vocabEntries, replacements: ruleEntries)
    }

    /// Leaves out what this participant cannot judge: rules whose shared text does not fit its limits.
    /// An unreadable local list has no replacement delta at all.
    nonisolated private static func mergeDelta(
        _ delta: DictationSharedDictionary,
        baseline: SharedDictionaryBaseline,
        into current: DictationSharedDictionary,
        now: Date
    ) -> DictationSharedDictionary {
        let unusableKeys = Set(current.replacements.filter {
            !$0.isTombstone && usableRule($0) == nil && baseline.replacements?[$0.key]?.replacement != $0.replacement
        }.map(\.key))
        var publishable = delta
        publishable.replacements.removeAll { unusableKeys.contains($0.key) }
        if baseline.vocabulary == nil { publishable.yieldVocabulary(to: current) }
        if baseline.replacements == nil { publishable.yieldReplacements(to: current) }
        let editedTerms = delta.vocabulary.filter {
            $0.isTombstone || baseline.vocabulary?[$0.key]?.term != $0.term
        }
        let editedRules = delta.replacements.filter {
            $0.isTombstone || baseline.replacements?[$0.key]?.holds(
                DictationReplacement(trigger: $0.trigger, replacement: $0.replacement)) != true
        }
        publishable.advance(
            vocabulary: Set(editedTerms.map(\.key)), replacements: Set(editedRules.map(\.key)),
            pastFutureEntriesOf: current, now: now)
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
        freedSlots: Int,
        fallbackTimestamp: Date
    ) -> SharedDictionaryOutcome<String, SharedDictionaryBaseline.VocabularyItem> {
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
            replacements: [],
            reservingVocabulary: freedSlots)
        let finalTerms = DictationVocabularyNormalizer.parse(mergeResult.vocabulary)
        var baseline: [String: SharedDictionaryBaseline.VocabularyItem] = [:]
        for term in finalTerms {
            let key = DictationDictionaryMerge.vocabularyKey(term)
            let updatedAt = mergedByKey[key]?.updatedAt ?? fallbackTimestamp
            baseline[key] = .init(term: term, updatedAtMs: DictationSharedDictionary.milliseconds(of: updatedAt))
        }
        return .init(
            entries: finalTerms, baseline: baseline,
            unused: mergeResult.skipped.vocabularyAtLimit, freedSlots: freedSlots)
    }

    nonisolated private static func reconcileReplacements(
        local: [DictationReplacement],
        merged: [DictationSharedDictionary.ReplacementEntry],
        prior: [String: SharedDictionaryBaseline.ReplacementItem],
        freedSlots: Int,
        fallbackTimestamp: Date
    ) -> SharedDictionaryOutcome<DictationReplacement, SharedDictionaryBaseline.ReplacementItem> {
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
            replacements: kept,
            reservingReplacements: freedSlots)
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
        return .init(
            entries: mergeResult.replacements, baseline: baseline,
            unused: mergeResult.skipped.replacementsAtLimit, freedSlots: freedSlots)
    }
}

private struct SharedDictionaryOutcome<Entry, Item> {
    let entries: [Entry]
    let baseline: [String: Item]
    /// Shared entries the local list has no room for.
    let unused: Int
    /// Nothing is left out once every shared entry fits, so no slot needs holding.
    let freedSlots: Int

    init(entries: [Entry], baseline: [String: Item], unused: Int, freedSlots: Int) {
        self.entries = entries
        self.baseline = baseline
        self.unused = unused
        self.freedSlots = unused > 0 ? freedSlots : 0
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
    /// When each entry missing from the local list was last known to be deleted, until its tombstone expires.
    var vocabularyDeletions: [String: Int64]?
    var replacementDeletions: [String: Int64]?
    /// Slots local deletions freed while shared entries were left out. Only local additions take them.
    var freedVocabularySlots: Int?
    var freedReplacementSlots: Int?
    /// The last local edit not known to be published, so a late sync does not date it as new.
    var editedAtMs: Int64?
    /// Sharing is off. The entries stay, and local deletions leave them instead of becoming tombstones.
    var isPaused = false

    var editedAt: Date? {
        editedAtMs.map { Date(timeIntervalSince1970: Double($0) / 1_000.0) }
    }
}

private protocol SharedDictionaryDeletable {
    var key: String { get }
    var deletedAt: Date? { get }
    var isTombstone: Bool { get }
}

extension DictationSharedDictionary.VocabularyEntry: SharedDictionaryDeletable {}
extension DictationSharedDictionary.ReplacementEntry: SharedDictionaryDeletable {}

extension SharedDictionaryBaseline {
    /// What this participant holds once `delta` reaches the shared file, which then contains `merged`.
    init(
        published delta: DictationSharedDictionary, in merged: DictationSharedDictionary,
        after latest: SharedDictionaryBaseline?
    ) {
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
        vocabularyDeletions = Self.deletions(
            in: merged.vocabulary, published: delta.vocabulary, known: latest?.vocabularyDeletions)
        replacementDeletions = Self.deletions(
            in: merged.replacements, published: delta.replacements, known: latest?.replacementDeletions)
    }

    func freedVocabularySlots(local: [String]) -> Int {
        Self.freedSlots(
            freedVocabularySlots, known: vocabulary?.keys, local: local.map(DictationDictionaryMerge.vocabularyKey))
    }

    func freedReplacementSlots(local: [DictationReplacement]) -> Int {
        Self.freedSlots(
            freedReplacementSlots, known: replacements?.keys,
            local: DictationTextRules.canonical(local).map { DictationDictionaryMerge.triggerKey($0.trigger) })
    }

    private static func freedSlots(
        _ prior: Int?, known: (some Sequence<String>)?, local: [String]
    ) -> Int {
        guard let known = known.map({ Set($0) }) else { return 0 }
        let local = Set(local)
        return max(0, (prior ?? 0) + known.subtracting(local).count - local.subtracting(known).count)
    }

    static func deletions<Entry: SharedDictionaryDeletable>(in merged: [Entry]) -> [String: Int64] {
        Dictionary(uniqueKeysWithValues: merged.compactMap { entry in
            guard entry.isTombstone, let deletedAt = entry.deletedAt else { return nil }
            return (entry.key, DictationSharedDictionary.milliseconds(of: deletedAt))
        })
    }

    /// A peer deletion the local list has not seen yet stays out, so an entry added meanwhile does not outrank it.
    private static func deletions<Entry: SharedDictionaryDeletable>(
        in merged: [Entry], published delta: [Entry], known: [String: Int64]?
    ) -> [String: Int64] {
        let own = Set(delta.filter(\.isTombstone).map(\.key))
        return deletions(in: merged).reduce(into: [:]) { result, deletion in
            result[deletion.key] = own.contains(deletion.key) ? deletion.value : known?[deletion.key]
        }
    }

    mutating func forgetExpiredDeletions(now: Date) {
        let oldest = DictationSharedDictionary.milliseconds(
            of: now.addingTimeInterval(-DictationSharedDictionary.tombstoneRetentionInterval))
        vocabularyDeletions = vocabularyDeletions?.filter { $0.value >= oldest }
        replacementDeletions = replacementDeletions?.filter { $0.value >= oldest }
    }

    /// Dates a local text the shared file did not take, so what the file holds stays newer.
    fileprivate static func milliseconds(before updatedAt: Date, _ deletedAt: Date?) -> Int64 {
        DictationSharedDictionary.milliseconds(of: max(updatedAt, deletedAt ?? updatedAt)) - 1
    }
}

extension SharedDictionaryBaseline.ReplacementItem {
    fileprivate func holds(_ rule: DictationReplacement) -> Bool {
        trigger == rule.trigger && replacement == rule.replacement
    }

    fileprivate init(_ rule: DictationReplacement, olderThan shared: DictationSharedDictionary.ReplacementEntry) {
        self.init(
            trigger: rule.trigger, replacement: rule.replacement,
            updatedAtMs: SharedDictionaryBaseline.milliseconds(before: shared.updatedAt, shared.deletedAt))
    }
}
