import DictationKit
import Foundation
import GRDB
import SpeechCore
import Synchronization
import Testing

@testable import DictationStore

/// Deleting, deleting all and retention leave no trace of the words in the files.
@Suite
struct DictationHistoryErasureTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    enum Erase: CaseIterable {
        case one, all, retention, retentionOnSave
    }

    enum BlockedErase: CaseIterable {
        case one, all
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

    @Test(arguments: BlockedErase.allCases)
    func blockedEraseRetriesCheckpointInSameRunAndScrubsWAL(_ erase: BlockedErase) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("dictation-erase-retry-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent(DictationStore.fileName)
        let store = try DictationStore(
            databaseURL: url,
            busyTimeout: 0.05,
            checkpointRetryDelays: Array(repeating: .milliseconds(50), count: 40))
        _ = try await store.setDictationHistoryPolicy(
            isEnabled: true, keepsOriginal: true, retentionDays: 7, at: now)
        let token = "walretry\(UUID().uuidString.prefix(8).lowercased())"
        let secret = record("Borra \(token) ahora.", original: "eh \(token)", at: now)
        _ = try await store.recordDictation(secret, admittedGeneration: 0, at: now)
        let vector = (0..<16).map { Float(4_001 + $0) + 0.321 }
        #expect(try await store.saveDictationEmbedding(.init(recordID: secret.id, vector: vector), profile: "probe"))
        let vectorBytes = DictationStore.encode(vector)
        #expect(await store.checkpoint())

        let reader = try DictationStore.openForReading(at: url)
        let hold = holdReadTransaction(on: reader)
        defer { hold.release() }

        switch erase {
        case .one: #expect(try await store.deleteDictationRecord(secret.id))
        case .all: #expect(try await store.deleteAllDictationRecords() == 1)
        }

        #expect(store.hasPendingCheckpoint)
        hold.release()

        let cleared = await waitUntil { !store.hasPendingCheckpoint }
        #expect(cleared)
        #expect(!(try bytes(near: url).contains(Data(token.utf8))))
        #expect(!(try bytes(near: url).contains(vectorBytes)))
    }

    @Test
    func subsequentWriteOpportunisticallyRetriesPendingCheckpoint() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("dictation-erase-opportunistic-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent(DictationStore.fileName)
        let store = try DictationStore(databaseURL: url, busyTimeout: 0.05, checkpointRetryDelays: [])
        _ = try await store.setDictationHistoryPolicy(
            isEnabled: true, keepsOriginal: true, retentionDays: 7, at: now)
        let token = "walopportunistic\(UUID().uuidString.prefix(8).lowercased())"
        let secret = record("Nota \(token).", at: now)
        _ = try await store.recordDictation(secret, admittedGeneration: 0, at: now)
        #expect(await store.checkpoint())

        let reader = try DictationStore.openForReading(at: url)
        let hold = holdReadTransaction(on: reader)
        #expect(try await store.deleteDictationRecord(secret.id))
        #expect(store.hasPendingCheckpoint)
        hold.release()

        try await store.setDictationStatsEnabled(true)
        #expect(!store.hasPendingCheckpoint)
        #expect(!(try bytes(near: url).contains(Data(token.utf8))))
    }

    @Test
    func writesDoNotWaitForABlockedCheckpoint() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("dictation-erase-nowait-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent(DictationStore.fileName)
        let store = try DictationStore(
            databaseURL: url,
            busyTimeout: 2,
            checkpointRetryDelays: Array(repeating: .milliseconds(10), count: 200))
        _ = try await store.setDictationHistoryPolicy(
            isEnabled: true, keepsOriginal: false, retentionDays: 7, at: now)
        let erased = record("Uno.", at: now)
        _ = try await store.recordDictation(erased, admittedGeneration: 0, at: now)

        let hold = holdReadTransaction(on: try DictationStore.openForReading(at: url))
        defer { hold.release() }
        #expect(try await store.deleteDictationRecord(erased.id))
        // Long enough for a background retry to be under way.
        try await Task.sleep(for: .milliseconds(100))

        let elapsed = try await ContinuousClock().measure {
            _ = try await store.recordDictation(record("Dos.", at: now), admittedGeneration: 0, at: now)
            try await store.setDictationStatsEnabled(true)
        }
        #expect(elapsed < .seconds(1))
        #expect(store.hasPendingCheckpoint)
    }

    @Test
    func earlierSuccessKeepsTheRetryOfALaterBlockedErase() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("dictation-erase-order-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent(DictationStore.fileName)
        let store = try DictationStore(databaseURL: url, busyTimeout: 0.05, checkpointRetryDelays: [])
        _ = try await store.setDictationHistoryPolicy(
            isEnabled: true, keepsOriginal: false, retentionDays: 7, at: now)
        let erased = record("Uno.", at: now)
        _ = try await store.recordDictation(erased, admittedGeneration: 0, at: now)

        // Holds the writer, so the first checkpoint queues and its caller can be parked.
        let writer = WriterGate(store)
        let caller = GatedExecutor()
        let first = Task(executorPreference: caller) { await store.checkpoint() }
        caller.queue.sync {}
        caller.queue.suspend()
        writer.open()
        try await store.database.writeWithoutTransaction { _ in }

        let hold = holdReadTransaction(on: try DictationStore.openForReading(at: url))
        defer { hold.release() }
        #expect(try await store.deleteDictationRecord(erased.id))
        caller.queue.resume()

        #expect(await first.value)
        #expect(store.hasPendingCheckpoint)
    }

    @Test
    func readOnlyStoreNeverCheckpointsOrSchedulesRetry() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("dictation-erase-readonly-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent(DictationStore.fileName)
        _ = try DictationStore(databaseURL: url)
        let reader = try DictationStore.openForReading(at: url)

        #expect(!(await reader.checkpoint()))
        #expect(!reader.hasPendingCheckpoint)
    }

    @Test
    func pendingCheckpointRetryDoesNotRetainStore() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("dictation-erase-deinit-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent(DictationStore.fileName)

        func makeBlockedStore() async throws -> (weakRef: WeakBox, hold: ReadHold) {
            let store = try DictationStore(
                databaseURL: url, busyTimeout: 0.05, checkpointRetryDelays: [.seconds(60)])
            _ = try await store.setDictationHistoryPolicy(
                isEnabled: true, keepsOriginal: false, retentionDays: 7, at: now)
            let secret = record("Temporal.", at: now)
            _ = try await store.recordDictation(secret, admittedGeneration: 0, at: now)
            #expect(await store.checkpoint())
            let reader = try DictationStore.openForReading(at: url)
            let hold = holdReadTransaction(on: reader)
            #expect(try await store.deleteDictationRecord(secret.id))
            #expect(store.hasPendingCheckpoint)
            return (WeakBox(store), hold)
        }

        let (box, hold) = try await makeBlockedStore()
        defer { hold.release() }
        #expect(box.store == nil)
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

    private func holdReadTransaction(on reader: DictationStore) -> ReadHold {
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            _ = try? reader.database.read { database in
                _ = try Int.fetchOne(database, sql: "SELECT COUNT(*) FROM dictationRecord")
                entered.signal()
                release.wait()
            }
            finished.signal()
        }
        entered.wait()
        return ReadHold(releaseSemaphore: release, finishedSemaphore: finished)
    }

    private func waitUntil(_ condition: @Sendable () -> Bool) async -> Bool {
        for _ in 0..<100 where !condition() {
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }
}

private final class ReadHold: Sendable {
    private let releaseSemaphore: DispatchSemaphore
    private let finishedSemaphore: DispatchSemaphore
    private let released = Mutex(false)

    init(releaseSemaphore: DispatchSemaphore, finishedSemaphore: DispatchSemaphore) {
        self.releaseSemaphore = releaseSemaphore
        self.finishedSemaphore = finishedSemaphore
    }

    func release() {
        let shouldSignal = released.withLock { already -> Bool in
            guard !already else { return false }
            already = true
            return true
        }
        guard shouldSignal else { return }
        releaseSemaphore.signal()
        finishedSemaphore.wait()
    }
}

private final class WriterGate: Sendable {
    private let release = DispatchSemaphore(value: 0)

    init(_ store: DictationStore) {
        let entered = DispatchSemaphore(value: 0)
        let release = release
        store.database.asyncWriteWithoutTransaction { _ in
            entered.signal()
            release.wait()
        }
        entered.wait()
    }

    func open() { release.signal() }
}

private final class GatedExecutor: TaskExecutor {
    let queue = DispatchQueue(label: "gated-executor")

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
    }
}

private final class WeakBox {
    weak var store: DictationStore?
    init(_ store: DictationStore) { self.store = store }
}
