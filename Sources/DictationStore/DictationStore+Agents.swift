import Foundation
import GRDB
import DictationKit
import SpeechCore

extension DictationStore {
    /// A page for a local agent. Agent consent is read in the same transaction
    /// as the rows, so a revoked consent never returns content.
    public func dictationRecordsForAgents(
        matching filter: DictationRecordFilter, offset: Int, limit: Int
    ) async throws -> DictationAgentRead<DictationRecordPage> {
        switch try await searchDictationsForAgents(matching: filter, meaning: nil, offset: offset, limit: limit) {
        case .notAllowed: return .notAllowed
        case .allowed(let search): return .allowed(search.page)
        }
    }

    public func dictationRecordForAgents(
        _ id: DictationRecordID
    ) async throws -> DictationAgentRead<DictationRecord?> {
        try await dictationRecordForAgents(id, now: Date())
    }

    public func dictationRecordForAgents(
        _ id: DictationRecordID, now: Date
    ) async throws -> DictationAgentRead<DictationRecord?> {
        try await database.read { database in
            let policy = try Self.dictationHistoryPolicy(in: database)
            guard policy.agentsCanRead else { return .notAllowed }
            let cutoff = Self.retentionCutoff(retentionDays: policy.retentionDays, now: now)
            let row = try Row.fetchOne(
                database,
                sql: Self.dictationColumns + "\nWHERE id = ? AND createdAt >= ?",
                arguments: [id.rawValue.uuidString, cutoff])
            return .allowed(try row.map(Self.dictationRecord(from:)))
        }
    }

    /// Word matches, then the dictations close in meaning that hold none of the words, as
    /// the history window lists them. Consent, retention cutoff, both rankings and the rows come from one read.
    public func searchDictationsForAgents(
        matching filter: DictationRecordFilter, meaning: DictationMeaningQuery?, offset: Int, limit: Int
    ) async throws -> DictationAgentRead<DictationSearchPage> {
        try await searchDictationsForAgents(
            matching: filter, meaning: meaning, offset: offset, limit: limit, now: Date())
    }

    public func searchDictationsForAgents(
        matching filter: DictationRecordFilter, meaning: DictationMeaningQuery?, offset: Int, limit: Int, now: Date
    ) async throws -> DictationAgentRead<DictationSearchPage> {
        let start = max(0, offset)
        let size = min(max(1, limit), Self.maximumDictationPageSize)
        let filtered = Self.dictationFilterConditions(filter)
        let meaning = DictationHybridSearch.isSearchable(filter.query) ? meaning : nil
        return try await database.read { database in
            let policy = try Self.dictationHistoryPolicy(in: database)
            guard policy.agentsCanRead else { return .notAllowed }
            let cutoff = Self.retentionCutoff(retentionDays: policy.retentionDays, now: now)
            let retainedFilter = filtered.map { conditions, arguments -> ([String], StatementArguments) in
                (conditions + ["createdAt >= ?"], arguments + [cutoff])
            }
            var wordTotal = 0
            var records: [DictationRecord] = []
            if let (conditions, arguments) = retainedFilter {
                let filters = "WHERE " + conditions.joined(separator: " AND ")
                wordTotal = try Int.fetchOne(
                    database, sql: "SELECT COUNT(*) FROM dictationRecord \(filters)", arguments: arguments) ?? 0
                if start < wordTotal {
                    var pageArguments = arguments
                    pageArguments += [size, start]
                    records = try Row.fetchAll(
                        database,
                        sql: Self.dictationColumns + "\n\(filters)\nORDER BY createdAt DESC, id DESC LIMIT ? OFFSET ?",
                        arguments: pageArguments
                    ).map(Self.dictationRecord(from:))
                }
            }
            var meaningIDs: [DictationRecordID] = []
            if let meaning {
                let candidates = try Self.dictationEmbeddings(
                    in: database, profile: meaning.profile, matching: filter, createdAtAtLeast: cutoff)
                let ranking = DictationHybridSearch.semanticRanking(query: meaning.vector, candidates: candidates)
                meaningIDs = try Self.meaningOnly(in: database, ranking: ranking, wordFilter: retainedFilter)
            }
            // Word matches fill the page first; meaning-only matches take what is left of it.
            let end = start > Int.max - size ? Int.max : start + size
            let meaningStart = max(start, wordTotal) - wordTotal
            let meaningEnd = min(end - wordTotal, meaningIDs.count)
            if meaningStart < meaningEnd {
                records += try Self.dictationRecords(in: database, ids: Array(meaningIDs[meaningStart..<meaningEnd]))
            }
            return .allowed(DictationSearchPage(
                page: DictationRecordPage(total: wordTotal + meaningIDs.count, offset: start, records: records),
                meaningMatches: meaningIDs.count))
        }
    }

    static func retentionCutoff(retentionDays: Int, now: Date) -> Date {
        now.addingTimeInterval(-Double(retentionDays) * 86_400)
    }

    /// The best-ranked dictations that the word filter does not match, checking the ranking
    /// in pages until enough are found instead of listing every word match.
    private static func meaningOnly(
        in database: Database, ranking: [DictationRecordID],
        wordFilter: (conditions: [String], arguments: StatementArguments)?
    ) throws -> [DictationRecordID] {
        guard let wordFilter else { return Array(ranking.prefix(DictationHybridSearch.semanticLimit)) }
        var found: [DictationRecordID] = []
        for start in stride(from: 0, to: ranking.count, by: maximumDictationPageSize) {
            let page = Array(ranking[start..<min(start + maximumDictationPageSize, ranking.count)])
            let placeholders = Array(repeating: "?", count: page.count).joined(separator: ", ")
            let conditions = wordFilter.conditions + ["id IN (\(placeholders))"]
            var arguments = wordFilter.arguments
            arguments += StatementArguments(page.map(\.rawValue.uuidString))
            let words = try String.fetchAll(
                database, sql: "SELECT id FROM dictationRecord WHERE " + conditions.joined(separator: " AND "),
                arguments: arguments
            ).compactMap { UUID(uuidString: $0).map(DictationRecordID.init(rawValue:)) }
            found += DictationHybridSearch.meaningOnly(page, after: words)
            if found.count >= DictationHybridSearch.semanticLimit { break }
        }
        return Array(found.prefix(DictationHybridSearch.semanticLimit))
    }
}
