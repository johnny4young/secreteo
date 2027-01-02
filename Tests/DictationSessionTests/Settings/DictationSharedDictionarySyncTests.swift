import Darwin
import DictationKit
import Foundation
import MicCapture
import Synchronization
import Testing
@testable import DictationSession

extension DictationSharedDictionaryStore {
    fileprivate func read() -> Result<DictationSharedDictionary, SharedDictionaryUnavailableReason> {
        update { $0 }
    }
}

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

    /// Holds the store's lock as another process would, until the descriptor is closed.
    private func holdLock(of store: DictationSharedDictionaryStore) throws -> Int32 {
        let descriptor = open(store.lockFile.path, O_RDWR | O_CLOEXEC)
        try #require(descriptor >= 0 && flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        return descriptor
    }

    /// Runs one sync and calls `edit` after it wrote the shared file, before its result reaches the feature.
    private func sync(_ feature: DictationFeature, root: URL, duringFlight edit: () -> Void) async throws {
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let pauses = Mutex(true)
        feature.sharedDictionary.store = DictationSharedDictionaryStore(
            root: root,
            isSandboxed: false,
            beforeUnlock: {
                let shouldPause = pauses.withLock { flag in
                    defer { flag = false }
                    return flag
                }
                guard shouldPause else { return }
                entered.signal()
                _ = release.wait(timeout: .now() + 5)
            })
        let syncTask = Task { await feature.scheduleSharedDictionarySync()?.value }
        // Wait off the main actor so the background lock hook can run without blocking MainActor.
        let didEnter = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: entered.wait(timeout: .now() + 5) == .success)
            }
        }
        edit()
        release.signal()
        await syncTask.value
        try #require(didEnter)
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
        feature.localDictionaryDidChange()
        await feature.scheduleSharedDictionarySync()?.value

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
        #expect(feature.sharedDictionary.showsConsent)
        #expect(!feature.isSharedDictionaryEnabled)
        #expect(!FileManager.default.fileExists(atPath: peerStore.stateFile.path))

        feature.confirmEnableSharedDictionary()
        await feature.scheduleSharedDictionarySync()?.value
        #expect(feature.isSharedDictionaryEnabled)
        #expect(!feature.sharedDictionary.showsConsent)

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

        await feature.scheduleSharedDictionarySync()?.value
        #expect(feature.customVocabularyTerms == ["Alpha", "FromPeer"])
        #expect(feature.storedReplacements == [
            DictationReplacement(trigger: "old trig", replacement: "NewVal"),
            DictationReplacement(trigger: "peer trig", replacement: "PeerVal")
        ])

        // Local delete publishes tombstone to peer.
        clock.withLock { $0 = $0.addingTimeInterval(10) }
        feature.store([DictationController.vocabularyKey: "Alpha"])
        await feature.scheduleSharedDictionarySync()?.value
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
        await feature.scheduleSharedDictionarySync()?.value
        #expect(feature.customVocabularyTerms.count == DictationDictionaryBackup.maximumVocabularyTerms)

        // Second sync must NOT tombstone the 20 overflow terms that didn't fit locally.
        await feature.scheduleSharedDictionarySync()?.value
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
        await feature.scheduleSharedDictionarySync()?.value

        #expect(feature.sharedDictionary.status == .replacementsUnreadable)
        #expect(suite.defaults.string(forKey: DictationController.replacementsKey) == unreadable)
        #expect(feature.customVocabularyTerms == ["LocalTerm", "PeerTerm"])

        guard case .success(let updated) = peerStore.read() else {
            Issue.record("Failed to read updated shared doc")
            return
        }
        #expect(updated.replacements.count == 1)
        #expect(updated.replacements.first?.isTombstone == false)

        try Data("{".utf8).write(to: peerStore.stateFile)
        await feature.scheduleSharedDictionarySync()?.value
        #expect(feature.sharedDictionary.status == .unavailable(.corruptFile))
    }

    @Test
    func reenablingKeepsNewerPeerChangesAndPublishesNoOfflineDeletion() async throws {
        let suite = ScratchDefaults("SharedDictPausedBaseline")
        defer { suite.remove() }
        let root = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let base = Date(timeIntervalSince1970: 1_777_000_000)
        let clock = Mutex(base)
        let peerStore = DictationSharedDictionaryStore(root: root, isSandboxed: false)
        let feature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: ["-use-temp-store"],
            defaults: suite.defaults,
            environment: makeEnvironment(root: root, now: { clock.withLock { $0 } }))
        func rules(_ pairs: KeyValuePairs<String, String>) -> String {
            DictationTextRules.encode(pairs.map { DictationReplacement(trigger: $0.key, replacement: $0.value) })
        }
        feature.store([
            DictationController.vocabularyKey: "alpha, gone, Beta, later",
            DictationController.replacementsKey: rules(["k8s": "K8s", "gone rule": "Gone", "offline": "Offline"])
        ])
        feature.confirmEnableSharedDictionary()
        await feature.scheduleSharedDictionarySync()?.value
        feature.disableSharedDictionary()
        #expect(feature.sharedDictionary.status == .idle)

        let peerTime = base.addingTimeInterval(100)
        let peer = DictationSharedDictionary(
            vocabulary: [
                .init(term: "ALPHA", updatedAt: peerTime),
                .init(term: "gone", updatedAt: base, deletedAt: peerTime),
                .init(term: "LATER", updatedAt: peerTime)
            ],
            replacements: [
                .init(trigger: "k8s", replacement: "Kubernetes", updatedAt: peerTime),
                .init(trigger: "gone rule", replacement: "", updatedAt: base, deletedAt: peerTime)
            ])
        _ = try peerStore.update { $0.merging(with: peer) }.get()
        let whileOff = try Data(contentsOf: peerStore.stateFile)

        // Deletes Beta and the offline rule, and edits "later" after the peer did.
        clock.withLock { $0 = base.addingTimeInterval(150) }
        feature.store([
            DictationController.vocabularyKey: "alpha, gone, Later",
            DictationController.replacementsKey: rules(["k8s": "K8s", "gone rule": "Gone"])
        ])
        await feature.scheduleSharedDictionarySync()?.value
        #expect(try Data(contentsOf: peerStore.stateFile) == whileOff)

        clock.withLock { $0 = base.addingTimeInterval(200) }
        feature.confirmEnableSharedDictionary()
        await feature.scheduleSharedDictionarySync()?.value

        #expect(feature.customVocabularyTerms == ["ALPHA", "Later", "Beta"])
        #expect(feature.storedReplacements == [
            DictationReplacement(trigger: "k8s", replacement: "Kubernetes"),
            DictationReplacement(trigger: "offline", replacement: "Offline")
        ])
        let final = try peerStore.read().get()
        #expect(final.vocabulary.filter(\.isTombstone).map(\.key) == ["gone"])
        #expect(final.replacements.filter(\.isTombstone).map(\.key) == ["gone rule"])
        #expect(final.vocabulary.filter { !$0.isTombstone }.map(\.term) == ["ALPHA", "Beta", "Later"])
        #expect(final.replacements.first { $0.key == "k8s" }?.replacement == "Kubernetes")

        // Sharing is active again, so a deletion is published.
        feature.store([DictationController.vocabularyKey: "ALPHA, Later"])
        await feature.scheduleSharedDictionarySync()?.value
        #expect(try peerStore.read().get().vocabulary.first { $0.key == "beta" }?.isTombstone == true)
    }

    @Test(arguments: [false, true])
    func firstEnableTakesSharedTextAndKeepsTermsThePeerOnceDeleted(editsDuringFlight: Bool) async throws {
        let suite = ScratchDefaults("SharedDictFirstEnable")
        defer { suite.remove() }
        let root = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let base = Date(timeIntervalSince1970: 1_777_000_000)
        let clock = Mutex(base)
        let peerStore = DictationSharedDictionaryStore(root: root, isSandboxed: false)
        let feature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: ["-use-temp-store"],
            defaults: suite.defaults,
            environment: makeEnvironment(root: root, now: { clock.withLock { $0 } }))
        let older = base.addingTimeInterval(-100)
        let shared = DictationSharedDictionary(
            vocabulary: [
                .init(term: "ALPHA", updatedAt: older),
                .init(term: "kept", updatedAt: older, deletedAt: base.addingTimeInterval(5))
            ],
            replacements: [
                .init(trigger: "k8s", replacement: "Kubernetes", updatedAt: older),
                .init(trigger: "kept rule", replacement: "", updatedAt: older, deletedAt: older)
            ])
        _ = try peerStore.update { _ in shared }.get()
        let keptRule = DictationReplacement(trigger: "kept rule", replacement: "Kept")
        feature.store([
            DictationController.vocabularyKey: "alpha, kept",
            DictationController.replacementsKey: DictationTextRules.encode([
                DictationReplacement(trigger: "k8s", replacement: "K8s"), keptRule
            ])
        ])

        feature.confirmEnableSharedDictionary()
        if editsDuringFlight {
            try await sync(feature, root: root) {
                feature.store([DictationController.vocabularyKey: "alpha, kept, New"])
            }
        } else {
            await feature.scheduleSharedDictionarySync()?.value
        }

        let added = editsDuringFlight ? ["New"] : []
        #expect(feature.customVocabularyTerms == ["ALPHA", "kept"] + added)
        #expect(feature.storedReplacements == [
            DictationReplacement(trigger: "k8s", replacement: "Kubernetes"), keptRule
        ])
        let final = try peerStore.read().get()
        #expect(final.vocabulary.map(\.term) == ["ALPHA", "kept"] + added)
        #expect(final.replacements.map(\.replacement) == ["Kubernetes", "Kept"])
        #expect(final.vocabulary.allSatisfy { !$0.isTombstone } && final.replacements.allSatisfy { !$0.isTombstone })
    }

    @Test
    func rewriteKeepsUnknownDocumentFieldsAndDropsDeletedReplacementText() async throws {
        let suite = ScratchDefaults("SharedDictRewrite")
        defer { suite.remove() }
        let root = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let base = Date(timeIntervalSince1970: 1_777_000_000)
        let clock = Mutex(base)
        let peerStore = DictationSharedDictionaryStore(root: root, isSandboxed: false)
        let feature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: ["-use-temp-store"],
            defaults: suite.defaults,
            environment: makeEnvironment(root: root, now: { clock.withLock { $0 } }))
        try Data(#"{"version":1,"vocabulary":[],"future":{"cursor":7}}"#.utf8).write(to: peerStore.stateFile)
        feature.store([
            DictationController.replacementsKey: DictationTextRules.encode([
                DictationReplacement(trigger: "my address", replacement: "221B Baker Street")
            ])
        ])
        feature.confirmEnableSharedDictionary()
        await feature.scheduleSharedDictionarySync()?.value
        #expect(try String(contentsOf: peerStore.stateFile, encoding: .utf8).contains("221B Baker Street"))

        feature.store([DictationController.replacementsKey: "[]"])
        await feature.scheduleSharedDictionarySync()?.value
        let final = try peerStore.read().get()
        #expect(final.replacements.map(\.isTombstone) == [true])
        #expect(final.replacements.map(\.replacement) == [""])
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: peerStore.stateFile)) as? [String: Any]
        #expect(object?["future"] as? [String: Int] == ["cursor": 7])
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
        await feature.scheduleSharedDictionarySync()?.value

        clock.withLock { $0 = $0.addingTimeInterval(5) }
        try await sync(feature, root: root) {
            // User adds Beta while sync #1 is still in flight.
            feature.store([DictationController.vocabularyKey: "Alpha, Beta"])
            #expect(feature.pendingWrites.hasPending)
        }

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
        await feature.scheduleSharedDictionarySync()?.value

        feature.controller.learnableCorrection = DictationLearnableCorrection(
            rule: DictationReplacement(trigger: "fase api", replacement: "FastAPI"),
            defaults: suite.defaults,
            temporary: true,
            wait: { _ in })
        feature.controller.learnCorrection()
        await feature.scheduleSharedDictionarySync()?.value

        guard case .success(let doc) = DictationSharedDictionaryStore(root: root, isSandboxed: false).read() else {
            Issue.record("Expected readable shared doc after learnCorrection")
            return
        }
        #expect(doc.replacements.contains {
            !$0.isTombstone && $0.trigger == "fase api" && $0.replacement == "FastAPI"
        })
    }

    @Test
    func futureDatedPeerEntryAffectsOnlyItsOwnKey() async throws {
        let suite = ScratchDefaults("SharedDictFutureStamp")
        defer { suite.remove() }
        let root = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let base = Date(timeIntervalSince1970: 1_777_000_000)
        let clock = Mutex(base)
        let peerStore = DictationSharedDictionaryStore(root: root, isSandboxed: false)
        let feature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: ["-use-temp-store"],
            defaults: suite.defaults,
            environment: makeEnvironment(root: root, now: { clock.withLock { $0 } }))
        func setVocabulary(_ terms: String, at seconds: TimeInterval) async {
            clock.withLock { $0 = base.addingTimeInterval(seconds) }
            feature.store([DictationController.vocabularyKey: terms])
            await feature.scheduleSharedDictionarySync()?.value
        }
        let future = base.addingTimeInterval(10 * 365 * 86_400)
        _ = try peerStore.update { _ in
            DictationSharedDictionary(
                vocabulary: [.init(term: "skewed", updatedAt: future)],
                replacements: [.init(trigger: "skewed rule", replacement: "Old", updatedAt: future)])
        }.get()
        feature.confirmEnableSharedDictionary()
        await feature.scheduleSharedDictionarySync()?.value

        // A later peer edit to another key still wins over a local one.
        await setVocabulary("skewed, other", at: 10)
        let peerEdit = DictationSharedDictionary(
            vocabulary: [.init(term: "OTHER", updatedAt: base.addingTimeInterval(20))])
        _ = try peerStore.update { $0.merging(with: peerEdit) }.get()
        await feature.scheduleSharedDictionarySync()?.value
        #expect(feature.customVocabularyTerms == ["skewed", "OTHER"])

        // The skewed keys themselves can still be edited, deleted and added back.
        feature.store([DictationController.replacementsKey: DictationTextRules.encode([
            DictationReplacement(trigger: "skewed rule", replacement: "New")
        ])])
        await setVocabulary("SKEWED, OTHER", at: 30)
        #expect(feature.customVocabularyTerms == ["SKEWED", "OTHER"])
        #expect(try peerStore.read().get().replacements.map(\.replacement) == ["New"])
        feature.store([DictationController.replacementsKey: "[]"])
        await setVocabulary("OTHER", at: 40)
        #expect(feature.customVocabularyTerms == ["OTHER"])
        #expect(feature.storedReplacements == [])
        #expect(try peerStore.read().get().vocabulary.map(\.isTombstone) == [false, true])
        #expect(try peerStore.read().get().replacements.map(\.isTombstone) == [true])
        await setVocabulary("OTHER, skewed", at: 50)
        #expect(feature.customVocabularyTerms == ["OTHER", "skewed"])
        #expect(try peerStore.read().get().vocabulary.map(\.isTombstone) == [false, false])
    }

    @Test
    func liveEnvironmentDefersSharedRootToUsesRealOwnerGuard() throws {
        let env = DictationFeatureEnvironment.live(
            microphone: MicrophonePermissionClient(),
            models: .heldDownload)
        #expect(env.sharedDictionaryRoot == nil)

        let suite = ScratchDefaults("SharedDictUnbundledLive")
        defer { suite.remove() }
        // Only the shared folder is resolved as for a live launch; the feature itself stays on scratch stores.
        let feature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: ["-use-temp-store"],
            defaults: suite.defaults,
            environment: .disposable(permissionsAreMissing: false))
        feature.configureSharedDictionary(
            identifier: "com.johnny4young.secreteo.unbundled", usesTemporaryStore: false, arguments: [])
        #expect(feature.sharedDictionary.store.root != DictationSharedDictionaryStore.defaultRoot)
    }

    @Test
    func storeRejectsHardlinksAndStripsSpecialBits() throws {
        let parent = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: parent) }

        // Special bits (sticky / setgid) are normalized away to exact 0700 / 0600.
        let root = parent.appendingPathComponent("bits-store", isDirectory: true)
        let store = DictationSharedDictionaryStore(root: root, isSandboxed: false)
        let seeded = DictationSharedDictionary(vocabulary: [.init(term: "Secreteo", updatedAt: Date())])
        guard case .success = store.update({ _ in seeded }) else {
            Issue.record("Initial write failed")
            return
        }
        chmod(root.path, 0o1755)
        chmod(store.stateFile.path, 0o1644)
        guard case .success = store.read() else {
            Issue.record("Read after chmod failed")
            return
        }
        var dirStat = stat()
        var fileStat = stat()
        #expect(lstat(root.path, &dirStat) == 0)
        #expect(lstat(store.stateFile.path, &fileStat) == 0)
        #expect((dirStat.st_mode & 0o7777) == 0o700)
        #expect((fileStat.st_mode & 0o7777) == 0o600)

        // Hardlinked state file (st_nlink > 1) fails closed.
        let hardlink = parent.appendingPathComponent("hardlink.json")
        #expect(link(store.stateFile.path, hardlink.path) == 0)
        #expect(store.read() == .failure(.corruptFile))
        #expect(store.update { _ in seeded } == .failure(.corruptFile))
    }

    @Test
    func deleteThenReaddDuringInFlightSyncPreservesReaddedEntries() async throws {
        let suite = ScratchDefaults("SharedDictDeleteReaddRace")
        defer { suite.remove() }
        let root = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = Mutex(Date(timeIntervalSince1970: 1_777_000_000))
        let feature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: ["-use-temp-store"],
            defaults: suite.defaults,
            environment: makeEnvironment(root: root, now: { clock.withLock { $0 } }))

        feature.store([
            DictationController.vocabularyKey: "Alpha, Beta",
            DictationController.replacementsKey: DictationTextRules.encode([
                DictationReplacement(trigger: "old rule", replacement: "OldVal")
            ])
        ])
        feature.confirmEnableSharedDictionary()
        await feature.scheduleSharedDictionarySync()?.value

        // User deletes Beta and old rule; Sync #1 captures and writes tombstones.
        clock.withLock { $0 = $0.addingTimeInterval(5) }
        feature.store([
            DictationController.vocabularyKey: "Alpha",
            DictationController.replacementsKey: "[]"
        ])
        try await sync(feature, root: root) {
            // User re-adds Beta and old rule while Sync #1 is still in flight.
            clock.withLock { $0 = $0.addingTimeInterval(1) }
            feature.store([
                DictationController.vocabularyKey: "Alpha, Beta",
                DictationController.replacementsKey: DictationTextRules.encode([
                    DictationReplacement(trigger: "old rule", replacement: "OldVal")
                ])
            ])
        }

        #expect(feature.customVocabularyTerms == ["Alpha", "Beta"])
        #expect(feature.storedReplacements == [
            DictationReplacement(trigger: "old rule", replacement: "OldVal")
        ])
        guard case .success(let final) = DictationSharedDictionaryStore(root: root, isSandboxed: false).read() else {
            Issue.record("Expected readable shared doc")
            return
        }
        let beta = try #require(final.vocabulary.first { $0.key == "beta" })
        #expect(!beta.isTombstone)
        let rule = try #require(final.replacements.first { $0.key == "old rule" })
        #expect(!rule.isTombstone)
    }

    @Test
    func addThenDeleteDuringInFlightSyncStaysDeleted() async throws {
        let suite = ScratchDefaults("SharedDictAddDeleteRace")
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
        await feature.scheduleSharedDictionarySync()?.value

        clock.withLock { $0 = $0.addingTimeInterval(5) }
        feature.store([
            DictationController.vocabularyKey: "Alpha, Typo",
            DictationController.replacementsKey: DictationTextRules.encode([
                DictationReplacement(trigger: "typo rule", replacement: "Typo")
            ])
        ])
        try await sync(feature, root: root) {
            clock.withLock { $0 = $0.addingTimeInterval(1) }
            feature.store([
                DictationController.vocabularyKey: "Alpha",
                DictationController.replacementsKey: "[]"
            ])
        }

        #expect(feature.customVocabularyTerms == ["Alpha"])
        #expect(feature.storedReplacements == [])
        let final = try DictationSharedDictionaryStore(root: root, isSandboxed: false).read().get()
        #expect(final.vocabulary.first { $0.key == "typo" }?.isTombstone == true)
        #expect(final.replacements.first { $0.key == "typo rule" }?.isTombstone == true)
    }

    @Test
    func resettingUnreadableReplacementsRestoresSharedRulesInsteadOfDeletingThem() async throws {
        let suite = ScratchDefaults("SharedDictResetRules")
        defer { suite.remove() }
        let root = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let base = Date(timeIntervalSince1970: 1_777_000_000)
        let feature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: ["-use-temp-store"],
            defaults: suite.defaults,
            environment: makeEnvironment(root: root, now: { base }))
        let rule = DictationReplacement(trigger: "k8s", replacement: "Kubernetes")
        feature.store([DictationController.replacementsKey: DictationTextRules.encode([rule])])
        feature.confirmEnableSharedDictionary()
        await feature.scheduleSharedDictionarySync()?.value

        feature.store([DictationController.replacementsKey: #"[{"trigger":"broken""#])
        // The reset lands while the paused sync is still in flight, the order that could restore the old baseline.
        try await sync(feature, root: root) { feature.resetReplacements() }

        #expect(feature.storedReplacements == [rule])
        let final = try DictationSharedDictionaryStore(root: root, isSandboxed: false).read().get()
        #expect(final.replacements.map(\.isTombstone) == [false])
    }

    @Test
    func peerRuleTooLongForSecreteoIsNeverOverwrittenOrDeleted() async throws {
        let suite = ScratchDefaults("SharedDictTooLongPeer")
        defer { suite.remove() }
        let root = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let base = Date(timeIntervalSince1970: 1_777_000_000)
        let clock = Mutex(base)
        let peerStore = DictationSharedDictionaryStore(root: root, isSandboxed: false)
        let feature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: ["-use-temp-store"],
            defaults: suite.defaults,
            environment: makeEnvironment(root: root, now: { clock.withLock { $0 } }))
        feature.store([
            DictationController.replacementsKey: DictationTextRules.encode([
                DictationReplacement(trigger: "k8s", replacement: "Kubernetes")
            ])
        ])
        feature.confirmEnableSharedDictionary()
        await feature.scheduleSharedDictionarySync()?.value

        // Sorts after the local text, so the local rule would win a timestamp tie.
        let tooLong = String(repeating: "Z", count: DictationDictionaryBackup.maximumReplacementCharacters + 1)
        let peerRule = DictationSharedDictionary(replacements: [
            .init(trigger: "k8s", replacement: tooLong, updatedAt: base.addingTimeInterval(10))
        ])
        _ = try peerStore.update { $0.merging(with: peerRule) }.get()
        clock.withLock { $0 = base.addingTimeInterval(20) }
        await feature.scheduleSharedDictionarySync()?.value
        await feature.scheduleSharedDictionarySync()?.value
        #expect(feature.storedReplacements?.map(\.replacement) == ["Kubernetes"])
        #expect(try peerStore.read().get().replacements.map(\.replacement) == [tooLong])

        feature.store([DictationController.replacementsKey: "[]"])
        await feature.scheduleSharedDictionarySync()?.value
        let final = try peerStore.read().get().replacements
        #expect(final.map(\.replacement) == [tooLong])
        #expect(final.map(\.isTombstone) == [false])
    }

    @Test
    func expiredPeerTombstoneStillDeletesTheLocalEntry() async throws {
        let suite = ScratchDefaults("SharedDictExpiredTombstone")
        defer { suite.remove() }
        let root = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let base = Date(timeIntervalSince1970: 1_777_000_000)
        let clock = Mutex(base)
        let peerStore = DictationSharedDictionaryStore(root: root, isSandboxed: false)
        let feature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: ["-use-temp-store"],
            defaults: suite.defaults,
            environment: makeEnvironment(root: root, now: { clock.withLock { $0 } }))
        feature.store([
            DictationController.vocabularyKey: "Alpha, Gone",
            DictationController.replacementsKey: DictationTextRules.encode([
                DictationReplacement(trigger: "gone", replacement: "Gone")
            ])
        ])
        feature.confirmEnableSharedDictionary()
        await feature.scheduleSharedDictionarySync()?.value

        let deletedAt = base.addingTimeInterval(10)
        let deletion = DictationSharedDictionary(
            vocabulary: [.init(term: "Gone", updatedAt: base, deletedAt: deletedAt)],
            replacements: [.init(trigger: "gone", replacement: "Gone", updatedAt: base, deletedAt: deletedAt)])
        _ = try peerStore.update { $0.merging(with: deletion) }.get()

        clock.withLock { $0 = deletedAt.addingTimeInterval(91 * 86_400) }
        await feature.scheduleSharedDictionarySync()?.value
        await feature.scheduleSharedDictionarySync()?.value
        #expect(feature.customVocabularyTerms == ["Alpha"])
        #expect(feature.storedReplacements == [])
        let final = try peerStore.read().get()
        #expect(final.vocabulary.map(\.key) == ["alpha"])
        #expect(final.replacements.isEmpty)
    }

    @Test(arguments: [false, true])
    func expiredTombstoneStaysUntilItIsAppliedLocally(rulesAreUnreadable: Bool) async throws {
        let suite = ScratchDefaults("SharedDictUnappliedTombstone")
        defer { suite.remove() }
        let root = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let base = Date(timeIntervalSince1970: 1_777_000_000)
        let clock = Mutex(base)
        let peerStore = DictationSharedDictionaryStore(root: root, isSandboxed: false)
        let feature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: ["-use-temp-store"],
            defaults: suite.defaults,
            environment: makeEnvironment(root: root, now: { clock.withLock { $0 } }))
        let rules = DictationTextRules.encode([DictationReplacement(trigger: "gone", replacement: "Gone")])
        feature.store([
            DictationController.vocabularyKey: "Alpha, Gone",
            DictationController.replacementsKey: rules
        ])
        feature.confirmEnableSharedDictionary()
        await feature.scheduleSharedDictionarySync()?.value

        let deletedAt = base.addingTimeInterval(10)
        let deletion = DictationSharedDictionary(
            vocabulary: [.init(term: "Gone", updatedAt: base, deletedAt: deletedAt)],
            replacements: [.init(trigger: "gone", replacement: "", updatedAt: base, deletedAt: deletedAt)])
        _ = try peerStore.update { $0.merging(with: deletion) }.get()
        clock.withLock { $0 = deletedAt.addingTimeInterval(91 * 86_400) }

        if rulesAreUnreadable {
            feature.store([DictationController.replacementsKey: #"[{"trigger":"broken""#])
            await feature.scheduleSharedDictionarySync()?.value
            feature.store([DictationController.replacementsKey: rules])
        } else {
            try await sync(feature, root: root) {
                feature.store([DictationController.vocabularyKey: "Alpha, Gone, New"])
            }
        }
        await feature.scheduleSharedDictionarySync()?.value
        await feature.scheduleSharedDictionarySync()?.value

        let expected = rulesAreUnreadable ? ["Alpha"] : ["Alpha", "New"]
        #expect(feature.customVocabularyTerms == expected)
        #expect(feature.storedReplacements == [])
        let final = try peerStore.read().get()
        #expect(final.vocabulary.map(\.term) == expected)
        #expect(final.replacements.isEmpty)
    }

    @Test
    func editPublishedAfterAFailedSyncKeepsItsOwnTime() async throws {
        let suite = ScratchDefaults("SharedDictLateEdit")
        defer { suite.remove() }
        let root = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let base = Date(timeIntervalSince1970: 1_777_000_000)
        let clock = Mutex(base)
        let peerStore = DictationSharedDictionaryStore(root: root, isSandboxed: false)
        let feature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: ["-use-temp-store"],
            defaults: suite.defaults,
            environment: makeEnvironment(root: root, now: { clock.withLock { $0 } }))
        feature.store([DictationController.vocabularyKey: "fastapi"])
        feature.confirmEnableSharedDictionary()
        await feature.scheduleSharedDictionarySync()?.value

        clock.withLock { $0 = base.addingTimeInterval(10) }
        feature.sharedDictionary.store = DictationSharedDictionaryStore(
            root: root, isSandboxed: false, flush: { _ in false })
        feature.store([DictationController.vocabularyKey: "FASTAPI"])
        await feature.scheduleSharedDictionarySync()?.value
        #expect(feature.sharedDictionary.status == .unavailable(.ioError))

        let peerEdit = DictationSharedDictionary(
            vocabulary: [.init(term: "FastAPI", updatedAt: base.addingTimeInterval(20))])
        _ = try peerStore.update { $0.merging(with: peerEdit) }.get()
        clock.withLock { $0 = base.addingTimeInterval(30) }
        feature.sharedDictionary.store = peerStore
        await feature.scheduleSharedDictionarySync()?.value
        #expect(feature.customVocabularyTerms == ["FastAPI"])
        #expect(try peerStore.read().get().vocabulary.map(\.term) == ["FastAPI"])
    }

    enum LateSync: CaseIterable { case sharingWasOff, syncsFailed, addedBackDuringTheWrite }

    @Test(arguments: LateSync.allCases, [false, true])
    func entryAddedBackAfterTheClockWasCorrectedOutlivesItsDeletion(
        lateSync: LateSync, peerDeletesAgain: Bool
    ) async throws {
        let suite = ScratchDefaults("SharedDictClockCorrection")
        defer { suite.remove() }
        let root = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let base = Date(timeIntervalSince1970: 1_777_000_000)
        let clock = Mutex(base)
        let peerStore = DictationSharedDictionaryStore(root: root, isSandboxed: false)
        let feature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: ["-use-temp-store"],
            defaults: suite.defaults,
            environment: makeEnvironment(root: root, now: { clock.withLock { $0 } }))
        let rule = DictationReplacement(trigger: "gone", replacement: "Gone")
        func setTime(_ seconds: TimeInterval) { clock.withLock { $0 = base.addingTimeInterval(seconds) } }
        func store(_ terms: String, _ rules: [DictationReplacement]) {
            feature.store([
                DictationController.vocabularyKey: terms,
                DictationController.replacementsKey: DictationTextRules.encode(rules)
            ])
        }
        store("Alpha, Gone", [rule])
        feature.confirmEnableSharedDictionary()
        await feature.scheduleSharedDictionarySync()?.value

        // Deleted while the clock runs one hour fast, and added back once it is right.
        setTime(3_600)
        store("Alpha", [])
        let failingStore = DictationSharedDictionaryStore(root: root, isSandboxed: false, flush: { _ in false })
        func addBack() {
            setTime(300)
            store("Alpha, Gone", [rule])
        }
        if lateSync == .addedBackDuringTheWrite {
            try await sync(feature, root: root) {
                feature.sharedDictionary.store = failingStore
                addBack()
            }
        } else {
            await feature.scheduleSharedDictionarySync()?.value
            setTime(60)
            if lateSync == .sharingWasOff {
                feature.disableSharedDictionary()
            } else {
                feature.sharedDictionary.store = failingStore
            }
            addBack()
            await feature.scheduleSharedDictionarySync()?.value
        }
        #expect(try peerStore.read().get().vocabulary.map(\.isTombstone) == [false, true])

        if peerDeletesAgain {
            let deletedAt = base.addingTimeInterval(3_700)
            let deletion = DictationSharedDictionary(
                vocabulary: [.init(term: "Gone", updatedAt: base, deletedAt: deletedAt)],
                replacements: [.init(trigger: "gone", replacement: "", updatedAt: base, deletedAt: deletedAt)])
            _ = try peerStore.update { $0.merging(with: deletion) }.get()
        }
        setTime(7_200)
        feature.sharedDictionary.store = peerStore
        if lateSync == .sharingWasOff { feature.confirmEnableSharedDictionary() }
        await feature.scheduleSharedDictionarySync()?.value

        #expect(feature.customVocabularyTerms == (peerDeletesAgain ? ["Alpha"] : ["Alpha", "Gone"]))
        #expect(feature.storedReplacements == (peerDeletesAgain ? [] : [rule]))
        let final = try peerStore.read().get()
        #expect(final.vocabulary.map(\.isTombstone) == [false, peerDeletesAgain])
        #expect(final.replacements.map(\.isTombstone) == [peerDeletesAgain])
    }

    @Test
    func expiredDeletionsLeaveThePreferencesWhileSharingIsOff() async throws {
        let suite = ScratchDefaults("SharedDictExpiredDeletion")
        defer { suite.remove() }
        let root = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = Mutex(Date(timeIntervalSince1970: 1_777_000_000))
        let feature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: ["-use-temp-store"],
            defaults: suite.defaults,
            environment: makeEnvironment(root: root, now: { clock.withLock { $0 } }))
        func remembersDeletion() -> Bool {
            suite.defaults.string(forKey: DictationFeature.sharedDictionaryBaselineKey)?.contains("gone") == true
        }
        feature.store([DictationController.vocabularyKey: "Alpha, Gone"])
        feature.confirmEnableSharedDictionary()
        await feature.scheduleSharedDictionarySync()?.value
        feature.store([DictationController.vocabularyKey: "Alpha"])
        await feature.scheduleSharedDictionarySync()?.value
        feature.disableSharedDictionary()
        feature.store([DictationController.vocabularyKey: "Alpha, Beta"])
        #expect(remembersDeletion())
        clock.withLock { $0 = $0.addingTimeInterval(91 * 86_400) }
        feature.store([DictationController.vocabularyKey: "Alpha, Beta, New"])
        #expect(!remembersDeletion())
    }

    @Test
    func turningSharingOffStopsTheStoreAtEveryStep() throws {
        let parent = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: parent) }
        let seeded = DictationSharedDictionary(vocabulary: [.init(term: "Alpha", updatedAt: Date())])

        // A queued sync does not even create the folder.
        let untouched = DictationSharedDictionaryStore(
            root: parent.appendingPathComponent("untouched", isDirectory: true), isSandboxed: false)
        #expect(untouched.update({ _ in seeded }, isActive: { false }) == .failure(.cancelled))
        #expect(!FileManager.default.fileExists(atPath: untouched.root.path))

        // One waiting for the lock gives up instead of reading when it gets it.
        let root = parent.appendingPathComponent("store", isDirectory: true)
        let store = DictationSharedDictionaryStore(root: root, isSandboxed: false)
        _ = try store.update { _ in seeded }.get()
        let written = try Data(contentsOf: store.stateFile)
        let holder = try holdLock(of: store)
        var checks = 0
        #expect(store.update({ $0 }, isActive: {
            checks += 1
            return checks < 4
        }) == .failure(.cancelled))
        close(holder)

        // One that already wrote its temporary file does not replace the shared one.
        func temporaries() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".tmp") }
        }
        let extra = DictationSharedDictionary(vocabulary: [.init(term: "Late", updatedAt: Date())])
        #expect(store.update(
            { $0.merging(with: extra) },
            isActive: { (try? temporaries().isEmpty) == true }) == .failure(.cancelled))
        #expect(try Data(contentsOf: store.stateFile) == written)
        #expect(try temporaries().isEmpty)
    }

    @Test
    func busyLockIsRetriedUntilSharingIsTurnedOff() async throws {
        let suite = ScratchDefaults("SharedDictBusyRetry")
        defer { suite.remove() }
        let root = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let feature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: ["-use-temp-store"],
            defaults: suite.defaults,
            environment: makeEnvironment(root: root, now: { Date(timeIntervalSince1970: 1_777_000_000) }))
        let store = DictationSharedDictionaryStore(root: root, isSandboxed: false, lockTimeoutSeconds: 0)
        _ = store.read()
        feature.sharedDictionary.store = store
        feature.sharedDictionary.retryDelay = .milliseconds(1)
        feature.store([DictationController.vocabularyKey: "Alpha"])

        var holder = try holdLock(of: store)
        feature.confirmEnableSharedDictionary()
        await feature.scheduleSharedDictionarySync()?.value
        #expect(feature.sharedDictionary.status == .unavailable(.lockBusy))
        close(holder)
        await feature.sharedDictionary.retryTask?.value
        #expect(feature.sharedDictionary.status == .synced)
        #expect(try store.read().get().vocabulary.map(\.term) == ["Alpha"])

        holder = try holdLock(of: store)
        defer { close(holder) }
        feature.sharedDictionary.retryDelay = .seconds(60)
        await feature.scheduleSharedDictionarySync()?.value
        let retry = try #require(feature.sharedDictionary.retryTask)
        feature.disableSharedDictionary()
        #expect(retry.isCancelled)
        #expect(feature.sharedDictionary.retryTask == nil)
    }

    @Test
    func disableAndQuickReenableDiscardsInFlightPreDisableSync() async throws {
        let suite = ScratchDefaults("SharedDictDisableRace")
        defer { suite.remove() }
        let root = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = Mutex(Date(timeIntervalSince1970: 1_777_000_000))
        let feature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: ["-use-temp-store"],
            defaults: suite.defaults,
            environment: makeEnvironment(root: root, now: { clock.withLock { $0 } }))

        feature.store([DictationController.vocabularyKey: "Alpha, Beta"])
        feature.confirmEnableSharedDictionary()
        await feature.scheduleSharedDictionarySync()?.value

        // Trigger Sync #1 without deleting Beta, pause it, disable + delete Beta offline + re-enable before it returns.
        clock.withLock { $0 = $0.addingTimeInterval(5) }
        try await sync(feature, root: root) {
            let epochBeforeDisable = feature.sharedDictionary.localEpoch
            feature.disableSharedDictionary()
            #expect(feature.sharedDictionary.localEpoch > epochBeforeDisable)
            feature.store([DictationController.vocabularyKey: "Alpha"])
            feature.confirmEnableSharedDictionary()
        }

        guard case .success(let doc) = DictationSharedDictionaryStore(root: root, isSandboxed: false).read() else {
            Issue.record("Expected readable shared doc")
            return
        }
        let beta = try #require(doc.vocabulary.first { $0.key == "beta" })
        #expect(!beta.isTombstone)
        #expect(feature.customVocabularyTerms == ["Alpha", "Beta"])
    }

    @Test
    func remoteCommaInjectionOnExistingKeyIsRejectedWithoutSplitting() async throws {
        let suite = ScratchDefaults("SharedDictCommaInjection")
        defer { suite.remove() }
        let root = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let base = Date(timeIntervalSince1970: 1_777_000_000)
        let feature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: ["-use-temp-store"],
            defaults: suite.defaults,
            environment: makeEnvironment(root: root, now: { base }))

        feature.store([
            DictationController.vocabularyKey: "Alpha",
            DictationController.replacementsKey: DictationTextRules.encode([
                DictationReplacement(trigger: "k8s", replacement: "Kubernetes")
            ])
        ])
        feature.confirmEnableSharedDictionary()
        await feature.scheduleSharedDictionarySync()?.value

        let newer = base.addingTimeInterval(10)
        let injectedVocab = DictationSharedDictionary.VocabularyEntry(
            key: "alpha",
            term: "Alpha, Injected1, Injected2",
            updatedAt: newer)
        let injectedRule = DictationSharedDictionary.ReplacementEntry(
            key: "k8s",
            trigger: "k8s\nline2",
            replacement: "Bad",
            updatedAt: newer)
        let peerStore = DictationSharedDictionaryStore(root: root, isSandboxed: false)
        guard case .success = peerStore.update({ _ in
            DictationSharedDictionary(vocabulary: [injectedVocab], replacements: [injectedRule])
        }) else {
            Issue.record("Seed injected doc failed")
            return
        }

        await feature.scheduleSharedDictionarySync()?.value
        #expect(feature.sharedDictionary.status == .unavailable(.corruptFile))
        #expect(feature.customVocabularyTerms == ["Alpha"])
        #expect(feature.storedReplacements == [
            DictationReplacement(trigger: "k8s", replacement: "Kubernetes")
        ])

        // Also test an existing key matching a >64-char or control-char payload passed straight through.
        let longTerm = "Alpha" + String(repeating: "a", count: 70)
        let longKey = DictationDictionaryMerge.vocabularyKey(longTerm)
        let matchedInjected = DictationSharedDictionary(
            vocabulary: [.init(key: longKey, term: longTerm, updatedAt: newer)])
        let cleanRoot = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: cleanRoot) }
        let cleanSuite = ScratchDefaults("SharedDictCleanLongTerm")
        defer { cleanSuite.remove() }
        let cleanFeature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: ["-use-temp-store"],
            defaults: cleanSuite.defaults,
            environment: makeEnvironment(root: cleanRoot, now: { base }))
        cleanFeature.store([DictationController.vocabularyKey: "ValidTerm"])
        let cleanPeer = DictationSharedDictionaryStore(root: cleanRoot, isSandboxed: false)
        _ = cleanPeer.update { _ in matchedInjected }
        cleanFeature.confirmEnableSharedDictionary()
        await cleanFeature.scheduleSharedDictionarySync()?.value
        #expect(cleanFeature.customVocabularyTerms == ["ValidTerm"])
    }
}
