import DictationKit
import Foundation
import SpeechCore

/// The agent-facing reads of the dictation history. The store checks consent
/// in the same read as the rows, on every call.
struct DictationAgentReader: Sendable {
    let page: @Sendable (DictationRecordFilter, Int, Int) async throws -> DictationAgentRead<DictationRecordPage>
    let record: @Sendable (DictationRecordID) async throws -> DictationAgentRead<DictationRecord?>
    let search: @Sendable (DictationRecordFilter, Int, Int) async throws -> DictationAgentRead<DictationSearchPage>

    static func local(store: any DictationAgentStore, embedding: (any DictationTextEmbedding)? = nil) -> Self {
        Self(
            page: { filter, offset, limit in
                try await ReadDictationsForAgents(store: store).execute(
                    .init(filter: filter, offset: offset, limit: limit))
            },
            record: { try await ReadDictationForAgents(store: store).execute($0) },
            search: { filter, offset, limit in
                try await SearchDictationsForAgents(store: store, embedding: embedding).execute(
                    .init(filter: filter, offset: offset, limit: limit))
            })
    }
}

/// Read-only dictation tools. They stay listed while access is off and then
/// answer how to turn it on.
enum DictationToolbox {
    static let pageDefault = 20
    static let pageMaximum = 100
    static let searchDefault = 20
    static let searchMaximum = 50
    /// List and search show this much of each text; `get_dictation` returns all of it.
    static let previewLength = 280
    /// Sent to clients in the `initialize` and `server/discover` responses.
    static let serverInstructions = """
        Secreteo is a read-only window into the user's saved dictations on this Mac. \
        Nothing here can create, change or delete them, and nothing leaves the machine. \
        `list_dictations`, `search_dictations`, and `get_dictation` read them only while \
        the user allows it in Secreteo. Answers are JSON, or on older protocol versions text \
        under a `secreteo-dictations/1` header with the names in parentheses. `nextOffset` \
        (`next_offset=`) is the offset of the next page. In `search_dictations`, `byMeaning` \
        (`by_meaning=`) counts the matches found by meaning rather than by the words, and each \
        of them is marked `matchedByMeaning` (`matched by meaning`).
        """
    static let notAllowed = """
        Dictation history is not shared with agents. The user can turn on \
        "Let Agents and Shortcuts Read History" in Secreteo Settings.
        """

    enum ToolboxError: Error, LocalizedError {
        case badDictationID

        var errorDescription: String? { "id must be a dictation UUID" }
    }

    // swiftlint:disable line_length
    static let listOutputSchema = """
        {"type":"object","properties":{"allowed":{"type":"boolean"},"total":{"type":"integer"},"offset":{"type":"integer"},"nextOffset":{"type":"integer"},"items":{"type":"array","items":{"type":"object","properties":{"id":{"type":"string"},"createdAt":{"type":"string"},"applicationName":{"type":"string"},"delivery":{"type":"string"},"mode":{"type":"string"},"preview":{"type":"string"},"truncated":{"type":"boolean"}},"required":["id","createdAt","delivery","mode","preview","truncated"]}}},"required":["allowed"]}
        """

    static let searchOutputSchema = """
        {"type":"object","properties":{"allowed":{"type":"boolean"},"total":{"type":"integer"},"offset":{"type":"integer"},"nextOffset":{"type":"integer"},"byMeaning":{"type":"integer"},"items":{"type":"array","items":{"type":"object","properties":{"id":{"type":"string"},"createdAt":{"type":"string"},"applicationName":{"type":"string"},"delivery":{"type":"string"},"mode":{"type":"string"},"preview":{"type":"string"},"truncated":{"type":"boolean"},"matchedByMeaning":{"type":"boolean"}},"required":["id","createdAt","delivery","mode","preview","truncated","matchedByMeaning"]}}},"required":["allowed"]}
        """

