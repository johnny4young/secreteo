import DictationKit
import Foundation
import Testing
@testable import DictationSession

@MainActor
@Suite(.serialized, .exclusiveArgumentDomain)
struct DictationSharedDictionaryResetTests {
    private let damaged = Data("{not-json".utf8)
    private let document = DictationSharedDictionary(
        vocabulary: [.init(term: "Alpha", updatedAt: Date(timeIntervalSince1970: 1_777_000_000))])

    private func withStore(
        retention: TimeInterval = 86_400, _ body: (DictationSharedDictionaryStore) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shared-dict-reset-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DictationSharedDictionaryStore(
            root: root, isSandboxed: false, lockTimeoutSeconds: 0.05, damagedFileRetention: retention)
        _ = try store.update { _ in document }.get()
        try await body(store)
    }

    private func exists(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    @Test
    func onlyADamagedFileIsSetAside() async throws {
        try await withStore { store in
            let valid = try Data(contentsOf: store.stateFile)
            #expect(store.setDamagedFileAside() == nil)
            #expect(try Data(contentsOf: store.stateFile) == valid, "A file repaired meanwhile stays")

            let newer = Data(#"{"version":2}"#.utf8)
            try newer.write(to: store.stateFile)
            #expect(store.setDamagedFileAside() == .newerVersion(2))
            #expect(try Data(contentsOf: store.stateFile) == newer)

            try damaged.write(to: store.stateFile)
            #expect(store.setDamagedFileAside(isActive: { false }) == .cancelled)
            let holder = open(store.lockFile.path, O_RDWR | O_CLOEXEC)
            try #require(holder >= 0 && flock(holder, LOCK_EX | LOCK_NB) == 0)
            #expect(store.setDamagedFileAside() == .lockBusy)
            close(holder)
            #expect(try Data(contentsOf: store.stateFile) == damaged)
            #expect(!exists(store.damagedFile))

            #expect(store.setDamagedFileAside() == nil)
            #expect(!exists(store.stateFile))
            #expect(try Data(contentsOf: store.damagedFile) == damaged)
            let mode = try FileManager.default.attributesOfItem(atPath: store.damagedFile.path)[.posixPermissions]
            #expect(mode as? Int == 0o600)
        }
    }

    @Test
    func aLinkIsMovedWithoutTouchingItsTarget() async throws {
        try await withStore { store in
            let target = store.root.appendingPathComponent("target.json")
            try damaged.write(to: target)
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: target.path)
            try FileManager.default.removeItem(at: store.stateFile)
            try FileManager.default.createSymbolicLink(at: store.stateFile, withDestinationURL: target)
            #expect(store.setDamagedFileAside() == nil)
            #expect(!exists(store.stateFile))
            #expect(try Data(contentsOf: target) == damaged)
            #expect(try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int == 0o644)
        }
    }

    @Test(arguments: [(86_400, true), (-10, false)] as [(TimeInterval, Bool)])
    func theDamagedFileIsRemovedOnceItExpires(retention: TimeInterval, isKept: Bool) async throws {
        try await withStore(retention: retention) { store in
            try damaged.write(to: store.stateFile)
            #expect(store.setDamagedFileAside() == nil)
            #expect(exists(store.damagedFile))
            _ = try store.update { _ in document }.get()
            #expect(exists(store.damagedFile) == isKept)
        }
    }

    @Test
    func resettingPublishesTheLocalListsAndResumesSync() async throws {
        try await withStore { store in
            let suite = ScratchDefaults("SharedDictReset")
            defer { suite.remove() }
            var environment = DictationFeatureEnvironment.disposable(permissionsAreMissing: false)
            environment.sharedDictionaryRoot = store.root
            environment.sharedDictionaryIsSandboxed = false
            let feature = try DictationFeature(
                usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: suite.defaults,
                environment: environment)
            let rule = DictationReplacement(trigger: "fase api", replacement: "FastAPI")
            feature.store([
                DictationController.vocabularyKey: "Alpha, Beta",
                DictationController.replacementsKey: DictationTextRules.encode([rule])
            ])
            feature.confirmEnableSharedDictionary()
            await feature.scheduleSharedDictionarySync()?.value
            #expect(!feature.canResetSharedDictionary)

            try damaged.write(to: store.stateFile)
            await feature.scheduleSharedDictionarySync()?.value
            #expect(feature.canResetSharedDictionary)
            await feature.resetSharedDictionary()

            #expect(feature.sharedDictionary.status == .synced)
            #expect(!feature.canResetSharedDictionary)
            #expect(feature.customVocabularyTerms == ["Alpha", "Beta"])
            #expect(feature.storedReplacements == [rule])
            let shared = try store.update { $0 }.get()
            #expect(shared.vocabulary.map(\.term) == ["Alpha", "Beta"])
            #expect(shared.replacements.map(\.replacement) == ["FastAPI"])
            #expect(exists(store.damagedFile))

            // A damaged lock is not something a reset can fix, so it says the file cannot be used.
            try damaged.write(to: store.stateFile)
            await feature.scheduleSharedDictionarySync()?.value
            try FileManager.default.removeItem(at: store.lockFile)
            try FileManager.default.createSymbolicLink(at: store.lockFile, withDestinationURL: store.stateFile)
            await feature.resetSharedDictionary()
            #expect(feature.sharedDictionary.status == .unavailable(.ioError))
            #expect(try Data(contentsOf: store.stateFile) == damaged)
        }
    }
}
