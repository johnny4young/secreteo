import Foundation

/// Strictly typed recursive JSON value used to decode foreign settings formats
/// and preserve opaque peer metadata without losing types or key names.
public enum JSONValue: Codable, Equatable, Sendable {
    case string(String)
    case integer(Int64)
    case number(Double)
    case bool(Bool)
    case array([Self])
    case object([String: Self])
    case null

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .integer(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([Self].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: Self].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }
}

/// Versioned v1 schema, millisecond ISO-8601 codec, and deterministic LWW merge
/// for the local dictionary file shared between Secreteo and Portavoz.
public struct DictationSharedDictionary: Equatable, Sendable {
    public static let currentVersion = 1
    public static let maximumBytes = DictationDictionaryBackup.maximumBytes
    public static let tombstoneRetentionInterval: TimeInterval = 90 * 86_400

    public enum DecodeResult: Equatable, Sendable {
        case document(DictationSharedDictionary)
        case newerVersion(Int)
        case corrupt
    }

    public let version: Int
    public var vocabulary: [VocabularyEntry]
    public var replacements: [ReplacementEntry]

    public init(
        version: Int = Self.currentVersion,
        vocabulary: [VocabularyEntry] = [],
        replacements: [ReplacementEntry] = []
    ) {
        self.version = version
        self.vocabulary = Self.deduplicateVocabulary(vocabulary)
        self.replacements = Self.deduplicateReplacements(replacements)
    }
}

extension DictationSharedDictionary {
    public struct VocabularyEntry: Codable, Equatable, Sendable {
        public var key: String
        public var term: String
        public var updatedAt: Date
        public var deletedAt: Date?
        public var metadata: [String: JSONValue]?
        private var extraFields: [String: JSONValue]

        public init(
            key: String? = nil,
            term: String,
            updatedAt: Date,
            deletedAt: Date? = nil,
            metadata: [String: JSONValue]? = nil
        ) {
            let trimmedTerm = term.precomposedStringWithCanonicalMapping
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedKey = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let chosenKey = trimmedKey.isEmpty ? trimmedTerm : trimmedKey
            self.key = DictationDictionaryMerge.vocabularyKey(chosenKey)
            self.term = trimmedTerm
            self.updatedAt = DictationSharedDictionary.truncateToMilliseconds(updatedAt)
            self.deletedAt = deletedAt.map(DictationSharedDictionary.truncateToMilliseconds)
            self.metadata = metadata
            self.extraFields = [:]
        }

        public var isTombstone: Bool {
            guard let deletedAt else { return false }
            return deletedAt >= updatedAt
        }

        public var effectiveMilliseconds: Int64 {
            let updatedMs = DictationSharedDictionary.milliseconds(of: updatedAt)
            guard let deletedAt else { return updatedMs }
            return max(updatedMs, DictationSharedDictionary.milliseconds(of: deletedAt))
        }

