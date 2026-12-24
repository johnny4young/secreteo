import DictationKit
import DictationStore
import SpeechCore
import SQLite3
import XCTest

@testable import DictationSession

/// The launch load over the files a previous run left behind.
@MainActor
final class DictationHistoryLaunchTests: XCTestCase {
    private let token = "zebracornio\(UUID().uuidString.prefix(8).lowercased())"
    private let kept = "Esta nota se queda."

    func testLaunchEmptiesTheLogLeftByAnUnclosedRunWithHistoryOnOrOff() async throws {
        for historyIsOn in [true, false] {
            let url = try await leftoverFiles(historyIsOn: historyIsOn)
            let feature = try makeFeature(url)

            feature.start()

            let emptied = await TestPolling.until { (try? self.holdsToken(url, "-wal")) == false }
            XCTAssertTrue(emptied, "history on: \(historyIsOn)")
            XCTAssertFalse(try holdsToken(url, ""))
            let loaded = await TestPolling.until { feature.history.isLoaded }
            XCTAssertTrue(loaded)
            XCTAssertEqual(feature.history.policy.isEnabled, historyIsOn)
            XCTAssertEqual(feature.history.records.map(\.text), [kept])
        }
    }

    func testAReaderAttachedAtLaunchDelaysNeitherTheLoadNorAdmission() async throws {
        let url = try await leftoverFiles(historyIsOn: true)
        let reader = try readerHoldingSnapshot(of: url)
        defer { sqlite3_close(reader) }
        let started = ContinuousClock.now
        let feature = try makeFeature(url)

        await feature.loadDictationHistory()

        XCTAssertLessThan(ContinuousClock.now - started, .milliseconds(1_500), "the busy timeout is 2 s")
        XCTAssertTrue(feature.history.isLoaded)
        let write = try XCTUnwrap(feature.history.admit())
        // Saves, erases and another load queue behind the launch checkpoint and still succeed.
        let saved = await write(record("Otra nota."))
        XCTAssertTrue(saved)
        await feature.history.load()
        let other = try XCTUnwrap(feature.history.records.first { $0.text == "Otra nota." })
        await feature.history.delete(other.id)
        XCTAssertNil(feature.history.failure)
        XCTAssertEqual(feature.history.records.map(\.text), [kept])
    }

    /// The files of a run that ended without closing its store, after a reader blocked a delete's checkpoint.
    private func leftoverFiles(historyIsOn: Bool) async throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("dictation-launch-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("open").appendingPathComponent(DictationStore.fileName)
        let left = root.appendingPathComponent("left").appendingPathComponent(DictationStore.fileName)
        let store = try DictationStore(databaseURL: url)
        _ = try await store.setDictationHistoryPolicy(isEnabled: true, keepsOriginal: false, retentionDays: 7)
        let secret = record("Recuerda \(token) mañana.")
        _ = try await store.recordDictation(record(kept), admittedGeneration: 0)
        _ = try await store.recordDictation(secret, admittedGeneration: 0)

        let reader = try readerHoldingSnapshot(of: url)
        defer { sqlite3_close(reader) }
        let deleted = try await store.deleteDictationRecord(secret.id)
        XCTAssertTrue(deleted)
        if !historyIsOn {
            _ = try await store.setDictationHistoryPolicy(isEnabled: false, keepsOriginal: false, retentionDays: 7)
        }
        try FileManager.default.createDirectory(at: left.deletingLastPathComponent(), withIntermediateDirectories: true)
        for suffix in ["", "-wal", "-shm"] {
            try FileManager.default.copyItem(atPath: url.path + suffix, toPath: left.path + suffix)
        }
        XCTAssertTrue(try holdsToken(left, "-wal"), "the log must still hold the word")
        return left
    }

    private func makeFeature(_ url: URL) throws -> DictationFeature {
        let suite = ScratchDefaults("DictationHistoryLaunchTests")
        addTeardownBlock { suite.remove() }
        return try DictationFeature(
            usesTemporaryStore: true, arguments: [], defaults: suite.defaults, dictationStoreURL: url)
    }

    /// A read-only process mid-read, which a truncating checkpoint has to wait for.
    private func readerHoldingSnapshot(of url: URL) throws -> OpaquePointer {
        var reader: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(url.path, &reader, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(reader, "BEGIN; SELECT COUNT(*) FROM dictationRecord", nil, nil, nil), SQLITE_OK)
        return try XCTUnwrap(reader)
    }

    private func holdsToken(_ url: URL, _ suffix: String) throws -> Bool {
        try Data(contentsOf: URL(fileURLWithPath: url.path + suffix)).contains(Data(token.utf8))
    }

    private func record(_ text: String) -> DictationRecord {
        DictationRecord(
            id: DictationRecordID(), createdAt: Date(), duration: 1, text: text, originalText: nil,
            mode: .clean, language: "es", engine: "parakeet", applicationName: "Notes",
            applicationBundleID: nil, delivery: .verified)
    }
}
