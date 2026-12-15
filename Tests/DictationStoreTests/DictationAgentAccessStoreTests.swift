import Foundation
import SpeechCore
import DictationKit
import XCTest

@testable import DictationStore

final class DictationAgentAccessStoreTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testAgentsReadOnlyWhileBothHistoryAndSharingAreOn() async throws {
        let store = try DictationStore.inMemory()
        let generation = try await store.setDictationHistoryPolicy(
            isEnabled: true, keepsOriginal: false, retentionDays: 30, at: now).generation
        _ = try await store.recordDictation(record(), admittedGeneration: generation, at: now)

        let notShared = try await store.dictationRecordsForAgents(matching: .all, offset: 0, limit: 10)
        let shared = try await enableSharing(store)
        let page = try await store.dictationRecordsForAgents(matching: .all, offset: 0, limit: 10)
        _ = try await store.setDictationHistoryPolicy(
            isEnabled: false, keepsOriginal: false, retentionDays: 30, exposesToAgents: true, at: now)
        let historyOff = try await store.dictationRecordsForAgents(matching: .all, offset: 0, limit: 10)
        let reenabled = try await store.setDictationHistoryPolicy(
            isEnabled: true, keepsOriginal: false, retentionDays: 30, at: now)

        XCTAssertEqual(notShared, .notAllowed)
        XCTAssertTrue(shared.agentsCanRead)
        guard case .allowed(let allowed) = page else { return XCTFail("sharing on must read") }
        XCTAssertEqual(allowed.total, 1)
        XCTAssertEqual(historyOff, .notAllowed, "history off with a stale sharing flag still reads nothing")
        XCTAssertFalse(reenabled.exposesToAgents, "turning history back on does not re-share it")
    }

    func testOffsetPagesCountTheFilteredTotal() async throws {
        let store = try DictationStore.inMemory()
        let generation = try await enableSharing(store).generation
        for index in 0..<5 {
            _ = try await store.recordDictation(
                record(text: index.isMultiple(of: 2) ? "Nota par \(index)" : "Odd \(index)",
                       createdAt: now.addingTimeInterval(Double(-index))),
                admittedGeneration: generation, at: now)
        }
        let first = try await store.dictationRecordsForAgents(matching: .init(query: "nota"), offset: 0, limit: 2)
        let second = try await store.dictationRecordsForAgents(matching: .init(query: "nota"), offset: 2, limit: 2)
        let negative = try await store.dictationRecordsForAgents(matching: .all, offset: -3, limit: 0)

        guard case .allowed(let a) = first, case .allowed(let b) = second, case .allowed(let c) = negative
        else { return XCTFail("sharing is on") }
        XCTAssertEqual(a.total, 3)
        XCTAssertEqual(a.records.map(\.text) + b.records.map(\.text), ["Nota par 0", "Nota par 2", "Nota par 4"])
        XCTAssertEqual(c.offset, 0)
        XCTAssertEqual(c.records.count, 1, "a zero limit still reads one row")
    }

    func testOneDictationIsReadOnlyWithSharingOn() async throws {
        let store = try DictationStore.inMemory()
        let generation = try await store.setDictationHistoryPolicy(
            isEnabled: true, keepsOriginal: false, retentionDays: 30, at: now).generation
        let dictation = record()
        _ = try await store.recordDictation(dictation, admittedGeneration: generation, at: now)

        let refused = try await store.dictationRecordForAgents(dictation.id)
        _ = try await enableSharing(store)
        let found = try await store.dictationRecordForAgents(dictation.id)
        let missing = try await store.dictationRecordForAgents(DictationRecordID())

        XCTAssertEqual(refused, .notAllowed)
        XCTAssertEqual(found, .allowed(dictation))
        XCTAssertEqual(missing, .allowed(nil))
    }

    func testAgentReadsOmitDictationsPastRetentionEvenWithoutPurging() async throws {
        let store = try DictationStore.inMemory()
        let generation = try await store.setDictationHistoryPolicy(
            isEnabled: true, keepsOriginal: false, retentionDays: 7, exposesToAgents: true, at: now).generation
        let expired = record(text: "Dictado expirado de hace diez días.", createdAt: now.addingTimeInterval(-10 * 86_400))
        let fresh = record(text: "Dictado vigente de ayer.", createdAt: now.addingTimeInterval(-86_400))
        _ = try await store.recordDictation(expired, admittedGeneration: generation, at: now.addingTimeInterval(-10 * 86_400))
        _ = try await store.recordDictation(fresh, admittedGeneration: generation, at: now)
        _ = try await store.saveDictationEmbedding(
            DictationEmbedding(recordID: expired.id, vector: [1, 0]), profile: "test")
        _ = try await store.saveDictationEmbedding(
            DictationEmbedding(recordID: fresh.id, vector: [0, 1]), profile: "test")

        let directExpired = try await store.dictationRecordForAgents(expired.id, now: now)
        let directFresh = try await store.dictationRecordForAgents(fresh.id, now: now)
        let search = try await store.searchDictationsForAgents(
            matching: DictationRecordFilter(query: "expirado"),
            meaning: DictationMeaningQuery(profile: "test", vector: [1, 0]),
            offset: 0, limit: 10, now: now)

        XCTAssertEqual(directExpired, .allowed(nil))
        XCTAssertEqual(directFresh, .allowed(fresh))
        guard case .allowed(let page) = search else { return XCTFail("sharing is on") }
        XCTAssertTrue(page.page.records.isEmpty)
        XCTAssertEqual(page.page.total, 0)
        XCTAssertEqual(page.meaningMatches, 0)
    }

    @discardableResult
    private func enableSharing(_ store: DictationStore) async throws -> DictationHistoryPolicy {
        try await store.setDictationHistoryPolicy(
            isEnabled: true, keepsOriginal: false, retentionDays: 30, exposesToAgents: true, at: now)
    }

    private func record(text: String = "No borres estas notas.", createdAt: Date? = nil) -> DictationRecord {
        DictationRecord(
            id: DictationRecordID(), createdAt: createdAt ?? now, duration: 2, text: text, originalText: nil,
            mode: .literal, language: nil, engine: "parakeet", applicationName: "Notes",
            applicationBundleID: nil, delivery: .verified)
    }
}