    static let getOutputSchema = """
        {"type":"object","properties":{"allowed":{"type":"boolean"},"id":{"type":"string"},"found":{"type":"boolean"},"dictation":{"type":"object","properties":{"id":{"type":"string"},"createdAt":{"type":"string"},"applicationName":{"type":"string"},"delivery":{"type":"string"},"mode":{"type":"string"},"durationSeconds":{"type":"integer"},"text":{"type":"string"},"originalText":{"type":"string"}},"required":["id","createdAt","delivery","mode","durationSeconds","text"]}},"required":["allowed","id","found"]}
        """

    static func tools(reader: DictationAgentReader) -> [MCPTool] {
        [listTool(reader: reader), searchTool(reader: reader), getTool(reader: reader)]
    }

    private static func listTool(reader: DictationAgentReader) -> MCPTool {
        MCPTool.structured(
            name: "list_dictations",
            title: "List Dictations",
            description: "The user's saved dictations, newest first, with where each went and whether it reached its app. Paginated; the answer gives the next offset.",
            inputSchema: """
                {"type":"object","properties":{"offset":{"type":"integer","description":"Dictations to skip (default 0)"},"limit":{"type":"integer","description":"Max dictations to return (default 20, max 100)"}}}
                """,
            outputSchema: listOutputSchema,
            annotations: .readOnly,
            handler: { data in
                let args = try JSONDecoder().decode(ListArguments.self, from: data)
                let limit = min(max(1, args.limit ?? pageDefault), pageMaximum)
                let read = try await reader.page(.all, args.offset ?? 0, limit)
                return MCPToolResult(
                    text: render(read),
                    structuredContentJSON: try encodeStructured(structuredList(read)),
                    notice: notice(read))
            })
    }

    private static func searchTool(reader: DictationAgentReader) -> MCPTool {
        MCPTool.structured(
            name: "search_dictations",
            title: "Search Dictations",
            description: "Search the user's saved dictations by words (accents ignored, the last word may be partial), then by meaning: after every word match come dictations that say the same in other words in the same language, when this Mac has Apple's language model. Optionally only one application or only text that did not reach its app.",
            inputSchema: """
                {"type":"object","properties":{"query":{"type":"string","description":"Words to search for"},"application":{"type":"string","description":"Only dictations sent to this application name"},"only_not_delivered":{"type":"boolean","description":"Only dictations that did not reach their app"},"offset":{"type":"integer","description":"Matches to skip (default 0)"},"limit":{"type":"integer","description":"Max matches to return (default 20, max 50)"}},"required":["query"]}
                """,
            outputSchema: searchOutputSchema,
            annotations: .readOnly,
            handler: { data in
                let args = try JSONDecoder().decode(SearchArguments.self, from: data)
                let filter = DictationRecordFilter(
                    query: args.query, applicationName: args.application,
                    onlyNotDelivered: args.onlyNotDelivered ?? false)
                let limit = min(max(1, args.limit ?? searchDefault), searchMaximum)
                let read = try await reader.search(filter, args.offset ?? 0, limit)
                return MCPToolResult(
                    text: render(read),
                    structuredContentJSON: try encodeStructured(structuredSearch(read)),
                    notice: notice(read))
            })
    }

    private static func getTool(reader: DictationAgentReader) -> MCPTool {
        MCPTool.structured(
            name: "get_dictation",
            title: "Get Dictation",
            description: "One saved dictation in full: its text, the words before Clean or Polish mode when the user kept them, and where it went.",
            inputSchema: """
                {"type":"object","properties":{"id":{"type":"string","description":"Dictation UUID from list_dictations or search_dictations"}},"required":["id"]}
                """,
            outputSchema: getOutputSchema,
            annotations: .readOnly,
            handler: { data in
                let args = try JSONDecoder().decode(GetArguments.self, from: data)
                guard let uuid = UUID(uuidString: args.id) else { throw ToolboxError.badDictationID }
                let read = try await reader.record(DictationRecordID(rawValue: uuid))
                let text: String
                switch read {
                case .notAllowed:
                    text = notAllowed
                case .allowed(nil):
                    text = "secreteo-dictations/1 id=\(uuid.uuidString)\n\nNo such dictation."
                case .allowed(let record?):
                    text = detail(record)
                }
                return MCPToolResult(
                    text: text,
                    structuredContentJSON: try encodeStructured(structuredGet(read, id: uuid.uuidString)),
                    notice: notice(read))
            })
    }
    // swiftlint:enable line_length

