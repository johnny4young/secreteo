import Darwin
import DictationKit
import Foundation
import Synchronization
import Testing
@testable import DictationSession

@MainActor
@Suite(.serialized, .exclusiveArgumentDomain)
struct DictationSharedDictionarySyncTests {
    private func makeScratchDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shared-dict-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func makeEnvironment(root: URL, now: @escaping @Sendable () -> Date) -> DictationFeatureEnvironment {
        var env = DictationFeatureEnvironment.disposable(permissionsAreMissing: false)
        env.sharedDictionaryRoot = root
        env.sharedDictionaryIsSandboxed = false
        env.now = now
        return env
    }

    private func mode(of path: String) throws -> mode_t {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return info.st_mode & 0o777
    }

    @Test
    func storeEnforcesPermissionsRejectsSymlinksFIFOsOversizeCorruptNewerVersionAndSandbox() throws {
        let parent = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: parent) }

        // Sandbox guard does zero filesystem work.
        let sandboxRoot = parent.appendingPathComponent("sandbox-store", isDirectory: true)
        let sandboxed = DictationSharedDictionaryStore(root: sandboxRoot, isSandboxed: true)
        #expect(sandboxed.update { $0 } == .failure(.sandboxed))
        #expect(!FileManager.default.fileExists(atPath: sandboxRoot.path))

        // Creates 0700 folder and 0600 files; repairs overly broad permissions.
        let root = parent.appendingPathComponent("real-store", isDirectory: true)
        let store = DictationSharedDictionaryStore(root: root, isSandboxed: false)
        let t1 = Date(timeIntervalSince1970: 1_777_000_000)
        let seeded = DictationSharedDictionary(vocabulary: [.init(term: "Secreteo", updatedAt: t1)])
        guard case .success = store.update({ _ in seeded }) else {
            Issue.record("Expected initial store write to succeed")
            return
        }
        #expect(try mode(of: root.path) == 0o700)
        #expect(try mode(of: store.stateFile.path) == 0o600)
        #expect(try mode(of: store.lockFile.path) == 0o600)

        chmod(root.path, 0o755)
        chmod(store.stateFile.path, 0o644)
        guard case .success(let repaired) = store.read() else {
            Issue.record("Expected store read after chmod to succeed")
            return
        }
        #expect(repaired.vocabulary.map(\.term) == ["Secreteo"])
        #expect(try mode(of: root.path) == 0o700)
        #expect(try mode(of: store.stateFile.path) == 0o600)

        // Newer version fails closed without rewriting file.
        let v2 = Data(#"{"version":2,"future":[]}"#.utf8)
        try v2.write(to: store.stateFile)
        #expect(store.update { _ in seeded } == .failure(.newerVersion(2)))
        #expect(try Data(contentsOf: store.stateFile) == v2)

        // Corrupt JSON fails closed without rewriting file.
        let corrupt = Data("{not-json".utf8)
        try corrupt.write(to: store.stateFile)
        #expect(store.update { _ in seeded } == .failure(.corruptFile))
        #expect(try Data(contentsOf: store.stateFile) == corrupt)

        // Empty file fails closed.
        try Data().write(to: store.stateFile)
        #expect(store.read() == .failure(.corruptFile))

        // Oversized file fails closed.
        let smallStore = DictationSharedDictionaryStore(root: root, isSandboxed: false, maximumBytes: 64)
        try Data(repeating: 0x20, count: 128).write(to: store.stateFile)
        #expect(smallStore.read() == .failure(.corruptFile))

        // Symlinked root fails closed.
        let linkRoot = parent.appendingPathComponent("link-store", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: linkRoot, withDestinationURL: root)
        let linkStore = DictationSharedDictionaryStore(root: linkRoot, isSandboxed: false)
        #expect(linkStore.read() == .failure(.corruptFile))

        // Symlinked state file fails closed.
        let realTarget = parent.appendingPathComponent("outside.json")
        try seeded.encode().write(to: realTarget)
        try FileManager.default.removeItem(at: store.stateFile)
        try FileManager.default.createSymbolicLink(at: store.stateFile, withDestinationURL: realTarget)
        #expect(store.read() == .failure(.corruptFile))

        // FIFO state file fails closed without blocking.
        try FileManager.default.removeItem(at: store.stateFile)
        #expect(mkfifo(store.stateFile.path, 0o600) == 0)
        #expect(store.read() == .failure(.corruptFile))
    }

    @Test
    func storeSerializesConcurrentWritersWithoutLosingEntries() async throws {
        let root = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DictationSharedDictionaryStore(root: root, isSandboxed: false, lockTimeoutSeconds: 5)
        let base = Date(timeIntervalSince1970: 1_777_000_000)

        await withTaskGroup(of: Bool.self) { group in
            for idx in 0..<25 {
                let termA = "Alpha\(idx)"
                let termB = "Beta\(idx)"
                let tsA = base.addingTimeInterval(Double(idx))
                let tsB = base.addingTimeInterval(Double(idx) + 0.5)
                group.addTask {
                    let result = store.update { current in
                        current.merging(with: DictationSharedDictionary(vocabulary: [.init(term: termA, updatedAt: tsA)]))
                    }
                    if case .success = result { return true }
                    return false
                }
                group.addTask {
                    let result = store.update { current in
                        current.merging(with: DictationSharedDictionary(vocabulary: [.init(term: termB, updatedAt: tsB)]))
                    }
                    if case .success = result { return true }
                    return false
                }
            }
            for await ok in group {
                #expect(ok)
            }
        }

        guard case .success(let final) = store.read() else {
            Issue.record("Expected readable merged file after concurrent writes")
            return
        }
        #expect(final.vocabulary.count == 50)
    }

    @Test
    func disabledSharingPerformsZeroIOAcrossEditsImportsAndLearn() async throws {
        let suite = ScratchDefaults("SharedDictDisabled")
        defer { suite.remove() }
        let root = try makeScratchDirectory().appendingPathComponent("never-created", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let now = Date(timeIntervalSince1970: 1_777_000_000)
        let feature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: ["-use-temp-store"],
            defaults: suite.defaults,
            environment: makeEnvironment(root: root, now: { now }))

        feature.start()
        feature.applicationDidBecomeActive()
        feature.store([
            DictationController.vocabularyKey: "Kubernetes, FastAPI",
            DictationController.replacementsKey: DictationTextRules.encode([
                DictationReplacement(trigger: "fase api", replacement: "FastAPI")
            ])
        ])
        feature.localDictionaryDidLearn()
        await feature.syncSharedDictionaryNow()

        #expect(!feature.isSharedDictionaryEnabled)
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test
    func twoPeersSyncAddsEditsAndDeletesAndFreeCapSlots() async throws {
        let suite = ScratchDefaults("SharedDictTwoPeers")
        defer { suite.remove() }
        let root = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = Mutex(Date(timeIntervalSince1970: 1_777_000_000))
        let peerStore = DictationSharedDictionaryStore(root: root, isSandboxed: false)

        let feature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: ["-use-temp-store"],
            defaults: suite.defaults,
            environment: makeEnvironment(root: root, now: { clock.withLock { $0 } }))

        feature.store([
            DictationController.vocabularyKey: "alpha, keepme",
            DictationController.replacementsKey: DictationTextRules.encode([
                DictationReplacement(trigger: "old trig", replacement: "OldVal")
            ])
        ])
        // Consent toggle opens sheet without turning on preference or writing to disk.
        feature.sharedDictionaryBinding.wrappedValue = true
        #expect(feature.showsSharedDictionaryConsent)
        #expect(!feature.isSharedDictionaryEnabled)
        #expect(!FileManager.default.fileExists(atPath: peerStore.stateFile.path))

        feature.confirmEnableSharedDictionary()
        await feature.syncSharedDictionaryNow()
        #expect(feature.isSharedDictionaryEnabled)
        #expect(!feature.showsSharedDictionaryConsent)

        // Peer edits casing, adds a term, deletes keepme, and updates replacement text.
        let t2 = clock.withLock {
            $0 = $0.addingTimeInterval(10)
            return $0
        }
        let peerEdit = DictationSharedDictionary(
            vocabulary: [
                .init(term: "Alpha", updatedAt: t2),
                .init(term: "keepme", updatedAt: t2.addingTimeInterval(-5), deletedAt: t2),
                .init(term: "FromPeer", updatedAt: t2)
            ],
            replacements: [
                .init(trigger: "old trig", replacement: "NewVal", updatedAt: t2),
                .init(trigger: "peer trig", replacement: "PeerVal", updatedAt: t2)
            ])
        guard case .success = peerStore.update({ $0.merging(with: peerEdit) }) else {
            Issue.record("Peer update failed")
            return
        }

        await feature.syncSharedDictionaryNow()
        #expect(feature.customVocabularyTerms == ["Alpha", "FromPeer"])
        #expect(feature.storedReplacements == [
            DictationReplacement(trigger: "old trig", replacement: "NewVal"),
            DictationReplacement(trigger: "peer trig", replacement: "PeerVal")
        ])

        // Local delete publishes tombstone to peer.
        clock.withLock { $0 = $0.addingTimeInterval(10) }
        feature.store([DictationController.vocabularyKey: "Alpha"])
        await feature.syncSharedDictionaryNow()
        guard case .success(let afterDelete) = peerStore.read() else {
            Issue.record("Read after local delete failed")
            return
        }
        let fromPeer = try #require(afterDelete.vocabulary.first { $0.key == "frompeer" })
        #expect(fromPeer.isTombstone)
    }

    @Test
    func remoteTermsBeyondCapAreNeverTombstonedBySecreteo() async throws {
        let suite = ScratchDefaults("SharedDictCapOverflow")
        defer { suite.remove() }
        let root = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let base = Date(timeIntervalSince1970: 1_777_000_000)
        let peerStore = DictationSharedDictionaryStore(root: root, isSandboxed: false)

        let peerVocab = (1...120).map {
            DictationSharedDictionary.VocabularyEntry(term: String(format: "Term%03d", $0), updatedAt: base)
        }
        guard case .success = peerStore.update({ _ in DictationSharedDictionary(vocabulary: peerVocab) }) else {
            Issue.record("Failed to seed 120 peer terms")
            return
        }

        let feature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: ["-use-temp-store"],
            defaults: suite.defaults,
            environment: makeEnvironment(root: root, now: { base.addingTimeInterval(5) }))

        feature.confirmEnableSharedDictionary()
        await feature.syncSharedDictionaryNow()
        #expect(feature.customVocabularyTerms.count == DictationDictionaryBackup.maximumVocabularyTerms)

        // Second sync must NOT tombstone the 20 overflow terms that didn't fit locally.
        await feature.syncSharedDictionaryNow()
        guard case .success(let afterSecond) = peerStore.read() else {
            Issue.record("Failed to read shared file after second sync")
            return
        }
        #expect(afterSecond.vocabulary.count == 120)
        #expect(afterSecond.vocabulary.allSatisfy { !$0.isTombstone })
    }

    @Test
    func unreadableReplacementsFreezeReplacementChannelWhileVocabularySyncs() async throws {
        let suite = ScratchDefaults("SharedDictUnreadableRules")
        defer { suite.remove() }
        let root = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let base = Date(timeIntervalSince1970: 1_777_000_000)
        let peerStore = DictationSharedDictionaryStore(root: root, isSandboxed: false)

        let peerDoc = DictationSharedDictionary(
            vocabulary: [.init(term: "PeerTerm", updatedAt: base)],
            replacements: [.init(trigger: "keep rule", replacement: "KeepValue", updatedAt: base)])
        guard case .success = peerStore.update({ _ in peerDoc }) else {
            Issue.record("Failed to seed peer doc")
            return
        }

        let unreadable = #"[{"trigger":"broken""#
        suite.defaults.set(unreadable, forKey: DictationController.replacementsKey)
        suite.defaults.set("LocalTerm", forKey: DictationController.vocabularyKey)

        let feature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: ["-use-temp-store"],
            defaults: suite.defaults,
            environment: makeEnvironment(root: root, now: { base.addingTimeInterval(5) }))
        feature.confirmEnableSharedDictionary()
        await feature.syncSharedDictionaryNow()

        #expect(feature.sharedDictionaryStatus == .replacementsUnreadable)
        #expect(suite.defaults.string(forKey: DictationController.replacementsKey) == unreadable)
        #expect(feature.customVocabularyTerms == ["LocalTerm", "PeerTerm"])

        guard case .success(let updated) = peerStore.read() else {
            Issue.record("Failed to read updated shared doc")
            return
        }
        #expect(updated.replacements.count == 1)
        #expect(updated.replacements.first?.isTombstone == false)
    }

    @Test
    func disableClearsBaselineSoOfflineDeletionDoesNotTombstoneOnReenable() async throws {
        let suite = ScratchDefaults("SharedDictDisableBaseline")
        defer { suite.remove() }
        let root = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = Mutex(Date(timeIntervalSince1970: 1_777_000_000))
        let peerStore = DictationSharedDictionaryStore(root: root, isSandboxed: false)

        let feature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: ["-use-temp-store"],
            defaults: suite.defaults,
            environment: makeEnvironment(root: root, now: { clock.withLock { $0 } }))
        feature.store([DictationController.vocabularyKey: "Alpha, Beta"])
        feature.confirmEnableSharedDictionary()
        await feature.syncSharedDictionaryNow()

        feature.disableSharedDictionary()
        #expect(feature.sharedDictionaryStatus == .idle)
        #expect(suite.defaults.string(forKey: DictationFeature.sharedDictionaryBaselineKey) == nil)

        // Delete Beta while sharing is off, then re-enable.
        clock.withLock { $0 = $0.addingTimeInterval(10) }
        feature.store([DictationController.vocabularyKey: "Alpha"])
        feature.confirmEnableSharedDictionary()
        await feature.syncSharedDictionaryNow()

        guard case .success(let doc) = peerStore.read() else {
            Issue.record("Expected readable shared file")
            return
        }
        let beta = try #require(doc.vocabulary.first { $0.key == "beta" })
        #expect(!beta.isTombstone)
        #expect(feature.customVocabularyTerms == ["Alpha", "Beta"])
    }

    @Test
    func concurrentLocalEditDuringInFlightSyncIsNeverOverwrittenAndGetsPublished() async throws {
        let suite = ScratchDefaults("SharedDictEpochGuard")
        defer { suite.remove() }
        let root = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = Mutex(Date(timeIntervalSince1970: 1_777_000_000))
        let feature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: ["-use-temp-store"],
            defaults: suite.defaults,
            environment: makeEnvironment(root: root, now: { clock.withLock { $0 } }))

        feature.store([DictationController.vocabularyKey: "Alpha"])
        feature.confirmEnableSharedDictionary()
        await feature.syncSharedDictionaryNow()

        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let pauseOnce = Mutex(true)
        feature.sharedDictionaryStore = DictationSharedDictionaryStore(
            root: root,
            isSandboxed: false,
            beforeUnlock: {
                let shouldPause = pauseOnce.withLock { flag in
                    let current = flag
                    flag = false
                    return current
                }
                if shouldPause {
                    entered.signal()
                    _ = release.wait(timeout: .now() + 5)
                }
            })

        clock.withLock { $0 = $0.addingTimeInterval(5) }
        let syncTask = Task { await feature.syncSharedDictionaryNow() }
        // Wait off the main actor so the background lock hook can run without blocking MainActor.
        let didEnter = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: entered.wait(timeout: .now() + 5) == .success)
            }
        }
        #expect(didEnter)

        // User adds Beta while sync #1 is still in flight.
        feature.store([DictationController.vocabularyKey: "Alpha, Beta"])
        #expect(feature.pendingWrites.hasPending)
        release.signal()
        await syncTask.value

        #expect(!feature.pendingWrites.hasPending)
        #expect(feature.customVocabularyTerms == ["Alpha", "Beta"])
        guard case .success(let final) = DictationSharedDictionaryStore(root: root, isSandboxed: false).read() else {
            Issue.record("Expected readable shared file")
            return
        }
        #expect(Set(final.vocabulary.filter { !$0.isTombstone }.map(\.term)) == ["Alpha", "Beta"])
    }

    @Test
    func learnCorrectionCallbackTriggersSharedDictionaryPublish() async throws {
        let suite = ScratchDefaults("SharedDictLearnCorrection")
        defer { suite.remove() }
        let root = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let base = Date(timeIntervalSince1970: 1_777_000_000)
        let feature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: ["-use-temp-store"],
            defaults: suite.defaults,
            environment: makeEnvironment(root: root, now: { base }))

        feature.confirmEnableSharedDictionary()
        await feature.syncSharedDictionaryNow()

        feature.controller.learnableCorrection = DictationLearnableCorrection(
            rule: DictationReplacement(trigger: "fase api", replacement: "FastAPI"),
            defaults: suite.defaults,
            temporary: true,
            wait: { _ in })
        feature.controller.learnCorrection()
        await feature.syncSharedDictionaryNow()

        guard case .success(let doc) = DictationSharedDictionaryStore(root: root, isSandboxed: false).read() else {
            Issue.record("Expected readable shared doc after learnCorrection")
            return
        }
        #expect(doc.replacements.contains {
            !$0.isTombstone && $0.trigger == "fase api" && $0.replacement == "FastAPI"
        })
    }
}
