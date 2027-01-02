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
        /// Every incoming entry the stored lists lack, in the order they take free slots.
        public let newVocabulary: [String]
        public let newReplacements: [DictationReplacement]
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

    /// Decodes either Secreteo's backup format or a `portavoz-settings` v1 export.
    public static func decodeImport(_ data: Data) throws -> Self {
        guard data.count <= maximumBytes else { throw Failure.tooLarge }
        let envelope: FormatEnvelope
        do {
            envelope = try JSONDecoder().decode(FormatEnvelope.self, from: data)
        } catch {
            throw Failure.invalidFormat
        }
        if envelope.format == "portavoz-settings" {
            return try decodePortavozSettings(data)
        }
        return try decode(data)
    }

    /// Validates a single replacement rule against backup length and character rules.
    public static func validatedReplacement(_ rule: DictationReplacement) -> DictationReplacement? {
        canonicalReplacements([rule]).first
    }

    private static func decodePortavozSettings(_ data: Data) throws -> Self {
        let envelope: PortavozVersionEnvelope
        do {
            envelope = try JSONDecoder().decode(PortavozVersionEnvelope.self, from: data)
        } catch {
            throw Failure.invalidFormat
        }
        if envelope.version > currentVersion { throw Failure.unsupportedVersion(envelope.version) }
        if envelope.version < currentVersion { throw Failure.invalidFormat }
        let payload: PortavozSettingsPayload
        do {
            payload = try JSONDecoder().decode(PortavozSettingsPayload.self, from: data)
        } catch {
            throw Failure.invalidFormat
        }
        let rawVocab = try decodePortavozVocabulary(payload.settings)
        let rawRules = try decodePortavozReplacements(payload.settings)
        let backup = Self(version: currentVersion, rawVocabulary: rawVocab, rawReplacements: rawRules)
        guard !backup.isEmpty
            || DictationDictionaryMerge.tooLongCount(vocabulary: rawVocab, replacements: rawRules) > 0
        else { throw Failure.empty }
        return backup
    }

    private static func decodePortavozVocabulary(_ settings: [String: JSONValue]) throws -> [String] {
        var terms: [String] = []
        if let value = settings["vocabulary"] {
            guard case .string(let text) = value else { throw Failure.invalidFormat }
            terms.append(contentsOf: DictationVocabularyNormalizer.parse(text))
        }
        if let value = settings["glossary"] {
            guard case .string(let json) = value else { throw Failure.invalidFormat }
            if !json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard let entries = try? JSONDecoder().decode([PortavozGlossaryEntry].self, from: Data(json.utf8))
                else { throw Failure.invalidFormat }
                terms.append(contentsOf: entries.map(\.canonical))
            }
        }
        return terms
    }

    private static func decodePortavozReplacements(_ settings: [String: JSONValue]) throws -> [DictationReplacement] {
        guard let value = settings["replacements"] else { return [] }
        guard case .string(let json) = value else { throw Failure.invalidFormat }
        guard !json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        guard let decoded = DictationTextRules.decodeStored(replacements: json) else {
            throw Failure.invalidFormat
        }
        return decoded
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
        replacements storedReplacements: [DictationReplacement]?
    ) -> MergeResult {
        DictationDictionaryMerge.merge(
            vocabulary: rawVocabulary ?? vocabulary,
            replacements: rawReplacements ?? replacements,
            intoVocabulary: storedVocabulary,
            replacements: storedReplacements)
    }

    private struct FormatEnvelope: Decodable {
        let format: String?
    }

    private struct PortavozVersionEnvelope: Decodable {
        let version: Int
    }

    private struct PortavozSettingsPayload: Decodable {
        let format: String
        let version: Int
        let settings: [String: JSONValue]
    }

    private struct PortavozGlossaryEntry: Decodable {
        let canonical: String
    }

    private struct RawPayload: Decodable {
        let version: Int
        let vocabulary: [String]?
        let replacements: [DictationReplacement]?
    }

    fileprivate static func canonicalVocabulary(_ raw: [String], enforceLimit: Bool = true) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for term in raw where term.isBounded(toCharacters: maximumVocabularyTermCharacters) {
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
            guard rule.trigger.isBounded(toCharacters: maximumTriggerCharacters),
                  rule.replacement.isBounded(toCharacters: maximumReplacementCharacters) else { return nil }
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
    public static func vocabularyKey(_ value: String) -> String {
        value.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// The same fold `DictationTextRules.canonical` uses for triggers.
    public static func triggerKey(_ value: String) -> String {
        value.precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive], locale: nil)
    }

    /// Distinct entries longer than a backup may hold that the user does not have yet.
    /// A trigger given twice is judged by its newest rule, the one that would have won.
    fileprivate static func tooLongCount(
        vocabulary: [String], replacements: [DictationReplacement],
        storedTerms: Set<String> = [], storedTriggers: Set<String> = []
    ) -> Int {
        let isBoundedTerm = { (term: String) in
            term.isBounded(toCharacters: DictationDictionaryBackup.maximumVocabularyTermCharacters)
        }
        let isBoundedRule = { (rule: DictationReplacement) in
            rule.trigger.isBounded(toCharacters: DictationDictionaryBackup.maximumTriggerCharacters)
        }
        let terms = vocabulary.filter(isBoundedTerm)
            .map { $0.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count > DictationDictionaryBackup.maximumVocabularyTermCharacters }
            .map(vocabularyKey)
        let limit = DictationDictionaryBackup.maximumReplacementCharacters
        let triggers = DictationTextRules.canonical(replacements.filter(isBoundedRule)).filter {
            $0.trigger.count > DictationDictionaryBackup.maximumTriggerCharacters
                || !$0.replacement.isBounded(toCharacters: limit)
                || $0.replacement.precomposedStringWithCanonicalMapping.count > limit
        }.map { triggerKey($0.trigger) }
        // Hashing a String normalizes it, so unbounded ones are told apart by their bytes.
        let unbounded = Set(vocabulary.filter { !isBoundedTerm($0) }.map { Array($0.utf8) }).count
            + Set(replacements.filter { !isBoundedRule($0) }.map { Array($0.trigger.utf8) }).count
        return Set(terms).subtracting(storedTerms).count + Set(triggers).subtracting(storedTriggers).count + unbounded
    }

    /// Leaves the stored replacements alone when they are `nil`, which means unreadable.
    /// Incoming entries never take the reserved slots.
    public static func merge(
        vocabulary incomingVocabulary: [String],
        replacements incomingReplacements: [DictationReplacement],
        intoVocabulary storedVocabulary: String,
        replacements storedReplacements: [DictationReplacement]?,
        reservingVocabulary reservedTerms: Int = 0,
        reservingReplacements reservedRules: Int = 0
    ) -> DictationDictionaryBackup.MergeResult {
        var vocabList: [String] = []
        var seenVocab = Set<String>()
        for term in DictationVocabularyNormalizer.parse(storedVocabulary)
        where seenVocab.insert(vocabularyKey(term)).inserted {
            vocabList.append(term)
        }
        let newVocabulary = DictationDictionaryBackup.canonicalVocabulary(incomingVocabulary, enforceLimit: false)
            .filter { seenVocab.insert(vocabularyKey($0)).inserted }
        var importedVocab = 0
        var vocabularyAtLimit = 0
        for term in newVocabulary {
            if vocabList.count < DictationDictionaryBackup.maximumVocabularyTerms - reservedTerms {
                vocabList.append(term)
                importedVocab += 1
            } else {
                vocabularyAtLimit += 1
            }
        }

        var mergedRules = DictationTextRules.canonical(storedReplacements ?? [])
        let storedTriggers = Set(mergedRules.map { triggerKey($0.trigger) })
        let usableRules = DictationDictionaryBackup.canonicalReplacements(incomingReplacements, enforceLimit: false)
        var seenTriggers = storedTriggers
        let newReplacements = storedReplacements == nil ? [] : usableRules
            .filter { seenTriggers.insert(triggerKey($0.trigger)).inserted }
        var importedRules = 0
        var replacementsAtLimit = 0
        for rule in newReplacements {
            if mergedRules.count < DictationDictionaryBackup.maximumReplacements - reservedRules {
                mergedRules.append(rule)
                importedRules += 1
            } else {
                replacementsAtLimit += 1
            }
        }
        return DictationDictionaryBackup.MergeResult(
            vocabulary: vocabList.joined(separator: ", "),
            replacements: DictationTextRules.canonical(mergedRules),
            importedVocabularyCount: importedVocab,
            importedReplacementCount: importedRules,
            newVocabulary: newVocabulary,
            newReplacements: newReplacements,
            skipped: .init(
                vocabularyAtLimit: vocabularyAtLimit,
                replacementsAtLimit: replacementsAtLimit,
                tooLong: tooLongCount(
                    vocabulary: incomingVocabulary, replacements: incomingReplacements,
                    storedTerms: seenVocab, storedTriggers: storedTriggers),
                replacementsUnreadable: storedReplacements == nil && !usableRules.isEmpty))
    }
}

extension String {
    /// A character limit alone lets one character carry megabytes of combining marks, which also take quadratic
    /// time to normalize. Check this on text from a file before normalizing, hashing or comparing it.
    func isBounded(toCharacters limit: Int) -> Bool {
        utf8.count <= limit * 32 && allSatisfy { $0.unicodeScalars.count <= 32 }
    }
}
