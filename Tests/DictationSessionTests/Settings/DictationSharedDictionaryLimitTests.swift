import DictationKit
import Foundation
import Testing
@testable import DictationSession

/// What happens to free slots when the shared file holds more entries than the local lists can.
@MainActor
@Suite(.serialized, .exclusiveArgumentDomain)
struct DictationSharedDictionaryLimitTests {
    enum Channel: CaseIterable {
        case vocabulary, replacements

        var limit: Int {
            self == .vocabulary
                ? DictationDictionaryBackup.maximumVocabularyTerms : DictationDictionaryBackup.maximumReplacements
        }
    }

    /// One Mac with Secreteo's feature and a peer that writes the same file.
    @MainActor
    private final class Setup {
        nonisolated static let base = Date(timeIntervalSince1970: 1_777_000_000)
        let channel: Channel
        let suite = ScratchDefaults("SharedDictLimits")
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shared-dict-limits-\(UUID().uuidString)", isDirectory: true)
        private(set) var feature: DictationFeature

        init(_ channel: Channel, shared count: Int) async throws {
            self.channel = channel
            feature = try Self.makeFeature(suite: suite, root: root)
            try peerWrites((1...count).map(Self.name))
            feature.confirmEnableSharedDictionary()
            await sync()
        }

        static func name(_ number: Int) -> String { String(format: "Term%03d", number) }

        private static func makeFeature(suite: ScratchDefaults, root: URL) throws -> DictationFeature {
            var environment = DictationFeatureEnvironment.disposable(permissionsAreMissing: false)
            environment.sharedDictionaryRoot = root
            environment.sharedDictionaryIsSandboxed = false
            environment.now = { base.addingTimeInterval(5) }
            return try DictationFeature(
                usesTemporaryStore: true, arguments: ["-use-temp-store"],
                defaults: suite.defaults, environment: environment)
        }

        func remove() {
            suite.remove()
            try? FileManager.default.removeItem(at: root)
        }

        func relaunch() throws { feature = try Self.makeFeature(suite: suite, root: root) }

        func sync() async { await feature.scheduleSharedDictionarySync()?.value }

        var local: [String] {
            channel == .vocabulary
                ? feature.customVocabularyTerms : (feature.storedReplacements ?? []).map(\.trigger)
        }

        var unused: Int {
            channel == .vocabulary
                ? feature.sharedDictionary.unusedTerms : feature.sharedDictionary.unusedReplacements
        }

        func edit(removing removed: [String] = [], adding added: [String] = []) {
            let names = local.filter { !removed.contains($0) } + added
            switch channel {
            case .vocabulary:
                feature.store([DictationController.vocabularyKey: names.joined(separator: ", ")])
            case .replacements:
                let rules = names.map { DictationReplacement(trigger: $0, replacement: "text") }
                feature.store([DictationController.replacementsKey: DictationTextRules.encode(rules)])
            }
        }

        func peerWrites(_ names: [String] = [], deleting deleted: [String] = []) throws {
            let later = Self.base.addingTimeInterval(10)
            let changes = names.map { ($0, Date?.none) } + deleted.map { ($0, Date?.some(later)) }
            let document = channel == .vocabulary
                ? DictationSharedDictionary(vocabulary: changes.map {
                    .init(term: $0.0, updatedAt: Self.base, deletedAt: $0.1)
                })
                : DictationSharedDictionary(replacements: changes.map {
                    .init(trigger: $0.0, replacement: $0.1 == nil ? "text" : "", updatedAt: Self.base, deletedAt: $0.1)
                })
            _ = try DictationSharedDictionaryStore(root: root, isSandboxed: false)
                .update { $0.merging(with: document) }.get()
        }

        func sharedNames() throws -> Set<String> {
            let document = try DictationSharedDictionaryStore(root: root, isSandboxed: false).update { $0 }.get()
            return channel == .vocabulary
                ? Set(document.vocabulary.filter { !$0.isTombstone }.map(\.term))
                : Set(document.replacements.filter { !$0.isTombstone }.map(\.trigger))
        }
    }

