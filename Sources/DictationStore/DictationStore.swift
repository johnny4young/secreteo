import Foundation
import GRDB
import OSLog
import SQLite3
import SpeechCore
import Synchronization

public enum DictationStoreError: Error, Equatable {
    /// A newer Secreteo wrote this database. This build neither migrates nor writes it.
    case newerSchema
    /// The database has not been created by the app yet.
    case notCreated
    /// The app has not upgraded the database to this build's schema yet.
    case needsUpgrade
    /// WAL companion files are absent, so the app must open the store once before read-only clients can attach.
    case needsReopen
    case invalidDictationRecord(String)
    case invalidPersistedUUID(table: String, column: String, value: String)
    case invalidPersistedValue(table: String, column: String, value: String)
}

/// Secreteo's own database for dictation history, search and statistics.
public final class DictationStore: Sendable {
    public static let fileName = "Dictations.sqlite"
    static let defaultCheckpointRetryDelays: [Duration] = [.seconds(5), .seconds(15), .seconds(60)]
    private static let logger = Logger(subsystem: "com.johnny4young.secreteo", category: "dictation-store")

    private struct CheckpointState {
        var needsCheckpoint = false
        var retryTask: Task<Void, Never>?
        var retryGeneration: UInt64 = 0
    }

    let database: any DatabaseWriter
    private let checkpointsOnDisk: Bool
    private let checkpointRetryDelays: [Duration]
    private let checkpointState = Mutex(CheckpointState())
    /// Dictations deleted one by one in this run, so a retry still on screen cannot save them again.
    /// Changed only when a write commits; never on disk.
    let deletedRecordIDs = Mutex<Set<DictationRecordID>>([])

    /// In the app's Application Support folder, which the cask's `zap` removes.
    public static func defaultURL(bundleIdentifier: String) -> URL {
        URL.applicationSupportDirectory
            .appendingPathComponent(bundleIdentifier, isDirectory: true)
            .appendingPathComponent(fileName)
    }

    /// Creates or upgrades the database. A database from a newer build is refused untouched.
    public convenience init(databaseURL: URL) throws {
        try self.init(databaseURL: databaseURL, migrator: DictationSchema.migrator())
    }

    convenience init(
        databaseURL: URL,
        migrator: DatabaseMigrator = DictationSchema.migrator(),
        busyTimeout: TimeInterval = 2,
        checkpointRetryDelays: [Duration] = DictationStore.defaultCheckpointRetryDelays
    ) throws {
        try Self.createPrivateFile(at: databaseURL)
        // Read-only first: opening a writer would already change a newer database.
        if try Self.hasBeenSuperseded(at: databaseURL, migrator: migrator) {
            throw DictationStoreError.newerSchema
        }
        let pool = try DatabasePool(
            path: databaseURL.path,
            configuration: Self.configuration(readonly: false, persistWAL: true, busyTimeout: busyTimeout))
        try self.init(
            writer: pool,
            migrator: migrator,
            checkpointsOnDisk: true,
            checkpointRetryDelays: checkpointRetryDelays)
    }

    /// Opens an existing database without migrating it, for another process such as the MCP server.
    public static func openForReading(at databaseURL: URL) throws -> DictationStore {
        try openForReading(at: databaseURL, migrator: DictationSchema.migrator())
    }

    static func openForReading(at databaseURL: URL, migrator: DatabaseMigrator) throws -> DictationStore {
        guard FileManager.default.fileExists(atPath: databaseURL.path) else { throw DictationStoreError.notCreated }
        let pool: DatabasePool
        do {
            pool = try DatabasePool(path: databaseURL.path, configuration: configuration(readonly: true))
            try pool.read { database in
                if try migrator.hasBeenSuperseded(database) { throw DictationStoreError.newerSchema }
                guard try !migrator.appliedIdentifiers(database).isEmpty else { throw DictationStoreError.notCreated }
                guard try migrator.hasCompletedMigrations(database) else { throw DictationStoreError.needsUpgrade }
            }
        } catch let error as DatabaseError
            where error.resultCode == .SQLITE_CANTOPEN && !Self.hasWALSidecars(at: databaseURL) {
            if try Self.hasBeenSuperseded(at: databaseURL, migrator: migrator) {
                throw DictationStoreError.newerSchema
            }
            throw DictationStoreError.needsReopen
        }
        return DictationStore(reader: pool)
    }

    /// Ephemeral store for tests.
    public static func inMemory() throws -> DictationStore {
        try DictationStore(writer: DatabaseQueue(configuration: configuration(readonly: false)))
    }

    init(
        writer: any DatabaseWriter,
        migrator: DatabaseMigrator = DictationSchema.migrator(),
        checkpointsOnDisk: Bool = false,
        checkpointRetryDelays: [Duration] = DictationStore.defaultCheckpointRetryDelays
    ) throws {
        if try writer.read({ try migrator.hasBeenSuperseded($0) }) { throw DictationStoreError.newerSchema }
        try migrator.migrate(writer)
        database = writer
        self.checkpointsOnDisk = checkpointsOnDisk
        self.checkpointRetryDelays = checkpointRetryDelays
    }

    private init(reader: DatabasePool) {
        database = reader
        checkpointsOnDisk = false
        checkpointRetryDelays = []
    }

