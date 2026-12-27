import Foundation

/// Portable, versioned JSON snapshot of the user's Personal Vocabulary and Text Replacements.
/// Excludes dictation history, audio, and app credentials; imports merge without overwriting existing rules.
public struct DictationDictionaryBackup: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public static let maximumBytes = 5 * 1_024 * 1_024
    public static let maximumVocabularyTerms = 100
    public static let maximumVocabularyTermCharacters = 64
    public static let maximumReplacements = 500
    public static let maximumTriggerCharacters = 80
    public static let maximumReplacementCharacters = 2_000

    public enum Failure: Error, Equatable, Sendable {
        case tooLarge
        case unsupportedVersion(Int)
        case invalidFormat
        case empty
    }

    /// New entries a merge left out, by reason.
    public struct Skipped: Equatable, Sendable {
        public let vocabularyAtLimit: Int
        public let replacementsAtLimit: Int
        public let tooLong: Int
        public let replacementsUnreadable: Bool

        public init(
            vocabularyAtLimit: Int = 0,
            replacementsAtLimit: Int = 0,
            tooLong: Int = 0,
            replacementsUnreadable: Bool = false
        ) {
            self.vocabularyAtLimit = vocabularyAtLimit
            self.replacementsAtLimit = replacementsAtLimit
            self.tooLong = tooLong
            self.replacementsUnreadable = replacementsUnreadable
        }

        public var hitsLimit: Bool { vocabularyAtLimit > 0 || replacementsAtLimit > 0 }
        public var needsDictionaryEdit: Bool { hitsLimit || replacementsUnreadable }
    }

    public struct MergeResult: Equatable, Sendable {
        public let vocabulary: String
        public let replacements: [DictationReplacement]
        public let importedVocabularyCount: Int
        public let importedReplacementCount: Int
        public let skipped: Skipped
    }

    public let version: Int
    public let vocabulary: [String]
    public let replacements: [DictationReplacement]
    private var rawVocabulary: [String]?
    private var rawReplacements: [DictationReplacement]?

    private enum CodingKeys: String, CodingKey {
        case version
        case vocabulary
        case replacements
    }

    public init(
        version: Int = Self.currentVersion,
        vocabulary: [String],
        replacements: [DictationReplacement]
    ) {
        self.version = version
        self.vocabulary = Self.canonicalVocabulary(vocabulary)
        self.replacements = Self.canonicalReplacements(replacements)
        rawVocabulary = nil
        rawReplacements = nil
    }

    private init(
        version: Int,
        rawVocabulary: [String],
        rawReplacements: [DictationReplacement]
    ) {
        self.version = version
        self.vocabulary = Self.canonicalVocabulary(rawVocabulary)
        self.replacements = Self.canonicalReplacements(rawReplacements)
        self.rawVocabulary = rawVocabulary
        self.rawReplacements = rawReplacements
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.version == rhs.version
            && lhs.vocabulary == rhs.vocabulary
            && lhs.replacements == rhs.replacements
    }

    public var isEmpty: Bool { vocabulary.isEmpty && replacements.isEmpty }

    /// Distinct entries from the source lists that the backup limits leave out.
    public static func omittedCount(vocabulary: [String], replacements: [DictationReplacement]) -> Int {
        let backup = Self(vocabulary: vocabulary, replacements: replacements)
        let vocabularyKeys = Set(vocabulary.map {
            $0.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }.filter { !$0.isEmpty })
        return vocabularyKeys.count - backup.vocabulary.count
            + DictationTextRules.canonical(replacements).count - backup.replacements.count
    }

    public func encode() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        guard data.count <= Self.maximumBytes else { throw Failure.tooLarge }
        return data
    }

    public static func decode(_ data: Data) throws -> Self {
        guard data.count <= maximumBytes else { throw Failure.tooLarge }
        let raw: RawPayload
        do {
            raw = try JSONDecoder().decode(RawPayload.self, from: data)
        } catch {
            throw Failure.invalidFormat
        }
        if raw.version > currentVersion { throw Failure.unsupportedVersion(raw.version) }
        if raw.version < currentVersion { throw Failure.invalidFormat }
        guard raw.vocabulary != nil || raw.replacements != nil else { throw Failure.invalidFormat }
        let rawVocab = raw.vocabulary ?? []
        let rawRules = raw.replacements ?? []
        let backup = Self(
            version: raw.version,
            rawVocabulary: rawVocab,
            rawReplacements: rawRules)
        // Entries that are only too long still reach the merge, which counts them.
        guard !backup.isEmpty
            || DictationDictionaryMerge.tooLongCount(vocabulary: rawVocab, replacements: rawRules) > 0
        else { throw Failure.empty }
        return backup
    }

    /// Appends unseen terms and replacement triggers without overwriting existing user entries.
    public func merging(
        intoVocabulary storedVocabulary: String,
        replacements storedReplacements: [DictationReplacement]
    ) -> MergeResult {
        merging(intoVocabulary: storedVocabulary, storedReplacements: .readable(storedReplacements))
    }

    /// Appends unseen terms and replacement triggers while leaving an unreadable stored list untouched.
    public func merging(
        intoVocabulary storedVocabulary: String,
        storedReplacements: DictationTextRules.DecodedReplacements
    ) -> MergeResult {
        DictationDictionaryMerge.merge(
            vocabulary: rawVocabulary ?? vocabulary,
            replacements: rawReplacements ?? replacements,
            intoVocabulary: storedVocabulary,
            storedReplacements: storedReplacements)
    }

    private struct RawPayload: Decodable {
        let version: Int
        let vocabulary: [String]?
        let replacements: [DictationReplacement]?
    }

    fileprivate static func canonicalVocabulary(_ raw: [String], enforceLimit: Bool = true) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for term in raw {
            let cleaned = term.precomposedStringWithCanonicalMapping
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty,
                  cleaned.count <= maximumVocabularyTermCharacters,
                  !cleaned.contains(","),
                  !cleaned.contains(where: \.isNewline),
                  isAllowedVocabularyTerm(cleaned),
                  seen.insert(cleaned.lowercased()).inserted else { continue }
            result.append(cleaned)
            if enforceLimit, result.count >= maximumVocabularyTerms { break }
        }
        return result
    }

    fileprivate static func canonicalReplacements(
        _ raw: [DictationReplacement], enforceLimit: Bool = true
    ) -> [DictationReplacement] {
        let filtered = raw.compactMap { rule -> DictationReplacement? in
            let trigger = rule.trigger.precomposedStringWithCanonicalMapping
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let replacement = rule.replacement.precomposedStringWithCanonicalMapping
            guard !trigger.isEmpty,
                  !replacement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !trigger.contains(where: \.isNewline),
                  trigger.count <= maximumTriggerCharacters,
                  replacement.count <= maximumReplacementCharacters else { return nil }
            return DictationReplacement(trigger: trigger, replacement: replacement)
        }
        let canonical = DictationTextRules.canonical(filtered)
        return enforceLimit ? Array(canonical.prefix(maximumReplacements)) : canonical
    }

    private static func isAllowedVocabularyTerm(_ term: String) -> Bool {
        let hasAlphanumeric = term.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
        let hasControl = term.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
        return hasAlphanumeric && !hasControl
    }
}