    @Test(arguments: Channel.allCases, [1, 20])
    func aSlotTheUserFreesStaysFreeForWhatTheyAdd(channel: Channel, excess: Int) async throws {
        let setup = try await Setup(channel, shared: channel.limit + excess)
        defer { setup.remove() }
        #expect(setup.local.count == channel.limit)
        #expect(setup.unused == excess)

        setup.edit(removing: ["Term005"])
        await setup.sync()
        await setup.sync()
        try setup.relaunch()
        await setup.sync()
        #expect(setup.local.count == channel.limit - 1)
        #expect(setup.unused == excess)

        setup.edit(adding: ["Kubernetes"])
        await setup.sync()
        #expect(setup.local.count == channel.limit)
        #expect(setup.local.contains("Kubernetes"))
        let expected = Set((1...channel.limit + excess).map(Setup.name)).subtracting(["Term005"])
        #expect(try setup.sharedNames() == expected.union(["Kubernetes"]))

        // The added entry used the freed slot up, so a slot the peer frees is filled again.
        try setup.peerWrites(deleting: ["Term001"])
        await setup.sync()
        #expect(setup.local.count == channel.limit)
        #expect(setup.unused == excess - 1)
    }

    @Test(arguments: Channel.allCases)
    func swappingAnEntryInOneEditFreesNoSlot(channel: Channel) async throws {
        let setup = try await Setup(channel, shared: channel.limit + 2)
        defer { setup.remove() }
        setup.edit(removing: ["Term005"], adding: ["Kubernetes"])
        await setup.sync()
        try setup.peerWrites(deleting: ["Term001"])
        await setup.sync()
        #expect(setup.local.count == channel.limit)
    }

    @Test(arguments: Channel.allCases)
    func aDeletionDuringASyncKeepsItsSlot(channel: Channel) async throws {
        let setup = try await Setup(channel, shared: channel.limit + 20)
        defer { setup.remove() }
        setup.edit(removing: ["Term005"])
        // The first sync starts here and finds a newer edit when it lands.
        let running = setup.feature.scheduleSharedDictionarySync()
        await Task.yield()
        setup.edit(removing: ["Term006"])
        await running?.value
        await setup.sync()
        #expect(setup.local.count == channel.limit - 2)
        #expect(setup.unused == 20)
    }

    @Test(arguments: Channel.allCases)
    func freedSlotsAreForgottenOnceEverythingFits(channel: Channel) async throws {
        let setup = try await Setup(channel, shared: channel.limit + 1)
        defer { setup.remove() }
        setup.edit(removing: ["Term005"])
        await setup.sync()
        try setup.peerWrites(deleting: [Setup.name(channel.limit + 1)])
        await setup.sync()
        #expect(setup.unused == 0)

        try setup.peerWrites(["Newcomer"])
        await setup.sync()
        #expect(setup.local.contains("Newcomer"))
    }

    @Test(arguments: Channel.allCases)
    func turningSharingOnAgainFillsTheFreeSlots(channel: Channel) async throws {
        let setup = try await Setup(channel, shared: channel.limit + 20)
        defer { setup.remove() }
        setup.edit(removing: ["Term005"])
        await setup.sync()
        #expect(setup.local.count == channel.limit - 1)

        setup.feature.disableSharedDictionary()
        #expect(setup.unused == 0)
        setup.feature.confirmEnableSharedDictionary()
        await setup.sync()
        #expect(setup.local.count == channel.limit)
        #expect(setup.unused == 19)
    }

    @Test
    func settingsCountsTheEntriesLeftOut() async throws {
        let setup = try await Setup(.vocabulary, shared: 103)
        defer { setup.remove() }
        #expect(setup.feature.sharedDictionaryStatusMessage == L10n.format("Shared terms not in use: %d.", 3))
        try setup.peerWrites(deleting: ["Term101", "Term102", "Term103"])
        await setup.sync()
        #expect(setup.feature.sharedDictionaryStatusMessage == nil)
    }
}