    deinit {
        let pending = checkpointState.withLock { state -> Task<Void, Never>? in
            let task = state.retryTask
            state.retryTask = nil
            return task
        }
        pending?.cancel()
    }

    var hasPendingCheckpoint: Bool {
        checkpointState.withLock(\.needsCheckpoint)
    }

    /// Moves the write-ahead log into the database and truncates it, so erased text no longer
    /// sits in the log. Waits for readers up to the busy timeout and says whether it finished.
    /// When a disk-backed checkpoint cannot finish (for example behind an active reader), a
    /// bounded background retry runs until truncation succeeds.
    @discardableResult
    public func checkpoint() async -> Bool {
        guard !database.configuration.readonly else { return false }
        return await runCheckpoint(scheduleRetryOnFailure: checkpointsOnDisk)
    }

    /// Opportunistically retries a previously blocked checkpoint after subsequent store writes.
    func retryPendingCheckpointIfNeeded() async {
        guard checkpointsOnDisk, hasPendingCheckpoint else { return }
        _ = await runCheckpoint(scheduleRetryOnFailure: true)
    }

    private func runCheckpoint(scheduleRetryOnFailure: Bool) async -> Bool {
        let truncated: Bool
        do {
            let result = try await database.writeWithoutTransaction { try $0.checkpoint(.truncate) }
            truncated = result.walFrameCount == 0
        } catch {
            truncated = false
        }
        if truncated {
            let pending = checkpointState.withLock { state -> Task<Void, Never>? in
                state.needsCheckpoint = false
                state.retryGeneration &+= 1
                let task = state.retryTask
                state.retryTask = nil
                return task
            }
            pending?.cancel()
            return true
        }
        Self.logger.warning("Truncating WAL checkpoint did not complete; scheduling retry.")
        if scheduleRetryOnFailure {
            scheduleCheckpointRetry()
        } else {
            checkpointState.withLock { $0.needsCheckpoint = true }
        }
        return false
    }

    private func scheduleCheckpointRetry() {
        checkpointState.withLock { state in
            state.needsCheckpoint = true
            guard state.retryTask == nil, !checkpointRetryDelays.isEmpty else { return }
            state.retryGeneration &+= 1
            let generation = state.retryGeneration
            let delays = checkpointRetryDelays
            state.retryTask = Task.detached(priority: .utility) { [weak self] in
                for delay in delays {
                    do {
                        try await Task.sleep(for: delay)
                    } catch {
                        break
                    }
                    guard let self else { return }
                    if await self.runCheckpoint(scheduleRetryOnFailure: false) {
                        return
                    }
                }
                self?.clearRetryTask(generation: generation)
            }
        }
    }

    private func clearRetryTask(generation: UInt64) {
        checkpointState.withLock { state in
            guard state.retryGeneration == generation else { return }
            state.retryTask = nil
        }
    }

    static func configuration(
        readonly: Bool, persistWAL: Bool = false, busyTimeout: TimeInterval = 2
    ) -> Configuration {
        var configuration = Configuration()
        configuration.readonly = readonly
        configuration.label = "DictationStore"
        // Another process may be reading; wait for it instead of failing at once.
        configuration.busyMode = .timeout(busyTimeout)
        configuration.prepareDatabase { database in
            // Deleted text is overwritten with zeros instead of left in free pages.
            try database.execute(sql: "PRAGMA secure_delete = ON")
            // DatabasePool runs prepareDatabase on readers too; keep persistent WAL on the disk writer only.
            if persistWAL, !database.configuration.readonly {
                var flag: CInt = 1
                let code = withUnsafeMutablePointer(to: &flag) { pointer in
                    sqlite3_file_control(database.sqliteConnection, nil, SQLITE_FCNTL_PERSIST_WAL, pointer)
                }
                guard code == SQLITE_OK else {
                    throw DatabaseError(resultCode: ResultCode(rawValue: code))
                }
                try database.execute(sql: "PRAGMA journal_size_limit = 0")
            }
        }
        return configuration
    }

    /// Owner-only before SQLite opens it, so the log and shared-memory files inherit the mode.
    private static func createPrivateFile(at url: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        if manager.fileExists(atPath: url.path) {
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } else if !manager.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: url.path])
        }
    }

    private static func hasWALSidecars(at url: URL) -> Bool {
        let manager = FileManager.default
        return manager.fileExists(atPath: url.path + "-wal")
            && manager.fileExists(atPath: url.path + "-shm")
    }

    private static func hasBeenSuperseded(at url: URL, migrator: DatabaseMigrator) throws -> Bool {
        let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        guard size > 0 else { return false }
        func probe(_ name: String) throws -> Bool {
            let queue = try DatabaseQueue(path: name, configuration: configuration(readonly: true))
            defer { try? queue.close() }
            return try queue.read { try migrator.hasBeenSuperseded($0) }
        }
        do {
            return try probe(url.path)
        } catch let error as DatabaseError where error.resultCode == .SQLITE_CANTOPEN && !hasWALSidecars(at: url) {
            // A WAL database without its sidecars opens read-only only as an immutable URI, which creates none.
            return try probe(url.absoluteString + "?immutable=1")
        }
    }
}
