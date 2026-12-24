import DictationKit
import Foundation
import GRDB
import SpeechCore
import Testing

@testable import DictationStore

/// Deleting, deleting all and retention leave no trace of the words in the files.
@Suite
struct DictationHistoryErasureTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    enum Erase: CaseIterable {
        case one, all, retention, retentionOnSave
    }

    @Test(arguments: Erase.allCases)
    func erasedWordsLeaveNoBytesBehind(_ erase: Erase) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("dictation-erase-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent(DictationStore.fileName)
        let store = try DictationStore(databaseURL: url)
        _ = try await store.setDictationHistoryPolicy(
            isEnabled: true, keepsOriginal: true, retentionDays: 7, at: now)
        let token = "zebracornio\(UUID().uuidString.prefix(8).lowercased())"
        let old = now.addingTimeInterval(-10 * 86_400)
        let expires = erase == .retention || erase == .retentionOnSave
        let secret = record("Recuerda \(token) mañana.", original: "eh \(token)", at: expires ? old : now)
        _ = try await store.recordDictation(record("Esta nota se queda.", at: now), admittedGeneration: 0, at: old)
        _ = try await store.recordDictation(secret, admittedGeneration: 0, at: old)
        // A vector is derived from the words, so it must go with them.
        let vector = (0..<16).map { Float(9_001 + $0) + 0.123_45 }
        #expect(try await store.saveDictationEmbedding(.init(recordID: secret.id, vector: vector), profile: "probe"))
        let vectorBytes = DictationStore.encode(vector)
        #expect(await store.checkpoint())
        #expect(try bytes(near: url).contains(Data(token.utf8)), "the probe must reach the file first")
        #expect(try bytes(near: url).contains(vectorBytes), "the vector probe must reach the file first")

        switch erase {
        case .one: _ = try await store.deleteDictationRecord(secret.id)
        case .all: try await store.deleteAllDictationRecords()
        case .retention: try await store.purgeExpiredDictationRecords(at: now)
        case .retentionOnSave: _ = try await store.recordDictation(record("Otra nota.", at: now), admittedGeneration: 0, at: now)
        }

        #expect(!(try bytes(near: url).contains(Data(token.utf8))))
        #expect(!(try bytes(near: url).contains(vectorBytes)))
    }

    @Test
    func openingEmptiesTheLogLeftByAnUnclosedRun() async throws {
        try await withLeftoverLog { url, token in
            let store = try DictationStore(databaseURL: url)
            // The writer is serial, so this returns after whatever the open queued.
            try await store.database.writeWithoutTransaction { _ in }

            #expect(!(try bytes(in: url, "-wal").contains(token)))
            #expect(!(try bytes(in: url, "").contains(token)))
            let records = try await store.dictationRecords(limit: 10)
            #expect(records.map(\.text) == ["Esta nota se queda."])
        }
    }

    @Test(arguments: [true, false])
    func openingDoesNotWaitForAnAttachedReader(readerLeaves: Bool) async throws {
        try await withLeftoverLog { url, token in
            let reader = try readerHoldingSnapshot(of: url)
            let store = try DictationStore(databaseURL: url)
            // An open that waited would have given up on the log before the reader could leave.
            if readerLeaves { try reader.inDatabase { try $0.commit() } }
            try await store.database.writeWithoutTransaction { _ in }

            #expect(try bytes(in: url, "-wal").contains(token) == !readerLeaves)
            let records = try await store.dictationRecords(limit: 10)
            #expect(records.map(\.text) == ["Esta nota se queda."])
        }
    }

    /// The files of a run that ended without closing its store, after a reader blocked a delete's checkpoint.
    private func withLeftoverLog(_ body: (URL, Data) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("dictation-leftover-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("open").appendingPathComponent(DictationStore.fileName)
        let left = root.appendingPathComponent("left").appendingPathComponent(DictationStore.fileName)
        let store = try DictationStore(databaseURL: url)
        _ = try await store.setDictationHistoryPolicy(isEnabled: true, keepsOriginal: true, retentionDays: 7, at: now)
        let token = "zebracornio\(UUID().uuidString.prefix(8).lowercased())"
        let secret = record("Recuerda \(token) mañana.", at: now)
        _ = try await store.recordDictation(record("Esta nota se queda.", at: now), admittedGeneration: 0, at: now)
        _ = try await store.recordDictation(secret, admittedGeneration: 0, at: now)

        let reader = try readerHoldingSnapshot(of: url)
        #expect(try await store.deleteDictationRecord(secret.id))
        try FileManager.default.createDirectory(at: left.deletingLastPathComponent(), withIntermediateDirectories: true)
        for suffix in ["", "-wal", "-shm"] {
            try FileManager.default.copyItem(atPath: url.path + suffix, toPath: left.path + suffix)
        }
        try reader.inDatabase { try $0.commit() }
        try #require(try bytes(in: left, "-wal").contains(Data(token.utf8)), "the log must still hold the word")

        try await body(left, Data(token.utf8))
    }

    private func readerHoldingSnapshot(of url: URL) throws -> DatabaseQueue {
        var configuration = DictationStore.configuration(readonly: true)
        configuration.allowsUnsafeTransactions = true
        let reader = try DatabaseQueue(path: url.path, configuration: configuration)
        try reader.inDatabase {
            try $0.beginTransaction()
            _ = try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM dictationRecord")
        }
        return reader
    }

    private func bytes(in url: URL, _ suffix: String) throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: url.path + suffix))
    }

    private func record(_ text: String, original: String? = nil, at createdAt: Date) -> DictationRecord {
        DictationRecord(
            id: DictationRecordID(), createdAt: createdAt, duration: 1, text: text, originalText: original,
            mode: .clean, language: "es", engine: "parakeet", applicationName: "Notes",
            applicationBundleID: nil, delivery: .verified)
    }

    private func bytes(near url: URL) throws -> Data {
        try ["", "-wal", "-shm"].reduce(into: Data()) { data, suffix in
            let file = URL(fileURLWithPath: url.path + suffix)
            if FileManager.default.fileExists(atPath: file.path) { data += try Data(contentsOf: file) }
        }
    }
}
