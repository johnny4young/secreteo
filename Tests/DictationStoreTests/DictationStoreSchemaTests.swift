import Darwin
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
    func existingDirectoryAndWALSidecarsAreTightenedOnOpen() async throws {
        try await withScratch { url in
            let directory = url.deletingLastPathComponent()
            let walURL = URL(fileURLWithPath: url.path + "-wal")
            let shmURL = URL(fileURLWithPath: url.path + "-shm")
            weak var weakStore: DictationStore?
            do {
                let store = try DictationStore(databaseURL: url)
                weakStore = store
                try await insertRecord("Permisos existentes.", into: store)
            }
            #expect(weakStore == nil)

            try setMode(0o755, at: directory)
            try setMode(0o644, at: url)
            try setMode(0o644, at: walURL)
            try setMode(0o644, at: shmURL)

            weak var reopenedWeak: DictationStore?
            do {
                let reopened = try DictationStore(databaseURL: url)
                reopenedWeak = reopened
                #expect(try permissions(of: directory) == 0o700)
                #expect(try permissions(of: url) == 0o600)
                #expect(try permissions(of: walURL) == 0o600)
                #expect(try permissions(of: shmURL) == 0o600)
            }
            #expect(reopenedWeak == nil)

            try setMode(0o1700, at: directory)
            try setMode(0o700, at: walURL)
            try setMode(0o640, at: shmURL)

            _ = try DictationStore(databaseURL: url)
            #expect(try permissions(of: directory) == 0o700)
            #expect(try permissions(of: url) == 0o600)
            #expect(try permissions(of: walURL) == 0o600)
            #expect(try permissions(of: shmURL) == 0o600)
        }
    }

    @Test
    func existingJournalBesideNewerSchemaDatabaseIsTightenedBeforeRefusal() async throws {
        try await withScratch { url in
            weak var weakNewer: DictationStore?
            do {
                let newer = try DictationStore(databaseURL: url, migrator: Self.migrator(addingNext: true))
                weakNewer = newer
                try await insertRecord("Esquema nuevo con journal.", into: newer)
            }
            #expect(weakNewer == nil)

            let journalURL = URL(fileURLWithPath: url.path + "-journal")
            try Data().write(to: journalURL)
            try setMode(0o644, at: journalURL)
            let before = try Data(contentsOf: url)

            #expect(throws: DictationStoreError.newerSchema) { try DictationStore(databaseURL: url) }
            #expect(FileManager.default.fileExists(atPath: journalURL.path))
            #expect(try permissions(of: journalURL) == 0o600)
            #expect(try Data(contentsOf: url) == before)
        }
    }

    @Test
    func symlinkStoreDirectoryIsRefusedWithoutModifyingTarget() async throws {
        try await withScratch { url in
            let root = url.deletingLastPathComponent().deletingLastPathComponent()
            let outsideDir = root.appendingPathComponent("outside-dir", isDirectory: true)
            try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
            try setMode(0o755, at: outsideDir)

            let linkedDir = root.appendingPathComponent("linked-dir", isDirectory: true)
            try FileManager.default.createSymbolicLink(at: linkedDir, withDestinationURL: outsideDir)
            let linkedDB = linkedDir.appendingPathComponent(DictationStore.fileName)
            expectPOSIXError(.ELOOP) { _ = try DictationStore(databaseURL: linkedDB) }
            #expect(try permissions(of: outsideDir) == 0o755)
            #expect(!FileManager.default.fileExists(atPath: outsideDir.appendingPathComponent(DictationStore.fileName).path))

            let missingTarget = root.appendingPathComponent("missing-dir", isDirectory: true)
            let danglingDir = root.appendingPathComponent("dangling-dir", isDirectory: true)
            try FileManager.default.createSymbolicLink(at: danglingDir, withDestinationURL: missingTarget)
            let danglingDB = danglingDir.appendingPathComponent(DictationStore.fileName)
            expectPOSIXError(.ELOOP) { _ = try DictationStore(databaseURL: danglingDB) }
            #expect(!FileManager.default.fileExists(atPath: missingTarget.path))
        }
    }

    @Test(arguments: ["/./", "/././"])
    func symlinkStoreDirectoryWithTrailingDotComponentsIsRefusedWithoutModifyingTarget(dotSuffix: String) async throws {
        try await withScratch { url in
            let root = url.deletingLastPathComponent().deletingLastPathComponent()
            let outsideDir = root.appendingPathComponent("outside-dir", isDirectory: true)
            try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
            try setMode(0o755, at: outsideDir)

            let linkedDir = root.appendingPathComponent("linked-dir", isDirectory: true)
            try FileManager.default.createSymbolicLink(at: linkedDir, withDestinationURL: outsideDir)
            let linkedDB = URL(fileURLWithPath: linkedDir.path + dotSuffix + DictationStore.fileName)
            expectPOSIXError(.ELOOP) { _ = try DictationStore(databaseURL: linkedDB) }
            #expect(try permissions(of: outsideDir) == 0o755)
            #expect(!FileManager.default.fileExists(atPath: outsideDir.appendingPathComponent(DictationStore.fileName).path))
        }
    }

    @Test
    func normalizedPathStripsTrailingSlashesAndDotComponentsWithoutCollapsingParentReferences() {
        #expect(DictationStore.normalizedPath("/") == "/")
        #expect(DictationStore.normalizedPath("/.") == "/")
        #expect(DictationStore.normalizedPath("/./.") == "/")
        #expect(DictationStore.normalizedPath("///") == "/")
        #expect(DictationStore.normalizedPath(".") == ".")
        #expect(DictationStore.normalizedPath("./") == ".")
        #expect(DictationStore.normalizedPath("././") == ".")
        #expect(DictationStore.normalizedPath("/linked/.") == "/linked")
        #expect(DictationStore.normalizedPath("/linked/././") == "/linked")
        #expect(DictationStore.normalizedPath("/linked//././/") == "/linked")
        #expect(DictationStore.normalizedPath("foo/..") == "foo/..")
        #expect(DictationStore.normalizedPath("/a/../linked/.") == "/a/../linked")
        #expect(DictationStore.normalizedPath("foo/bar.") == "foo/bar.")
        #expect(DictationStore.normalizedPath("") == "")
    }

    @Test
    func directoryOwnedByAnotherUserIsRefusedWithoutModifyingModeOrCreatingDatabase() async throws {
        try await withScratch { url in
            let directory = url.deletingLastPathComponent()
            let otherUID = getuid() &+ 1
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

            expectPOSIXError(.EPERM) { _ = try DictationStore(databaseURL: url, expectedOwnerUID: otherUID) }
            #expect(try permissions(of: directory) == 0o700)
            #expect(!FileManager.default.fileExists(atPath: url.path))

            try setMode(0o755, at: directory)
            expectPOSIXError(.EPERM) { _ = try DictationStore(databaseURL: url, expectedOwnerUID: otherUID) }
            #expect(try permissions(of: directory) == 0o755)
            #expect(!FileManager.default.fileExists(atPath: url.path))

            _ = try DictationStore(databaseURL: url, expectedOwnerUID: getuid())
            #expect(try permissions(of: directory) == 0o700)
        }
    }

    @Test
    func filesOwnedByAnotherUserAreRefusedWithoutModifyingMode() async throws {
        try await withScratch { url in
            let directory = url.deletingLastPathComponent()
            let otherUID = getuid() &+ 1
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

            try Data().write(to: url)
            try setMode(0o600, at: url)
            expectPOSIXError(.EPERM) {
                try DictationStore.tightenPrivateFile(
                    atPath: url.path, missingAllowed: false, expectedOwnerUID: otherUID)
            }
            #expect(try permissions(of: url) == 0o600)

            try setMode(0o644, at: url)
            expectPOSIXError(.EPERM) {
                try DictationStore.tightenPrivateFile(
                    atPath: url.path, missingAllowed: false, expectedOwnerUID: otherUID)
            }
            #expect(try permissions(of: url) == 0o644)

            for suffix in ["-wal", "-shm", "-journal"] {
                let sidecar = URL(fileURLWithPath: url.path + suffix)
                try Data().write(to: sidecar)
                try setMode(0o600, at: sidecar)
                expectPOSIXError(.EPERM) {
                    try DictationStore.tightenPrivateFile(
                        atPath: sidecar.path, missingAllowed: true, expectedOwnerUID: otherUID)
                }
                try setMode(0o644, at: sidecar)
                expectPOSIXError(.EPERM) {
                    try DictationStore.tightenPrivateFile(
                        atPath: sidecar.path, missingAllowed: true, expectedOwnerUID: otherUID)
                }
                #expect(try permissions(of: sidecar) == 0o644)
            }
        }
    }

    @Test
    func symlinkDatabaseFileIsRefusedWithoutModifyingTarget() async throws {
        try await withScratch { url in
            let directory = url.deletingLastPathComponent()
            let root = directory.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

            let sentinel = Data("outside-database-target".utf8)
            let outsideFile = root.appendingPathComponent("outside.txt")
            try sentinel.write(to: outsideFile)
            try setMode(0o644, at: outsideFile)

            try FileManager.default.createSymbolicLink(at: url, withDestinationURL: outsideFile)
            expectPOSIXError(.ELOOP) { _ = try DictationStore(databaseURL: url) }
            #expect(try permissions(of: outsideFile) == 0o644)
            #expect(try Data(contentsOf: outsideFile) == sentinel)

            try FileManager.default.removeItem(at: url)
            let missingFile = root.appendingPathComponent("missing.sqlite")
            try FileManager.default.createSymbolicLink(at: url, withDestinationURL: missingFile)
            expectPOSIXError(.ELOOP) { _ = try DictationStore(databaseURL: url) }
            #expect(!FileManager.default.fileExists(atPath: missingFile.path))
        }
    }

    @Test(arguments: ["-wal", "-shm", "-journal"])
    func symlinkSidecarIsRefusedWithoutModifyingTargetOrCreatingDatabase(suffix: String) async throws {
        try await withScratch { url in
            let root = url.deletingLastPathComponent().deletingLastPathComponent()
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let sentinel = Data("outside-sidecar-\(suffix)".utf8)
            let outsideFile = root.appendingPathComponent("outside\(suffix).txt")
            try sentinel.write(to: outsideFile)
            try setMode(0o644, at: outsideFile)

            let emptyExistingDir = root.appendingPathComponent("empty-existing", isDirectory: true)
            try FileManager.default.createDirectory(
                at: emptyExistingDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let emptyExistingDB = emptyExistingDir.appendingPathComponent(DictationStore.fileName)
            let emptyExistingSidecar = URL(fileURLWithPath: emptyExistingDB.path + suffix)
            try FileManager.default.createSymbolicLink(at: emptyExistingSidecar, withDestinationURL: outsideFile)
            expectPOSIXError(.ELOOP) { _ = try DictationStore(databaseURL: emptyExistingDB) }
            #expect(try permissions(of: outsideFile) == 0o644)
            #expect(try Data(contentsOf: outsideFile) == sentinel)
            #expect(!FileManager.default.fileExists(atPath: emptyExistingDB.path))

            let emptyDanglingDir = root.appendingPathComponent("empty-dangling", isDirectory: true)
            try FileManager.default.createDirectory(
                at: emptyDanglingDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let emptyDanglingDB = emptyDanglingDir.appendingPathComponent(DictationStore.fileName)
            let emptyDanglingSidecar = URL(fileURLWithPath: emptyDanglingDB.path + suffix)
            let missingTarget = root.appendingPathComponent("missing\(suffix).txt")
            try FileManager.default.createSymbolicLink(at: emptyDanglingSidecar, withDestinationURL: missingTarget)
            expectPOSIXError(.ELOOP) { _ = try DictationStore(databaseURL: emptyDanglingDB) }
            #expect(!FileManager.default.fileExists(atPath: missingTarget.path))
            #expect(!FileManager.default.fileExists(atPath: emptyDanglingDB.path))

            weak var weakStore: DictationStore?
            do {
                let store = try DictationStore(databaseURL: url)
                weakStore = store
                try await insertRecord("Antes del symlink.", into: store)
            }
            #expect(weakStore == nil)

            let sidecarURL = URL(fileURLWithPath: url.path + suffix)
            try? FileManager.default.removeItem(at: sidecarURL)
            try FileManager.default.createSymbolicLink(at: sidecarURL, withDestinationURL: outsideFile)
            expectPOSIXError(.ELOOP) { _ = try DictationStore(databaseURL: url) }
            #expect(try permissions(of: outsideFile) == 0o644)
            #expect(try Data(contentsOf: outsideFile) == sentinel)
        }
    }

    @Test
    func openingSecondStorePreservesPOSIXLocksOnLiveConnection() async throws {
        try await withScratch { url in
            let first = try DictationStore(databaseURL: url)
            try await insertRecord("Primera nota.", into: first)

            let second = try await first.database.write { database -> DictationStore in
                try database.execute(
                    sql: """
                        INSERT INTO dictationRecord (id, createdAt, durationMs, text, mode, engine, delivery)
                        VALUES (?, ?, 1000, 'En transacción.', 'literal', 'parakeet', 'verified')
                        """,
                    arguments: [UUID().uuidString, Date(timeIntervalSince1970: 1_800_000_000)])

                // Opening a second store while a write transaction is active must not drop WAL shm fcntl locks.
                let opened = try DictationStore(databaseURL: url, busyTimeout: 0)
                #expect(try permissions(of: url.deletingLastPathComponent()) == 0o700)
                #expect(try permissions(of: url) == 0o600)
                #expect(try permissions(of: URL(fileURLWithPath: url.path + "-wal")) == 0o600)
                #expect(try permissions(of: URL(fileURLWithPath: url.path + "-shm")) == 0o600)

                let writeProbe = try runSQLiteCLI(url, sql: "PRAGMA busy_timeout=0; BEGIN IMMEDIATE; ROLLBACK;")
                #expect(writeProbe.status != 0, "external sqlite3 stole WAL write lock: \(writeProbe.stderr)")
                let modeProbe = try runSQLiteCLI(url, sql: "PRAGMA busy_timeout=0; PRAGMA journal_mode=DELETE;")
                #expect(modeProbe.status != 0, "external sqlite3 changed journal mode: \(modeProbe.stderr)")
                return opened
            }

            try await insertRecord("Segunda nota.", into: first)
            #expect(await first.checkpoint())
            let mode = try await first.database.read { try String.fetchOne($0, sql: "PRAGMA journal_mode") }
            #expect(mode?.lowercased() == "wal")
            _ = second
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
        var path = url.path
        while path.count > 1, path.hasSuffix("/") {
            path.removeLast()
        }
        var info = stat()
        guard lstat(path, &info) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return Int(info.st_mode & 0o7777)
    }

    private func setMode(_ mode: mode_t, at url: URL) throws {
        guard chmod(url.path, mode) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private func expectPOSIXError(_ expected: POSIXErrorCode, _ body: () throws -> Void) {
        do {
            try body()
            Issue.record("Expected POSIXError(.\(expected)), but operation succeeded")
        } catch let error as POSIXError {
            #expect(error.code == expected)
        } catch {
            Issue.record("Expected POSIXError(.\(expected)), got \(error)")
        }
    }

    private func runSQLiteCLI(_ url: URL, sql: String) throws -> (status: Int32, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [url.path, sql]
        let stderrPipe = Pipe()
        process.standardOutput = Pipe()
        process.standardError = stderrPipe
        try process.run()
        process.waitUntilExit()
        let stderr = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return (process.terminationStatus, stderr)
    }

    private func withScratch(_ body: (URL) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("dictation-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await body(root.appendingPathComponent("private", isDirectory: true).appendingPathComponent("Dictations.sqlite"))
    }
}
