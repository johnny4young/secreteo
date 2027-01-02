import Darwin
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

    let database: any DatabaseWriter
    private let checkpointsOnDisk: Bool
    private let checkpointRetryDelays: [Duration]
    /// Set while a truncation is owed. It stays set after the retries run out.
    private let checkpointRetry = Mutex<Task<Void, Never>?>(nil)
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
        checkpointRetryDelays: [Duration] = DictationStore.defaultCheckpointRetryDelays,
        expectedOwnerUID: uid_t = getuid()
    ) throws {
        try Self.preparePrivateStore(at: databaseURL, expectedOwnerUID: expectedOwnerUID)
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
        checkpointRetry.withLock { $0?.cancel() }
    }

    var hasPendingCheckpoint: Bool {
        checkpointRetry.withLock { $0 != nil }
    }

    /// Moves the write-ahead log into the database and truncates it, so erased text no longer
    /// sits on disk. Waits for readers up to the busy timeout and says whether it finished.
    /// On disk, a blocked attempt starts a fresh round of background retries.
    @discardableResult
    public func checkpoint() async -> Bool {
        guard !database.configuration.readonly else { return false }
        return await checkpoint(waitingForReaders: true)
    }

    /// Opportunistically retries a previously blocked checkpoint after subsequent store writes.
    func retryPendingCheckpointIfNeeded() async {
        if hasPendingCheckpoint { _ = await checkpoint(waitingForReaders: false) }
    }

    private func checkpoint(waitingForReaders: Bool) async -> Bool {
        let truncated = await truncateLog(waitingForReaders: waitingForReaders)
        if !truncated, checkpointsOnDisk { restartCheckpointRetry() }
        return truncated
    }

    /// A retry passes `false`, so it never holds the only writer while a reader is there.
    private func truncateLog(waitingForReaders: Bool) async -> Bool {
        let result = try? await database.writeWithoutTransaction { database -> (Bool, Task<Void, Never>?) in
            let timeout: CInt =
                if case .timeout(let seconds) = database.configuration.busyMode { CInt(seconds * 1_000) } else { 0 }
            if !waitingForReaders { sqlite3_busy_timeout(database.sqliteConnection, 0) }
            // Not a PRAGMA: GRDB refuses statements once the task is cancelled.
            defer { sqlite3_busy_timeout(database.sqliteConnection, timeout) }
            guard try database.checkpoint(.truncate).walFrameCount == 0 else { return (false, nil) }
            // Taken while the writer is held, so it cannot be the retry of a later delete.
            return (true, self.checkpointRetry.withLock { $0.take() })
        }
        result?.1?.cancel()
        guard result?.0 == true else {
            Self.logger.warning("Truncating WAL checkpoint did not complete.")
            return false
        }
        return true
    }

    private func restartCheckpointRetry() {
        checkpointRetry.withLock { retry in
            retry?.cancel()
            retry = Task.detached(priority: .utility) { [weak self, delays = checkpointRetryDelays] in
                for delay in delays {
                    guard (try? await Task.sleep(for: delay)) != nil, let self else { return }
                    if await self.truncateLog(waitingForReaders: false) { return }
                }
            }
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

    /// Owner-only directory, database and SQLite sidecars, refusing symlinks without opening existing files.
    private static func preparePrivateStore(at url: URL, expectedOwnerUID: uid_t = getuid()) throws {
        try ensurePrivateDirectory(at: url.deletingLastPathComponent(), expectedOwnerUID: expectedOwnerUID)
        let path = normalizedPath(url.path)
        for suffix in ["-wal", "-shm", "-journal"] {
            try tightenPrivateFile(atPath: path + suffix, missingAllowed: true, expectedOwnerUID: expectedOwnerUID)
        }
        let descriptor = Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if descriptor >= 0 {
            guard fchmod(descriptor, 0o600) == 0 else {
                let failure = errno
                _ = close(descriptor)
                _ = unlink(path)
                throw posixError(failure)
            }
            guard close(descriptor) == 0 else {
                throw posixError(errno)
            }
            return
        }
        let failure = errno
        guard failure == EEXIST || failure == ELOOP else {
            throw posixError(failure)
        }
        try tightenPrivateFile(atPath: path, missingAllowed: false, expectedOwnerUID: expectedOwnerUID)
    }

    static func ensurePrivateDirectory(at directory: URL, expectedOwnerUID: uid_t = getuid()) throws {
        let path = normalizedPath(directory.path)
        var info = stat()
        if lstat(path, &info) != 0 {
            let failure = errno
            guard failure == ENOENT else { throw posixError(failure) }
            try FileManager.default.createDirectory(
                at: URL(fileURLWithPath: path, isDirectory: true),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            guard lstat(path, &info) == 0 else { throw posixError(errno) }
        }
        switch info.st_mode & S_IFMT {
        case S_IFDIR:
            break
        case S_IFLNK:
            throw POSIXError(.ELOOP)
        default:
            throw POSIXError(.ENOTDIR)
        }
        guard info.st_uid == expectedOwnerUID else {
            throw POSIXError(.EPERM)
        }
        if (info.st_mode & 0o7777) != 0o700, fchmodat(AT_FDCWD, path, 0o700, AT_SYMLINK_NOFOLLOW) != 0 {
            throw posixError(errno)
        }
    }

    static func tightenPrivateFile(
        atPath rawPath: String, missingAllowed: Bool, expectedOwnerUID: uid_t = getuid()
    ) throws {
        let path = normalizedPath(rawPath)
        var info = stat()
        if lstat(path, &info) != 0 {
            let failure = errno
            if missingAllowed, failure == ENOENT { return }
            throw posixError(failure)
        }
        try validatePrivateFile(info, expectedOwnerUID: expectedOwnerUID)
        if (info.st_mode & 0o7777) != 0o600, fchmodat(AT_FDCWD, path, 0o600, AT_SYMLINK_NOFOLLOW) != 0 {
            let failure = errno
            if missingAllowed, failure == ENOENT { return }
            throw posixError(failure)
        }
    }

    private static func validatePrivateFile(_ info: stat, expectedOwnerUID: uid_t) throws {
        switch info.st_mode & S_IFMT {
        case S_IFREG:
            break
        case S_IFLNK:
            throw POSIXError(.ELOOP)
        case S_IFDIR:
            throw POSIXError(.EISDIR)
        default:
            throw POSIXError(.EINVAL)
        }
        guard info.st_uid == expectedOwnerUID else {
            throw POSIXError(.EPERM)
        }
    }

    static func normalizedPath(_ rawPath: String) -> String {
        var path = rawPath
        while true {
            if path.count > 1, path.hasSuffix("/") {
                path.removeLast()
            } else if path.count > 2, path.hasSuffix("/.") {
                path.removeLast(2)
            } else if path == "/." {
                path = "/"
            } else {
                break
            }
        }
        return path
    }

    private static func posixError(_ code: Int32) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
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
