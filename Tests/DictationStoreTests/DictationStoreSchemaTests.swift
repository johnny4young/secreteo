import Foundation
import GRDB
import Testing

@testable import DictationStore

@Suite
struct DictationStoreSchemaTests {
    @Test
    func aNewStoreHasEveryTableWithEveryConsentOff() async throws {
        let store = try DictationStore.inMemory()
        try await store.database.read { database in
            #expect(try String.fetchAll(database, sql: "SELECT identifier FROM grdb_migrations") == ["v1", "v2"])
            let history = try #require(try Row.fetchOne(database, sql: "SELECT * FROM dictationHistoryPolicy"))
            #expect(history["isEnabled"] == false)
            #expect(history["keepsOriginal"] == false)
            #expect(history["exposesToAgents"] == false)
            #expect(history["retentionDays"] == 30)
            #expect(try Bool.fetchOne(database, sql: "SELECT isEnabled FROM dictationStatsPolicy") == false)
            #expect(try Set(database.columns(in: "dictationRecord").map(\.name)) == [
                "id", "createdAt", "durationMs", "text", "originalText", "mode", "language",
                "engine", "applicationName", "applicationBundleID", "delivery"
            ])
            for table in ["dictationRecordSearch", "dictationStatsDay", "dictationStatsCounted", "dictationEmbedding"] {
                #expect(try database.tableExists(table), "\(table)")
            }
        }
    }

    @Test
    func aVersionOneDatabaseGainsVectorsAndKeepsItsRows() async throws {
        try await withScratch { url in
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let old = try DatabaseQueue(path: url.path, configuration: DictationStore.configuration(readonly: false))
            try DictationSchema.migrator().migrate(old, upTo: "v1")
            try await old.write { database in
                try database.execute(
                    sql: """
                        INSERT INTO dictationRecord (id, createdAt, durationMs, text, mode, engine, delivery)
                        VALUES (?, ?, 1000, 'De la versión uno.', 'literal', 'parakeet', 'verified')
                        """,
                    arguments: [UUID().uuidString, Date(timeIntervalSince1970: 1_800_000_000)])
            }
            try old.close()

            let upgraded = try DictationStore(databaseURL: url)
            #expect(try await strings(upgraded, "SELECT identifier FROM grdb_migrations") == ["v1", "v2"])
            #expect(try await strings(upgraded, "SELECT text FROM dictationRecord") == ["De la versión uno."])
            #expect(try await strings(upgraded, "SELECT name FROM sqlite_master WHERE name = 'dictationEmbedding'")
                == ["dictationEmbedding"])
        }
    }

    @Test
    func anUpgradeKeepsTheRowsAndRunsOnlyTheNewMigration() async throws {
        try await withScratch { url in
            let first = try DictationStore(databaseURL: url)
            try await insertRecord("Una nota de prueba.", into: first)
            try first.database.close()

            let upgraded = try DictationStore(databaseURL: url, migrator: Self.migrator(addingNext: true))
            #expect(try await strings(upgraded, "SELECT identifier FROM grdb_migrations") == ["v1", "v2", "v3"])
            #expect(try await strings(upgraded, "SELECT text FROM dictationRecord") == ["Una nota de prueba."])
            #expect(try await strings(upgraded, "SELECT name FROM pragma_table_info('dictationRecord')")
                .contains("testColumn"))
        }
    }

    @Test
    func aFailedUpgradeLeavesThePreviousVersionWhole() async throws {
        try await withScratch { url in
            let first = try DictationStore(databaseURL: url)
            try await insertRecord("Sigue aquí.", into: first)
            try first.database.close()

            var failing = DictationSchema.migrator()
            failing.registerMigration("v3") { database in
                try database.execute(sql: "DELETE FROM dictationRecord")
                throw DatabaseError(resultCode: .SQLITE_ABORT, message: "synthetic failure")
            }
            #expect(throws: DatabaseError.self) { try DictationStore(databaseURL: url, migrator: failing) }

            let reopened = try DictationStore(databaseURL: url)
            #expect(try await strings(reopened, "SELECT identifier FROM grdb_migrations") == ["v1", "v2"])
            #expect(try await strings(reopened, "SELECT text FROM dictationRecord") == ["Sigue aquí."])
        }
    }

    @Test
    func anOlderBuildRefusesADatabaseFromANewerOneAndLeavesItUntouched() async throws {
        try await withScratch { url in
            let newer = try DictationStore(databaseURL: url, migrator: Self.migrator(addingNext: true))
            try await insertRecord("Escrito por una versión nueva.", into: newer)
            try newer.database.close()
            let before = try Data(contentsOf: url)

            #expect(throws: DictationStoreError.newerSchema) { try DictationStore(databaseURL: url) }
            #expect(try Data(contentsOf: url) == before, "the app refuses without writing")
            #expect(throws: DictationStoreError.newerSchema) { try DictationStore.openForReading(at: url) }
            #expect(try Data(contentsOf: url) == before, "a reader never writes")

            let again = try DictationStore(databaseURL: url, migrator: Self.migrator(addingNext: true))
            #expect(try await strings(again, "SELECT identifier FROM grdb_migrations") == ["v1", "v2", "v3"])
            #expect(try await strings(again, "SELECT text FROM dictationRecord") == ["Escrito por una versión nueva."])
        }
    }

    @Test
    func anotherProcessReadsWhileTheAppHoldsTheStoreButCannotWrite() async throws {
        try await withScratch { url in
            #expect(throws: DictationStoreError.notCreated) { try DictationStore.openForReading(at: url) }
            let app = try DictationStore(databaseURL: url)
            try await insertRecord("Visible para el lector.", into: app)

            let reader = try DictationStore.openForReading(at: url)
            #expect(try await strings(reader, "SELECT text FROM dictationRecord") == ["Visible para el lector."])
            await #expect(throws: DatabaseError.self) {
                try await reader.database.write { try $0.execute(sql: "DELETE FROM dictationRecord") }
            }
            #expect(throws: DictationStoreError.needsUpgrade) {
                try DictationStore.openForReading(at: url, migrator: Self.migrator(addingNext: true))
            }
        }
    }

    @Test
    func anotherProcessReadsAfterWriterDeallocatesAndSidecarsStayOwnerOnly() async throws {
        try await withScratch { url in
            weak var weakStore: DictationStore?
            do {
                let store = try DictationStore(databaseURL: url)
                weakStore = store
                try await insertRecord("Persiste tras cierre.", into: store)
                try await store.database.write {
                    try $0.execute(sql: "UPDATE dictationHistoryPolicy SET isEnabled = 1, exposesToAgents = 1")
                }
            }
            #expect(weakStore == nil, "writer must deallocate before read-only open")
            let walURL = URL(fileURLWithPath: url.path + "-wal")
            let shmURL = URL(fileURLWithPath: url.path + "-shm")
            #expect(FileManager.default.fileExists(atPath: walURL.path))
            #expect(FileManager.default.fileExists(atPath: shmURL.path))
            #expect(try permissions(of: walURL) == 0o600)
            #expect(try permissions(of: shmURL) == 0o600)

            let reader = try DictationStore.openForReading(at: url)
            #expect(try await strings(reader, "SELECT text FROM dictationRecord") == ["Persiste tras cierre."])
        }
    }

    @Test
    func sidecarlessWALDatabaseRecoversOnOpenAndReportsNeedsReopenOrNewerSchemaToReaders() async throws {
        try await withScratch { url in
            weak var weakStore: DictationStore?
            do {
                let store = try DictationStore(databaseURL: url)
                weakStore = store
                try await insertRecord("Antes de perder sidecars.", into: store)
                #expect(await store.checkpoint())
            }
            #expect(weakStore == nil)
            let walURL = URL(fileURLWithPath: url.path + "-wal")
            let shmURL = URL(fileURLWithPath: url.path + "-shm")
            try? FileManager.default.removeItem(at: walURL)
            try? FileManager.default.removeItem(at: shmURL)
            let bytesBefore = try Data(contentsOf: url)

            #expect(throws: DictationStoreError.needsReopen) { try DictationStore.openForReading(at: url) }
            #expect(try Data(contentsOf: url) == bytesBefore)
            #expect(!FileManager.default.fileExists(atPath: walURL.path))
            #expect(!FileManager.default.fileExists(atPath: shmURL.path))

            let reopened = try DictationStore(databaseURL: url)
            #expect(try await strings(reopened, "SELECT text FROM dictationRecord") == ["Antes de perder sidecars."])
            #expect(FileManager.default.fileExists(atPath: walURL.path))
            #expect(FileManager.default.fileExists(atPath: shmURL.path))
        }
    }

    @Test
    func sidecarlessNewerSchemaDatabaseIsRefusedUntouchedByWriterAndReader() async throws {
        try await withScratch { url in
            weak var weakNewer: DictationStore?
            do {
                let newer = try DictationStore(databaseURL: url, migrator: Self.migrator(addingNext: true))
                weakNewer = newer
                try await insertRecord("Esquema futuro.", into: newer)
                #expect(await newer.checkpoint())
            }
            #expect(weakNewer == nil)
            let walURL = URL(fileURLWithPath: url.path + "-wal")
            let shmURL = URL(fileURLWithPath: url.path + "-shm")
            try? FileManager.default.removeItem(at: walURL)
            try? FileManager.default.removeItem(at: shmURL)
            let before = try Data(contentsOf: url)

            #expect(throws: DictationStoreError.newerSchema) { try DictationStore(databaseURL: url) }
            #expect(throws: DictationStoreError.newerSchema) { try DictationStore.openForReading(at: url) }
            #expect(try Data(contentsOf: url) == before)
            #expect(!FileManager.default.fileExists(atPath: walURL.path))
            #expect(!FileManager.default.fileExists(atPath: shmURL.path))
        }
    }

    @Test
    func persistentWALTruncatesOnCleanCloseEvenAfterBlockedCheckpoint() async throws {
        try await withScratch { url in
            let token = "walprivacy\(UUID().uuidString.prefix(8).lowercased())"
            let walURL = URL(fileURLWithPath: url.path + "-wal")

            // Case 1: successful checkpoint leaves a 0-byte persistent WAL readable after deinit.
            weak var firstWeak: DictationStore?
            do {
                let store = try DictationStore(databaseURL: url)
                firstWeak = store
                try await insertRecord("Conservar esto.", into: store)
                try await insertRecord("Borrar \(token) ahora.", into: store)
                #expect(await store.checkpoint())
                try await store.database.write {
                    try $0.execute(sql: "DELETE FROM dictationRecord WHERE text LIKE ?", arguments: ["%\(token)%"])
                }
                #expect(await store.checkpoint())
            }
            #expect(firstWeak == nil)
            let walSize = (try FileManager.default.attributesOfItem(atPath: walURL.path)[.size] as? NSNumber)?.intValue
            #expect(walSize == 0)
            let reader = try DictationStore.openForReading(at: url)
            #expect(try await strings(reader, "SELECT text FROM dictationRecord") == ["Conservar esto."])
        }

        // Case 2: blocked checkpoint still truncates WAL on clean close via PRAGMA journal_size_limit = 0.
        try await withScratch { url in
            let token = "walblocked\(UUID().uuidString.prefix(8).lowercased())"
            weak var weakWriter: DictationStore?
            do {
                let store = try DictationStore(databaseURL: url)
                weakWriter = store
                try await insertRecord("Conservar siempre.", into: store)
                try await insertRecord("Secreto \(token) borrado.", into: store)
                #expect(await store.checkpoint())

                let (enteredStream, enteredContinuation) = AsyncStream<Void>.makeStream()
                let releaseReader = DispatchSemaphore(value: 0)
                let reader = try DictationStore.openForReading(at: url)
                let readerTask = Task.detached {
                    try reader.database.read { db in
                        _ = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM dictationRecord")
                        enteredContinuation.yield()
                        enteredContinuation.finish()
                        releaseReader.wait()
                    }
                }
                for await _ in enteredStream { break }
                try await store.database.write {
                    try $0.execute(sql: "DELETE FROM dictationRecord WHERE text LIKE ?", arguments: ["%\(token)%"])
                }
                #expect(await store.checkpoint() == false)
                releaseReader.signal()
                try await readerTask.value
            }
            #expect(weakWriter == nil)
            #expect(!(try bytes(near: url).contains(Data(token.utf8))))
            let verifiedReader = try DictationStore.openForReading(at: url)
            #expect(try await strings(verifiedReader, "SELECT text FROM dictationRecord") == ["Conservar siempre."])
        }
    }

    @Test
    func agentAccessCannotBeStoredWhileTheHistoryIsOff() async throws {
        let store = try DictationStore.inMemory()
        await #expect(throws: DatabaseError.self) {
            try await store.database.write {
                try $0.execute(sql: "UPDATE dictationHistoryPolicy SET isEnabled = 0, exposesToAgents = 1")
            }
        }
        try await store.database.write {
            try $0.execute(sql: "UPDATE dictationHistoryPolicy SET isEnabled = 1, exposesToAgents = 1")
        }
    }

    @Test
    func anExistingFileIsMadeOwnerOnly() async throws {
        try await withScratch { url in
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o644])
            _ = try DictationStore(databaseURL: url)
            #expect(try permissions(of: url) == 0o600)
        }
    }

    @Test
    func theFilesAreOwnerOnlyAndErasedTextLeavesNoBytesBehind() async throws {
        try await withScratch { url in
            let store = try DictationStore(databaseURL: url)
            let token = "zebracornio\(UUID().uuidString.prefix(8).lowercased())"
            try await insertRecord("Esta nota se queda.", into: store)
            try await insertRecord("Recuerda \(token) mañana.", into: store)
            #expect(await store.checkpoint())
            #expect(try bytes(near: url).contains(Data(token.utf8)), "the probe must reach the file first")

            try await store.database.write {
                try $0.execute(sql: "DELETE FROM dictationRecord WHERE text LIKE ?", arguments: ["%\(token)%"])
            }
            #expect(await store.checkpoint())

            #expect(!(try bytes(near: url).contains(Data(token.utf8))))
            #expect(try permissions(of: url) == 0o600)
            #expect(try permissions(of: url.deletingLastPathComponent()) == 0o700)
            let secureDelete = try await store.database.read { try Int.fetchOne($0, sql: "PRAGMA secure_delete") }
            #expect(secureDelete == 1)
        }
    }

    @Test
    func theDefaultLocationIsTheAppsOwnFolder() {
        let url = DictationStore.defaultURL(bundleIdentifier: "com.johnny4young.secreteo")
        #expect(url.lastPathComponent == "Dictations.sqlite")
        #expect(url.deletingLastPathComponent().lastPathComponent == "com.johnny4young.secreteo")
        #expect(url.path.contains("/Library/Application Support/"))
    }

    // MARK: Helpers

    /// The shipped schema plus one version no build has yet.
    private static func migrator(addingNext: Bool) -> DatabaseMigrator {
        var migrator = DictationSchema.migrator()
        if addingNext {
            migrator.registerMigration("v3") { database in
                try database.alter(table: "dictationRecord") { $0.add(column: "testColumn", .text) }
            }
        }
        return migrator
    }

    private func insertRecord(_ text: String, into store: DictationStore) async throws {
        try await store.database.write { database in
            try database.execute(
                sql: """
                    INSERT INTO dictationRecord (id, createdAt, durationMs, text, mode, engine, delivery)
                    VALUES (?, ?, 1000, ?, 'literal', 'parakeet', 'verified')
                    """,
                arguments: [UUID().uuidString, Date(timeIntervalSince1970: 1_800_000_000), text])
        }
    }

    private func strings(_ store: DictationStore, _ sql: String) async throws -> [String] {
        try await store.database.read { try String.fetchAll($0, sql: sql) }
    }

    private func bytes(near url: URL) throws -> Data {
        try ["", "-wal", "-shm"].reduce(into: Data()) { data, suffix in
            let file = URL(fileURLWithPath: url.path + suffix)
            if FileManager.default.fileExists(atPath: file.path) { data += try Data(contentsOf: file) }
        }
    }

    private func permissions(of url: URL) throws -> Int {
        try (FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    private func withScratch(_ body: (URL) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("dictation-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await body(root.appendingPathComponent("private", isDirectory: true).appendingPathComponent("Dictations.sqlite"))
    }
}
