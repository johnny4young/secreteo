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

    // Apple's SQLite already persists the log, so only the size limit tells the writer's own setting apart.
    @Test
    func theWriterEmptiesItsLogOnCloseWithoutRelyingOnSystemDefaults() async throws {
        try await withScratch { url in
            weak var closed: DictationStore?
            do {
                let store = try DictationStore(databaseURL: url)
                closed = store
                try await insertRecord("Queda en el registro.", into: store)
                let limit = try await store.database.writeWithoutTransaction {
                    try Int.fetchOne($0, sql: "PRAGMA journal_size_limit")
                }
                #expect(limit == 0)
            }
            #expect(closed == nil)
            let log = try FileManager.default.attributesOfItem(atPath: url.path + "-wal")
            #expect(log[.size] as? Int == 0)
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
    func anExistingDirectoryAndSidecarsAreMadeOwnerOnly() async throws {
        try await withScratch { url in
            try await insertRecord("Permisos existentes.", into: DictationStore(databaseURL: url))
            let paths = [url.deletingLastPathComponent().path, url.path, url.path + "-wal", url.path + "-shm"]
            for path in paths {
                try FileManager.default.setAttributes(
                    [.posixPermissions: path == paths[0] ? 0o755 : 0o644], ofItemAtPath: path)
            }

            _ = try DictationStore(databaseURL: url)
            #expect(try paths.map { try permissions(of: URL(fileURLWithPath: $0)) } == [0o700, 0o600, 0o600, 0o600])
        }
    }

    @Test
    func accessControlListsAreRemovedFromTheStore() async throws {
        try await withScratch { url in
            try await insertRecord("Permisos heredados.", into: DictationStore(databaseURL: url))
            let paths = [url.deletingLastPathComponent().path, url.path, url.path + "-wal", url.path + "-shm"]
            let chmod = Process()
            chmod.executableURL = URL(fileURLWithPath: "/bin/chmod")
            chmod.arguments = ["+a", "everyone allow read"] + paths
            try chmod.run()
            chmod.waitUntilExit()
            #expect(paths.allSatisfy(hasAccessControlList))

            _ = try DictationStore(databaseURL: url)
            #expect(!paths.contains(where: hasAccessControlList))
        }
    }

    @Test
    func aSymlinkedStoreDirectoryIsRefusedWithoutTouchingItsTarget() async throws {
        try await withScratch { url in
            let target = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
            let link = target.deletingLastPathComponent().appendingPathComponent("link", isDirectory: true)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

            let linked = link.appendingPathComponent(DictationStore.fileName)
            #expect(throws: DictationStoreError.symbolicLink) { try DictationStore(databaseURL: linked) }
            #expect(throws: DictationStoreError.symbolicLink) { try DictationStore.openForReading(at: linked) }
            #expect(try permissions(of: target) == 0o755)
            #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
        }
    }

    @Test(arguments: ["", "-wal", "-shm", "-journal"])
    func aSymlinkedFileIsRefusedWithoutTouchingItsTarget(suffix: String) async throws {
        try await withScratch { url in
            let directory = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let target = directory.appendingPathComponent("target")
            FileManager.default.createFile(atPath: target.path, contents: nil, attributes: [.posixPermissions: 0o644])
            let link = URL(fileURLWithPath: url.path + suffix)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

            #expect(throws: DictationStoreError.symbolicLink) { try DictationStore(databaseURL: url) }
            #expect(throws: DictationStoreError.symbolicLink) { try DictationStore.openForReading(at: url) }
            #expect(try permissions(of: target) == 0o644)
            #expect(try Data(contentsOf: target).isEmpty)
            let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            #expect(Set(names) == ["target", link.lastPathComponent])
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

    private func hasAccessControlList(_ path: String) -> Bool {
        guard let accessList = acl_get_link_np(path, ACL_TYPE_EXTENDED) else { return false }
        acl_free(UnsafeMutableRawPointer(accessList))
        return true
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
