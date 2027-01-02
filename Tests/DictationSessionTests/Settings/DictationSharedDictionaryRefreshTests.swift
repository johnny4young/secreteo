import Darwin
import DictationKit
import Foundation
import Synchronization
import Testing
@testable import DictationSession

/// Peer changes reach a user who only dictates, so nothing activates Secreteo or opens its settings.
@MainActor
@Suite(.serialized, .exclusiveArgumentDomain, .timeLimit(.minutes(1)))
struct DictationSharedDictionaryRefreshTests {
    nonisolated private static let base = Date(timeIntervalSince1970: 1_777_000_000)

    @MainActor
    private final class Setup {
        let suite = ScratchDefaults("SharedDictRefresh")
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shared-dict-refresh-\(UUID().uuidString)", isDirectory: true)
        let feature: DictationFeature
        /// How many times a sync took the file's lock.
        nonisolated let syncs = Mutex(0)

        init() throws {
            var environment = DictationFeatureEnvironment.disposable(permissionsAreMissing: false)
            environment.sharedDictionaryRoot = root
            environment.sharedDictionaryIsSandboxed = false
            environment.now = { base.addingTimeInterval(5) }
            suite.defaults.set(true, forKey: DictationController.defaultsKey)
            feature = try DictationFeature(
                usesTemporaryStore: true, arguments: ["-use-temp-store", "-seed-dictation"],
                defaults: suite.defaults, environment: environment)
            feature.sharedDictionary.store = DictationSharedDictionaryStore(
                root: root, isSandboxed: false, lockTimeoutSeconds: 0.05,
                beforeUnlock: { [weak self] in self?.syncs.withLock { $0 += 1 } })
            feature.start()
        }

        var peer: DictationSharedDictionaryStore { DictationSharedDictionaryStore(root: root, isSandboxed: false) }
        var syncCount: Int { syncs.withLock { $0 } }

        func enable() async {
            feature.confirmEnableSharedDictionary()
            await feature.scheduleSharedDictionarySync()?.value
        }

        func peerAdds(_ term: String) throws {
            let entry = DictationSharedDictionary.VocabularyEntry(term: term, updatedAt: base)
            _ = try peer.update { $0.merging(with: DictationSharedDictionary(vocabulary: [entry])) }.get()
        }

        func remove() {
            feature.controller.cancel()
            feature.disableSharedDictionary()
            suite.remove()
            try? FileManager.default.removeItem(at: root)
        }
    }

    @Test
    func startingADictationPicksUpAPeerChange() async throws {
        let setup = try Setup()
        defer { setup.remove() }
        await setup.enable()
        try setup.peerAdds("Kubernetes")

        setup.feature.toggleDictation()

        #expect(setup.feature.isActive, "The session starts without waiting for the file")
        #expect(setup.feature.customVocabularyTerms.isEmpty)
        #expect(await TestPolling.until { setup.feature.customVocabularyTerms == ["Kubernetes"] })
    }

    @Test
    func anUnchangedFileIsNotSyncedAgain() async throws {
        let setup = try Setup()
        defer { setup.remove() }
        await setup.enable()
        setup.feature.store([DictationController.vocabularyKey: "Secreteo"])
        await setup.feature.scheduleSharedDictionarySync()?.value
        let count = setup.syncCount

        await setup.feature.syncSharedDictionaryIfChanged()?.value
        #expect(setup.syncCount == count, "Its own write is not a peer change")

        try setup.peerAdds("Kubernetes")
        await setup.feature.syncSharedDictionaryIfChanged()?.value
        #expect(setup.syncCount == count + 1)
        #expect(Set(setup.feature.customVocabularyTerms) == ["Secreteo", "Kubernetes"])
        await setup.feature.syncSharedDictionaryIfChanged()?.value
        #expect(setup.syncCount == count + 1)
    }

    @Test
    func aDamagedFileIsReadOnceUntilItChanges() async throws {
        let setup = try Setup()
        defer { setup.remove() }
        await setup.enable()
        try setup.peerAdds("Kubernetes")
        try Data("{".utf8).write(to: setup.peer.stateFile, options: .atomic)
        await setup.feature.syncSharedDictionaryIfChanged()?.value
        #expect(setup.feature.sharedDictionary.status == .unavailable(.corruptFile))
        let count = setup.syncCount

        await setup.feature.syncSharedDictionaryIfChanged()?.value
        #expect(setup.syncCount == count)
    }

    @Test
    func aBusyLockLeavesTheChangeForTheNextDictation() async throws {
        let setup = try Setup()
        defer { setup.remove() }
        await setup.enable()
        setup.feature.sharedDictionary.retryDelay = .seconds(60)
        try setup.peerAdds("Kubernetes")
        let lock = open(setup.peer.lockFile.path, O_RDWR | O_CLOEXEC)
        try #require(lock >= 0 && flock(lock, LOCK_EX | LOCK_NB) == 0)

        await setup.feature.syncSharedDictionaryIfChanged()?.value
        #expect(setup.feature.sharedDictionary.status == .unavailable(.lockBusy))
        close(lock)

        await setup.feature.syncSharedDictionaryIfChanged()?.value
        #expect(setup.feature.customVocabularyTerms == ["Kubernetes"])
    }

    @Test
    func nothingIsReadWhileSharingIsOff() async throws {
        let setup = try Setup()
        defer { setup.remove() }
        #expect(setup.feature.syncSharedDictionaryIfChanged() == nil)
        setup.feature.toggleDictation()
        #expect(setup.feature.isActive)
        #expect(!FileManager.default.fileExists(atPath: setup.root.path))

        await setup.enable()
        try setup.peerAdds("Kubernetes")
        let check = setup.feature.syncSharedDictionaryIfChanged()
        setup.feature.disableSharedDictionary()
        await check?.value
        #expect(setup.feature.customVocabularyTerms.isEmpty)
    }

    @Test
    func aSpokenRewriteInstructionAlsoChecksTheFile() {
        let harness = DictationControllerHarness(text: "Hola")
        var base = harness.dependencies
        var admitted = 0
        base.sessionAdmitted = { admitted += 1 }
        SelectionRewriteController().instructionDependencies(base).sessionAdmitted()
        #expect(admitted == 1)
    }
}