    /// One content-free header, then one entry per dictation.
    static func render(_ read: DictationAgentRead<DictationRecordPage>) -> String {
        guard case .allowed(let page) = read else { return notAllowed }
        return render(page, header: header(page), byMeaning: { _ in false })
    }

    /// A search also says how many of its matches hold none of the words, and marks them.
    static func render(_ read: DictationAgentRead<DictationSearchPage>) -> String {
        guard case .allowed(let search) = read else { return notAllowed }
        return render(
            search.page, header: header(search.page) + " by_meaning=\(search.meaningMatches)",
            byMeaning: search.matchesByMeaning(at:))
    }

    private static func nextOffset(for page: DictationRecordPage) -> Int? {
        let shown = page.records.count
        return shown > 0 && page.offset + shown < page.total ? page.offset + shown : nil
    }

    private static func preview(of text: String) -> (text: String, truncated: Bool) {
        guard text.count > previewLength else { return (text, false) }
        return (String(text.prefix(previewLength)), true)
    }

    private static func roundedDurationSeconds(_ duration: TimeInterval) -> Int {
        duration.isFinite ? Int(duration.rounded()) : 0
    }

    private static func header(_ page: DictationRecordPage) -> String {
        let shown = page.records.count
        let range = shown == 0 ? "none" : "\(page.offset + 1)-\(page.offset + shown)"
        let next = nextOffset(for: page).map(String.init) ?? "none"
        return "secreteo-dictations/1 total=\(page.total) range=\(range) next_offset=\(next)"
    }

    private static func render(
        _ page: DictationRecordPage, header: String, byMeaning: (Int) -> Bool
    ) -> String {
        guard !page.records.isEmpty else {
            return header + "\n\n" + (page.total == 0 ? "No dictations match." : "Offset is past the end.")
        }
        return header + "\n\n" + page.records.enumerated().map { index, record in
            entry(record, byMeaning: byMeaning(index))
        }.joined(separator: "\n\n")
    }

    static func entry(_ record: DictationRecord, byMeaning: Bool = false) -> String {
        let slice = preview(of: record.text)
        let text = slice.truncated ? slice.text + "… (get_dictation for the full text)" : slice.text
        return summaryLine(record) + (byMeaning ? " · matched by meaning" : "") + "\n" + indented(text)
    }

    static func detail(_ record: DictationRecord) -> String {
        var parts = [
            "secreteo-dictations/1 id=\(record.id.rawValue.uuidString)",
            summaryLine(record) + " · \(roundedDurationSeconds(record.duration)) s",
            "Text:\n" + indented(record.text)
        ]
        if let original = record.originalText {
            parts.append("Before Clean or Polish mode:\n" + indented(original))
        }
        return parts.joined(separator: "\n\n")
    }

    private static func summaryLine(_ record: DictationRecord) -> String {
        [
            record.id.rawValue.uuidString,
            record.createdAt.formatted(.iso8601),
            record.applicationName ?? "unknown app",
            deliveryLabel(record.delivery),
            record.mode.rawValue
        ].joined(separator: " · ")
    }

    private static func deliveryLabel(_ delivery: DictationRecordDelivery) -> String {
        switch delivery {
        case .verified: "inserted"
        case .dispatched: "sent, not verified"
        case .notDelivered: "not delivered"
        }
    }

    private static func indented(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { "  " + $0 }.joined(separator: "\n")
    }

    // MARK: - Structured payloads