        fileprivate var effectiveDate: Date {
            Date(timeIntervalSince1970: Double(effectiveMilliseconds) / 1_000.0)
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: DynamicCodingKey.self)
            guard let rawKey = try container.decodeIfPresent(String.self, forKey: .key),
                  let rawTerm = try container.decodeIfPresent(String.self, forKey: .term),
                  let rawUpdated = try container.decodeIfPresent(String.self, forKey: .updatedAt),
                  let parsedUpdated = DictationSharedDictionary.parseTimestamp(rawUpdated) else {
                throw DecodingError.dataCorrupted(
                    .init(codingPath: decoder.codingPath, debugDescription: "Invalid entry"))
            }
            let trimmedKey = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedKey.isEmpty else {
                throw DecodingError.dataCorrupted(
                    .init(codingPath: decoder.codingPath, debugDescription: "Empty key"))
            }
            let parsedDeleted: Date?
            if let rawDeleted = try container.decodeIfPresent(String.self, forKey: .deletedAt) {
                guard let date = DictationSharedDictionary.parseTimestamp(rawDeleted) else {
                    throw DecodingError.dataCorrupted(
                        .init(codingPath: decoder.codingPath, debugDescription: "Invalid deletedAt"))
                }
                parsedDeleted = date
            } else {
                parsedDeleted = nil
            }
            let canonicalKey = DictationDictionaryMerge.vocabularyKey(trimmedKey)
            let cleanedTerm = rawTerm.precomposedStringWithCanonicalMapping
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard canonicalKey == DictationDictionaryMerge.vocabularyKey(cleanedTerm) else {
                throw DecodingError.dataCorrupted(
                    .init(codingPath: decoder.codingPath, debugDescription: "Key does not match term"))
            }
            let isLive = parsedDeleted.map { $0 < parsedUpdated } ?? true
            if isLive, cleanedTerm.isEmpty {
                throw DecodingError.dataCorrupted(
                    .init(codingPath: decoder.codingPath, debugDescription: "Empty live term"))
            }
            self.key = canonicalKey
            self.term = cleanedTerm
            self.updatedAt = parsedUpdated
            self.deletedAt = parsedDeleted
            self.metadata = try container.decodeIfPresent([String: JSONValue].self, forKey: .metadata)
            self.extraFields = try DictationSharedDictionary.decodeExtraFields(
                from: container, excluding: Self.knownKeys)
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: DynamicCodingKey.self)
            try container.encode(key, forKey: .key)
            try container.encode(term, forKey: .term)
            try container.encode(DictationSharedDictionary.formatTimestamp(updatedAt), forKey: .updatedAt)
            if let deletedAt {
                try container.encode(DictationSharedDictionary.formatTimestamp(deletedAt), forKey: .deletedAt)
            }
            if let metadata {
                try container.encode(metadata, forKey: .metadata)
            }
            for (field, value) in extraFields.sorted(by: { $0.key < $1.key }) {
                try container.encode(value, forKey: DynamicCodingKey(stringValue: field))
            }
        }

        fileprivate func mergingMetadataCommutatively(with other: Self) -> Self {
            var copy = self
            copy.metadata = DictationSharedDictionary.mergeMetadataMap(metadata, other.metadata)
            copy.extraFields = DictationSharedDictionary.mergeMetadataMap(extraFields, other.extraFields) ?? [:]
            return copy
        }

        fileprivate func keepingMetadata(from other: Self) -> Self {
            guard !isTombstone else { return self }
            var copy = self
            if copy.metadata == nil { copy.metadata = other.metadata }
            if copy.extraFields.isEmpty { copy.extraFields = other.extraFields }
            return copy
        }

        fileprivate func clearedIfRevived() -> Self {
            var copy = self
            if let deletedAt, updatedAt > deletedAt {
                copy.deletedAt = nil
            }
            return copy
        }

        private static let knownKeys: Set<String> = ["key", "term", "updatedAt", "deletedAt", "metadata"]
    }

    public struct ReplacementEntry: Codable, Equatable, Sendable {
        public var key: String
        public var trigger: String
        public var replacement: String
        public var updatedAt: Date
        public var deletedAt: Date?
        public var metadata: [String: JSONValue]?
        private var extraFields: [String: JSONValue]

        public init(
            key: String? = nil,
            trigger: String,
            replacement: String,
            updatedAt: Date,
            deletedAt: Date? = nil,
            metadata: [String: JSONValue]? = nil
        ) {
            let trimmedTrigger = trigger.precomposedStringWithCanonicalMapping
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedKey = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let chosenKey = trimmedKey.isEmpty ? trimmedTrigger : trimmedKey
            self.key = DictationDictionaryMerge.triggerKey(chosenKey)
            self.trigger = trimmedTrigger
            self.replacement = replacement.precomposedStringWithCanonicalMapping
            self.updatedAt = DictationSharedDictionary.truncateToMilliseconds(updatedAt)
            self.deletedAt = deletedAt.map(DictationSharedDictionary.truncateToMilliseconds)
            self.metadata = metadata
            self.extraFields = [:]
        }

        public var isTombstone: Bool {
            guard let deletedAt else { return false }
            return deletedAt >= updatedAt
        }

        public var effectiveMilliseconds: Int64 {
            let updatedMs = DictationSharedDictionary.milliseconds(of: updatedAt)
            guard let deletedAt else { return updatedMs }
            return max(updatedMs, DictationSharedDictionary.milliseconds(of: deletedAt))
        }

        fileprivate var effectiveDate: Date {
            Date(timeIntervalSince1970: Double(effectiveMilliseconds) / 1_000.0)
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: DynamicCodingKey.self)
            guard let rawKey = try container.decodeIfPresent(String.self, forKey: .key),
                  let rawTrigger = try container.decodeIfPresent(String.self, forKey: .trigger),
                  let rawReplacement = try container.decodeIfPresent(String.self, forKey: .replacement),
                  let rawUpdated = try container.decodeIfPresent(String.self, forKey: .updatedAt),
                  let parsedUpdated = DictationSharedDictionary.parseTimestamp(rawUpdated) else {
                throw DecodingError.dataCorrupted(
                    .init(codingPath: decoder.codingPath, debugDescription: "Invalid entry"))
            }
            let trimmedKey = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedKey.isEmpty else {
                throw DecodingError.dataCorrupted(
                    .init(codingPath: decoder.codingPath, debugDescription: "Empty key"))
            }
            let parsedDeleted: Date?
            if let rawDeleted = try container.decodeIfPresent(String.self, forKey: .deletedAt) {
                guard let date = DictationSharedDictionary.parseTimestamp(rawDeleted) else {
                    throw DecodingError.dataCorrupted(
                        .init(codingPath: decoder.codingPath, debugDescription: "Invalid deletedAt"))
                }
                parsedDeleted = date
            } else {
                parsedDeleted = nil
            }
            let canonicalKey = DictationDictionaryMerge.triggerKey(trimmedKey)
            let cleanedTrigger = rawTrigger.precomposedStringWithCanonicalMapping
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanedReplacement = rawReplacement.precomposedStringWithCanonicalMapping
            guard canonicalKey == DictationDictionaryMerge.triggerKey(cleanedTrigger) else {
                throw DecodingError.dataCorrupted(
                    .init(codingPath: decoder.codingPath, debugDescription: "Key does not match trigger"))
            }
            let isLive = parsedDeleted.map { $0 < parsedUpdated } ?? true
            if isLive,
               cleanedTrigger.isEmpty
                || cleanedReplacement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw DecodingError.dataCorrupted(
                    .init(codingPath: decoder.codingPath, debugDescription: "Empty live replacement"))
            }
            self.key = canonicalKey
            self.trigger = cleanedTrigger
            self.replacement = cleanedReplacement
            self.updatedAt = parsedUpdated
            self.deletedAt = parsedDeleted
            self.metadata = try container.decodeIfPresent([String: JSONValue].self, forKey: .metadata)
            self.extraFields = try DictationSharedDictionary.decodeExtraFields(
                from: container, excluding: Self.knownKeys)
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: DynamicCodingKey.self)
            try container.encode(key, forKey: .key)
            try container.encode(trigger, forKey: .trigger)
            try container.encode(replacement, forKey: .replacement)
            try container.encode(DictationSharedDictionary.formatTimestamp(updatedAt), forKey: .updatedAt)
            if let deletedAt {
                try container.encode(DictationSharedDictionary.formatTimestamp(deletedAt), forKey: .deletedAt)
            }
            if let metadata {
                try container.encode(metadata, forKey: .metadata)
            }
            for (field, value) in extraFields.sorted(by: { $0.key < $1.key }) {
                try container.encode(value, forKey: DynamicCodingKey(stringValue: field))
            }
        }

        fileprivate func mergingMetadataCommutatively(with other: Self) -> Self {
            var copy = self
            copy.metadata = DictationSharedDictionary.mergeMetadataMap(metadata, other.metadata)
            copy.extraFields = DictationSharedDictionary.mergeMetadataMap(extraFields, other.extraFields) ?? [:]
            return copy
        }

        fileprivate func keepingMetadata(from other: Self) -> Self {
            guard !isTombstone else { return self }
            var copy = self
            if copy.metadata == nil { copy.metadata = other.metadata }
            if copy.extraFields.isEmpty { copy.extraFields = other.extraFields }
            return copy
        }

        fileprivate func clearedIfRevived() -> Self {
            var copy = self
            if let deletedAt, updatedAt > deletedAt {
                copy.deletedAt = nil
            }
            return copy
        }

        private static let knownKeys: Set<String> = [
            "key", "trigger", "replacement", "updatedAt", "deletedAt", "metadata"
        ]
    }

    public var highestTimestamp: Date? {
        let vocabMax = vocabulary.map(\.effectiveDate).max()
        let ruleMax = replacements.map(\.effectiveDate).max()
        switch (vocabMax, ruleMax) {
        case (let lhs?, let rhs?): return max(lhs, rhs)
        case (let lhs?, nil): return lhs
        case (nil, let rhs?): return rhs
        case (nil, nil): return nil
        }
    }

    public func encode() throws -> Data {
        let payload = EncodedPayload(
            version: version,
            vocabulary: vocabulary.sorted { $0.key < $1.key },
            replacements: replacements.sorted { $0.key < $1.key })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(payload)
        guard data.count <= Self.maximumBytes else {
            throw DictationDictionaryBackup.Failure.tooLarge
        }
        return data
    }

    public static func decode(_ data: Data) -> DecodeResult {
        guard !data.isEmpty, data.count <= maximumBytes else { return .corrupt }
        guard let header = try? JSONDecoder().decode(VersionEnvelope.self, from: data) else {
            return .corrupt
        }
        if header.version > currentVersion { return .newerVersion(header.version) }
        if header.version < currentVersion { return .corrupt }
        guard let payload = try? JSONDecoder().decode(DecodedPayload.self, from: data),
              payload.vocabulary != nil || payload.replacements != nil else {
            return .corrupt
        }
        return .document(Self(
            version: header.version,
            vocabulary: payload.vocabulary ?? [],
            replacements: payload.replacements ?? []))
    }

    /// Deterministically merges two documents using per-key LWW timestamps.
    /// Same-millisecond conflicts favor tombstones, and equal live timestamps break lexicographically.
    public func merging(with other: Self, pruningOlderThan now: Date? = nil) -> Self {
        var merged = Self(
            version: max(version, other.version),
            vocabulary: vocabulary + other.vocabulary,
            replacements: replacements + other.replacements)
        if let now {
            merged = merged.pruned(now: now)
        }
        return merged
    }

    /// Drops tombstones whose `deletedAt` is strictly older than the 90-day retention window.
    public func pruned(now: Date) -> Self {
        let nowMs = Self.milliseconds(of: now)
        let retentionMs = Int64(Self.tombstoneRetentionInterval * 1_000)
        return Self(
            version: version,
            vocabulary: vocabulary.filter { entry in
                guard entry.isTombstone, let deletedAt = entry.deletedAt else { return true }
                return nowMs - Self.milliseconds(of: deletedAt) <= retentionMs
            },
            replacements: replacements.filter { entry in
                guard entry.isTombstone, let deletedAt = entry.deletedAt else { return true }
                return nowMs - Self.milliseconds(of: deletedAt) <= retentionMs
            })
    }

    public static func monotonicTimestamp(now: Date, after previous: Date?) -> Date {
        let nowMs = milliseconds(of: now)
        guard let previous else {
            return Date(timeIntervalSince1970: Double(nowMs) / 1_000.0)
        }
        let nextMs = max(nowMs, milliseconds(of: previous) + 1)
        return Date(timeIntervalSince1970: Double(nextMs) / 1_000.0)
    }

    public static func formatTimestamp(_ date: Date) -> String {
        let totalMs = milliseconds(of: date)
        let seconds = totalMs >= 0 ? totalMs / 1_000 : (totalMs - 999) / 1_000
        let ms = totalMs - seconds * 1_000
        let wholeDate = Date(timeIntervalSince1970: TimeInterval(seconds))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: wholeDate)
        return String(
            format: "%04d-%02d-%02dT%02d:%02d:%02d.%03lldZ",
            parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1,
            parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0, ms)
    }

    public static func parseTimestamp(_ string: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let parsed = fractional.date(from: string) {
            return truncateToMilliseconds(parsed)
        }
        let whole = ISO8601DateFormatter()
        whole.formatOptions = [.withInternetDateTime]
        return whole.date(from: string).map(truncateToMilliseconds)
    }

    static func truncateToMilliseconds(_ date: Date) -> Date {
        Date(timeIntervalSince1970: Double(milliseconds(of: date)) / 1_000.0)
    }

    public static func milliseconds(of date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1_000.0).rounded(.toNearestOrAwayFromZero))
    }

    private static func deduplicateVocabulary(_ entries: [VocabularyEntry]) -> [VocabularyEntry] {
        var byKey: [String: VocabularyEntry] = [:]
        for entry in entries {
            let normalized = entry.clearedIfRevived()
            if let existing = byKey[normalized.key] {
                byKey[normalized.key] = pickVocabulary(existing, normalized)
            } else {
                byKey[normalized.key] = normalized
            }
        }
        return byKey.values.sorted { $0.key < $1.key }
    }

    private static func pickVocabulary(_ lhs: VocabularyEntry, _ rhs: VocabularyEntry) -> VocabularyEntry {
        if lhs.effectiveMilliseconds != rhs.effectiveMilliseconds {
            return lhs.effectiveMilliseconds > rhs.effectiveMilliseconds
                ? lhs.keepingMetadata(from: rhs)
                : rhs.keepingMetadata(from: lhs)
        }
        if lhs.isTombstone != rhs.isTombstone {
            return lhs.isTombstone ? lhs : rhs
        }
        let lhsUpdatedMs = milliseconds(of: lhs.updatedAt)
        let rhsUpdatedMs = milliseconds(of: rhs.updatedAt)
        if lhsUpdatedMs != rhsUpdatedMs {
            return lhsUpdatedMs > rhsUpdatedMs
                ? lhs.mergingMetadataCommutatively(with: rhs)
                : rhs.mergingMetadataCommutatively(with: lhs)
        }
        if lhs.term != rhs.term {
            return lhs.term < rhs.term ? lhs.keepingMetadata(from: rhs) : rhs.keepingMetadata(from: lhs)
        }
        return lhs.mergingMetadataCommutatively(with: rhs)
    }

    private static func deduplicateReplacements(_ entries: [ReplacementEntry]) -> [ReplacementEntry] {
        var byKey: [String: ReplacementEntry] = [:]
        for entry in entries {
            let normalized = entry.clearedIfRevived()
            if let existing = byKey[normalized.key] {
                byKey[normalized.key] = pickReplacement(existing, normalized)
            } else {
                byKey[normalized.key] = normalized
            }
        }
        return byKey.values.sorted { $0.key < $1.key }
    }

    private static func pickReplacement(_ lhs: ReplacementEntry, _ rhs: ReplacementEntry) -> ReplacementEntry {
        if lhs.effectiveMilliseconds != rhs.effectiveMilliseconds {
            return lhs.effectiveMilliseconds > rhs.effectiveMilliseconds
                ? lhs.keepingMetadata(from: rhs)
                : rhs.keepingMetadata(from: lhs)
        }
        if lhs.isTombstone != rhs.isTombstone {
            return lhs.isTombstone ? lhs : rhs
        }
        let lhsUpdatedMs = milliseconds(of: lhs.updatedAt)
        let rhsUpdatedMs = milliseconds(of: rhs.updatedAt)
        if lhsUpdatedMs != rhsUpdatedMs {
            return lhsUpdatedMs > rhsUpdatedMs
                ? lhs.mergingMetadataCommutatively(with: rhs)
                : rhs.mergingMetadataCommutatively(with: lhs)
        }
        if (lhs.trigger, lhs.replacement) != (rhs.trigger, rhs.replacement) {
            return (lhs.trigger, lhs.replacement) < (rhs.trigger, rhs.replacement)
                ? lhs.keepingMetadata(from: rhs)
                : rhs.keepingMetadata(from: lhs)
        }
        return lhs.mergingMetadataCommutatively(with: rhs)
    }

    private static func mergeMetadataMap(
        _ lhs: [String: JSONValue]?,
        _ rhs: [String: JSONValue]?
    ) -> [String: JSONValue]? {
        switch (lhs, rhs) {
        case (nil, nil): return nil
        case (let left?, nil): return left
        case (nil, let right?): return right
        case (let left?, let right?):
            return left.merging(right) { first, second in
                canonicalJSONString(first) <= canonicalJSONString(second) ? first : second
            }
        }
    }

    private static func canonicalJSONString(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value), let text = String(bytes: data, encoding: .utf8) else {
            return ""
        }
        return text
    }

    private static func decodeExtraFields(
        from container: KeyedDecodingContainer<DynamicCodingKey>,
        excluding knownKeys: Set<String>
    ) throws -> [String: JSONValue] {
        var extras: [String: JSONValue] = [:]
        for key in container.allKeys where !knownKeys.contains(key.stringValue) {
            extras[key.stringValue] = try container.decode(JSONValue.self, forKey: key)
        }
        return extras
    }

    private struct VersionEnvelope: Decodable {
        let version: Int
    }

    private struct DecodedPayload: Decodable {
        let vocabulary: [VocabularyEntry]?
        let replacements: [ReplacementEntry]?
    }

    private struct EncodedPayload: Encodable {
        let version: Int
        let vocabulary: [VocabularyEntry]
        let replacements: [ReplacementEntry]
    }
}

private struct DynamicCodingKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }

    init(stringValue: String) {
        self.stringValue = stringValue
    }

    init?(intValue: Int) {
        return nil
    }

    static let key = Self(stringValue: "key")
    static let term = Self(stringValue: "term")
    static let trigger = Self(stringValue: "trigger")
    static let replacement = Self(stringValue: "replacement")
    static let updatedAt = Self(stringValue: "updatedAt")
    static let deletedAt = Self(stringValue: "deletedAt")
    static let metadata = Self(stringValue: "metadata")
}