/// Shared non-destructive merge for Personal Vocabulary and Text Replacements,
/// enforcing the backup limits and Unicode canonical case-insensitive deduplication.
public enum DictationDictionaryMerge {
    /// The vocabulary editor's own key, so "Masse" and "Maße" stay two words.
    private static func vocabularyKey(_ value: String) -> String {
        value.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// The same fold `DictationTextRules.canonical` uses for triggers.
    private static func triggerKey(_ value: String) -> String {
        value.precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive], locale: nil)
    }

    /// Distinct entries longer than a backup may hold that the user does not have yet.
    /// A trigger given twice is judged by its newest rule, the one that would have won.
    fileprivate static func tooLongCount(
        vocabulary: [String], replacements: [DictationReplacement],
        storedTerms: Set<String> = [], storedTriggers: Set<String> = []
    ) -> Int {
        let terms = vocabulary
            .map { $0.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count > DictationDictionaryBackup.maximumVocabularyTermCharacters }
            .map(vocabularyKey)
        let triggers = DictationTextRules.canonical(replacements).filter {
            $0.trigger.count > DictationDictionaryBackup.maximumTriggerCharacters
                || $0.replacement.precomposedStringWithCanonicalMapping.count
                > DictationDictionaryBackup.maximumReplacementCharacters
        }.map { triggerKey($0.trigger) }
        return Set(terms).subtracting(storedTerms).count + Set(triggers).subtracting(storedTriggers).count
    }

    private struct ReplacementMerge {
        let mergedRules: [DictationReplacement]
        let importedRules: Int
        let replacementsAtLimit: Int
        let storedTriggers: Set<String>
        let replacementsUnreadable: Bool
    }

    private static func mergeReplacements(
        _ incomingReplacements: [DictationReplacement],
        into storedReplacements: DictationTextRules.DecodedReplacements
    ) -> ReplacementMerge {
        let incomingUsable = DictationDictionaryBackup.canonicalReplacements(
            incomingReplacements, enforceLimit: false)
        guard let existing = storedReplacements.writableRules else {
            return ReplacementMerge(
                mergedRules: [],
                importedRules: 0,
                replacementsAtLimit: 0,
                storedTriggers: [],
                replacementsUnreadable: !incomingUsable.isEmpty)
        }
        var mergedRules = DictationTextRules.canonical(existing)
        let storedTriggers = Set(mergedRules.map { triggerKey($0.trigger) })
        var seenTriggers = storedTriggers
        var importedRules = 0
        var replacementsAtLimit = 0
        for rule in incomingUsable {
            guard seenTriggers.insert(triggerKey(rule.trigger)).inserted else { continue }
            if mergedRules.count < DictationDictionaryBackup.maximumReplacements {
                mergedRules.append(rule)
                importedRules += 1
            } else {
                replacementsAtLimit += 1
            }
        }
        return ReplacementMerge(
            mergedRules: DictationTextRules.canonical(mergedRules),
            importedRules: importedRules,
            replacementsAtLimit: replacementsAtLimit,
            storedTriggers: storedTriggers,
            replacementsUnreadable: false)
    }

    public static func merge(
        vocabulary incomingVocabulary: [String],
        replacements incomingReplacements: [DictationReplacement],
        intoVocabulary storedVocabulary: String,
        replacements storedReplacements: [DictationReplacement]
    ) -> DictationDictionaryBackup.MergeResult {
        merge(
            vocabulary: incomingVocabulary,
            replacements: incomingReplacements,
            intoVocabulary: storedVocabulary,
            storedReplacements: .readable(storedReplacements))
    }

    public static func merge(
        vocabulary incomingVocabulary: [String],
        replacements incomingReplacements: [DictationReplacement],
        intoVocabulary storedVocabulary: String,
        storedReplacements: DictationTextRules.DecodedReplacements
    ) -> DictationDictionaryBackup.MergeResult {
        var vocabList: [String] = []
        var seenVocab = Set<String>()
        for term in DictationVocabularyNormalizer.parse(storedVocabulary)
        where seenVocab.insert(vocabularyKey(term)).inserted {
            vocabList.append(term)
        }
        var importedVocab = 0
        var vocabularyAtLimit = 0
        for term in DictationDictionaryBackup.canonicalVocabulary(incomingVocabulary, enforceLimit: false) {
            guard seenVocab.insert(vocabularyKey(term)).inserted else { continue }
            if vocabList.count < DictationDictionaryBackup.maximumVocabularyTerms {
                vocabList.append(term)
                importedVocab += 1
            } else {
                vocabularyAtLimit += 1
            }
        }

        let replacementsMerge = mergeReplacements(incomingReplacements, into: storedReplacements)
        return DictationDictionaryBackup.MergeResult(
            vocabulary: vocabList.joined(separator: ", "),
            replacements: replacementsMerge.mergedRules,
            importedVocabularyCount: importedVocab,
            importedReplacementCount: replacementsMerge.importedRules,
            skipped: .init(
                vocabularyAtLimit: vocabularyAtLimit,
                replacementsAtLimit: replacementsMerge.replacementsAtLimit,
                tooLong: tooLongCount(
                    vocabulary: incomingVocabulary,
                    replacements: replacementsMerge.replacementsUnreadable ? [] : incomingReplacements,
                    storedTerms: seenVocab,
                    storedTriggers: replacementsMerge.storedTriggers),
                replacementsUnreadable: replacementsMerge.replacementsUnreadable))
    }
}