    private static func encodeStructured<Payload: Encodable>(_ payload: Payload) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(payload)
    }

    private static func notice<Value>(_ read: DictationAgentRead<Value>) -> String? {
        if case .notAllowed = read { notAllowed } else { nil }
    }

    private static func structuredList(_ read: DictationAgentRead<DictationRecordPage>) -> StructuredListPayload {
        guard case .allowed(let page) = read else {
            return StructuredListPayload(allowed: false, total: nil, offset: nil, nextOffset: nil, items: nil)
        }
        return StructuredListPayload(
            allowed: true,
            total: page.total,
            offset: page.offset,
            nextOffset: nextOffset(for: page),
            items: page.records.map { record in
                let slice = preview(of: record.text)
                return StructuredSummaryItem(
                    id: record.id.rawValue.uuidString,
                    createdAt: record.createdAt.formatted(.iso8601),
                    applicationName: record.applicationName,
                    delivery: deliveryLabel(record.delivery),
                    mode: record.mode.rawValue,
                    preview: slice.text,
                    truncated: slice.truncated)
            })
    }

    private static func structuredSearch(_ read: DictationAgentRead<DictationSearchPage>) -> StructuredSearchPayload {
        guard case .allowed(let search) = read else {
            return StructuredSearchPayload(
                allowed: false, total: nil, offset: nil, nextOffset: nil, byMeaning: nil, items: nil)
        }
        let page = search.page
        return StructuredSearchPayload(
            allowed: true,
            total: page.total,
            offset: page.offset,
            nextOffset: nextOffset(for: page),
            byMeaning: search.meaningMatches,
            items: page.records.enumerated().map { index, record in
                let slice = preview(of: record.text)
                return StructuredSearchItem(
                    id: record.id.rawValue.uuidString,
                    createdAt: record.createdAt.formatted(.iso8601),
                    applicationName: record.applicationName,
                    delivery: deliveryLabel(record.delivery),
                    mode: record.mode.rawValue,
                    preview: slice.text,
                    truncated: slice.truncated,
                    matchedByMeaning: search.matchesByMeaning(at: index))
            })
    }

    private static func structuredGet(
        _ read: DictationAgentRead<DictationRecord?>, id: String
    ) -> StructuredGetPayload {
        switch read {
        case .notAllowed:
            return StructuredGetPayload(allowed: false, id: id, found: false, dictation: nil)
        case .allowed(nil):
            return StructuredGetPayload(allowed: true, id: id, found: false, dictation: nil)
        case .allowed(let record?):
            return StructuredGetPayload(
                allowed: true,
                id: id,
                found: true,
                dictation: StructuredDetailItem(
                    id: record.id.rawValue.uuidString,
                    createdAt: record.createdAt.formatted(.iso8601),
                    applicationName: record.applicationName,
                    delivery: deliveryLabel(record.delivery),
                    mode: record.mode.rawValue,
                    durationSeconds: roundedDurationSeconds(record.duration),
                    text: record.text,
                    originalText: record.originalText))
        }
    }
}

private struct StructuredListPayload: Encodable {
    let allowed: Bool
    let total: Int?
    let offset: Int?
    let nextOffset: Int?
    let items: [StructuredSummaryItem]?
}

private struct StructuredSearchPayload: Encodable {
    let allowed: Bool
    let total: Int?
    let offset: Int?
    let nextOffset: Int?
    let byMeaning: Int?
    let items: [StructuredSearchItem]?
}

private struct StructuredGetPayload: Encodable {
    let allowed: Bool
    let id: String
    let found: Bool
    let dictation: StructuredDetailItem?
}

private struct StructuredSummaryItem: Encodable {
    let id: String
    let createdAt: String
    let applicationName: String?
    let delivery: String
    let mode: String
    let preview: String
    let truncated: Bool
}

private struct StructuredSearchItem: Encodable {
    let id: String
    let createdAt: String
    let applicationName: String?
    let delivery: String
    let mode: String
    let preview: String
    let truncated: Bool
    let matchedByMeaning: Bool
}

private struct StructuredDetailItem: Encodable {
    let id: String
    let createdAt: String
    let applicationName: String?
    let delivery: String
    let mode: String
    let durationSeconds: Int
    let text: String
    let originalText: String?
}

private struct ListArguments: Decodable {
    var offset: Int?
    var limit: Int?
}

private struct SearchArguments: Decodable {
    var query: String
    var application: String?
    var onlyNotDelivered: Bool?
    var offset: Int?
    var limit: Int?

    enum CodingKeys: String, CodingKey {
        case query, application, offset, limit
        case onlyNotDelivered = "only_not_delivered"
    }
}

private struct GetArguments: Decodable {
    var id: String
}
