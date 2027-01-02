import Darwin
import DictationKit
import Foundation
import Testing
@testable import DictationSession

@MainActor
@Suite(.serialized, .exclusiveArgumentDomain)
struct DictationPackTransferTests {
    @Test
    func importMapsSymlinkFifoOversizeAndInvalidErrorsToPackMessages() async throws {
        let suite = ScratchDefaults("DictationPackTransferErrorsTests")
        defer { suite.remove() }
        let feature = try DictationFeature(
            usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: suite.defaults)
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let goodURL = dir.appendingPathComponent("pack.json")
        let linkURL = dir.appendingPathComponent("pack-link.json")
        try DictationPack(vocabulary: ["Secreteo"], replacements: [], recipes: []).encode().write(to: goodURL)
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: goodURL)
        let loaded = await feature.loadPackPreview(from: linkURL)
        #expect(loaded.errorMessage == nil)
        #expect(loaded.preview?.merge.newVocabulary == ["Secreteo"])

        let fifoURL = dir.appendingPathComponent("pipe.json")
        #expect(mkfifo(fifoURL.path, 0o600) == 0)
        let fifoResult = await feature.loadPackPreview(from: fifoURL)
        #expect(fifoResult.errorMessage == "Choose a valid pack JSON file.")

        let hugeURL = dir.appendingPathComponent("huge.json")
        try Data(repeating: 0x20, count: DictationPack.maximumBytes + 1).write(to: hugeURL)
        let hugeResult = await feature.loadPackPreview(from: hugeURL)
        #expect(hugeResult.errorMessage == "That pack file is too large.")
    }

    @Test
    func exportSnapshotHandlesUnreadableCategoriesLimitsAndOverlongEntries() async throws {
        let suite = ScratchDefaults("DictationPackExportSnapshotTests")
        defer { suite.remove() }
        let defaults = suite.defaults
        let terms = (1...101).map { "Term\($0)" }
        defaults.set(terms.joined(separator: ", "), forKey: DictationController.vocabularyKey)
        let longBody = String(repeating: "z", count: DictationDictionaryBackup.maximumReplacementCharacters + 1)
        defaults.set(DictationTextRules.encode([
            DictationReplacement(trigger: "ok", replacement: "Okay"),
            DictationReplacement(trigger: "big", replacement: longBody),
            DictationReplacement(trigger: "bidi", replacement: "a\u{202E}b")
        ]), forKey: DictationController.replacementsKey)
        defaults.set("not-json", forKey: DictationTextPreferences.recipesKey)

        let feature = try DictationFeature(usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: defaults)
        let snapshot = feature.currentPackExportSnapshot()
        #expect(snapshot.vocabulary.count == 101)
        #expect(snapshot.replacementsUnreadable == false)
        #expect(snapshot.recipesUnreadable == true)
        #expect(snapshot.unsupportedTriggers == ["big", "bidi"])

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("out.json")

        let refusedEmpty = await feature.exportPack(
            metadata: nil,
            selection: .init(),
            from: snapshot, to: url)
        #expect(refusedEmpty.message == "Select at least one item to export.")
        let refusedPartial = await feature.exportPack(
            metadata: nil, selection: .init(vocabulary: ["Term1"], replacements: ["big"]), from: snapshot, to: url)
        #expect(!refusedPartial.saved && refusedPartial.message == "Could not export the pack.")
        #expect(!FileManager.default.fileExists(atPath: url.path))

        // A sync may save another value while the sheet is open, and an older file may sit at the destination.
        defaults.set(
            DictationTextRules.encode([DictationReplacement(trigger: "ok", replacement: "Never reviewed")]),
            forKey: DictationController.replacementsKey)
        try Data("old".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        let exported = await feature.exportPack(
            metadata: .init(name: "Team", description: nil, languages: ["en"], author: nil),
            selection: .init(vocabulary: ["Term1"], replacements: ["ok"], recipeIDs: []),
            from: snapshot, to: url)
        #expect(exported.message == "Pack exported.")
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)
        let decoded = try DictationPack.decode(Data(contentsOf: url))
        #expect(decoded.vocabulary == ["Term1"])
        #expect(decoded.replacements == [DictationReplacement(trigger: "ok", replacement: "Okay")])
        #expect(decoded.recipes.isEmpty)
    }

    @Test
    func presentPackSavePanelRefusesNilWindowAndInvalidMetadataWithoutOpeningPanel() async throws {
        let suite = ScratchDefaults("DictationPackSavePanelGuardsTests")
        defer { suite.remove() }
        let feature = try DictationFeature(usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: suite.defaults)
        let longName = String(repeating: "n", count: DictationPack.maximumMetadataNameLength + 1)
        let badMeta = await feature.presentPackSavePanel(
            metadata: .init(name: longName),
            selection: .init(vocabulary: ["Swift"]),
            from: feature.currentPackExportSnapshot(), for: nil)
        #expect(!badMeta.saved)
        #expect(badMeta.message == "Check the pack details and try again.")

        let missingWindow = await feature.presentPackSavePanel(
            metadata: .init(name: "Valid"),
            selection: .init(vocabulary: ["Swift"]),
            from: feature.currentPackExportSnapshot(), for: nil)
        #expect(!missingWindow.saved)
        #expect(missingWindow.message == "Open Settings to export a pack.")
    }

    @Test
    func exportPackSupports240ByteFilenameWithOwnerOnlyPermissions() async throws {
        let suite = ScratchDefaults("DictationPackLongFilenameTests")
        defer { suite.remove() }
        suite.defaults.set("SwiftUI", forKey: DictationController.vocabularyKey)
        let feature = try DictationFeature(usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: suite.defaults)
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let longName = String(repeating: "a", count: 235) + ".json"
        #expect(longName.utf8.count == 240)
        let url = dir.appendingPathComponent(longName)
        let message = await feature.exportPack(
            metadata: .init(name: "Long"),
            selection: .init(vocabulary: ["SwiftUI"]),
            from: feature.currentPackExportSnapshot(), to: url)
        #expect(message.message == "Pack exported.")
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)
    }

    @Test
    func hasExportablePackReactsToCustomRecipeCreationAndDeletion() throws {
        let suite = ScratchDefaults("DictationPackExportableTests")
        defer { suite.remove() }
        let feature = try DictationFeature(
            usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: suite.defaults)
        #expect(!feature.hasExportablePack)

        let recipe = DictationRecipe(id: "custom-1", name: "Notes", instruction: "Keep concise.")
        #expect(feature.textSettings.saveRecipe(recipe))
        #expect(feature.hasExportablePack)

        feature.textSettings.deleteRecipe(id: "custom-1")
        #expect(!feature.hasExportablePack)
    }

    @Test
    func applyPackImportReevaluatesLiveDefaultsAndReloadsTextSettings() throws {
        let suite = ScratchDefaults("DictationPackLiveImportTests")
        defer { suite.remove() }
        let defaults = suite.defaults
        let feature = try DictationFeature(usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: defaults)
        _ = feature.textSettings

        let pack = DictationPack(
            vocabulary: ["Alpha", "Beta"],
            replacements: [DictationReplacement(trigger: "sig", replacement: "Signature")],
            recipes: [DictationRecipe(id: "r1", name: "Crisp", instruction: "Make it crisp.")])
        let preview = PackImportPreview(pack: pack, library: feature.currentPackLibrary())

        // Fill vocabulary while preview is open so live re-evaluation catches the change.
        let full = (1...DictationDictionaryBackup.maximumVocabularyTerms).map { "Fill\($0)" }
        defaults.set(full.joined(separator: ", "), forKey: DictationController.vocabularyKey)

        let status = feature.applyPackImport(
            preview: preview,
            selection: .init(vocabulary: ["Alpha", "Beta"], replacements: ["sig"], recipeIDs: ["r1"]))
        #expect(status == "Imported 2 pack entries. Vocabulary full: 2 not added.")
        #expect(feature.textSettings.customRecipes.map(\.name) == ["Crisp"])
        #expect(DictationTextPreferences.storedReplacements(in: defaults)?.map(\.trigger) == ["sig"])
    }

    @Test
    func importedRecipeNeverTakesOverTheChoiceOfADeletedOne() throws {
        let suite = ScratchDefaults("DictationPackDeletedRecipeTests")
        defer { suite.remove() }
        let feature = try DictationFeature(
            usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: suite.defaults)
        let text = feature.textSettings
        #expect(text.saveRecipe(DictationRecipe(id: "status-brief", name: "Mine", instruction: "Mine.")))
        text.setGlobalChoice(DictationTextChoice(mode: .polish, recipeID: "status-brief"))
        text.deleteRecipe(id: "status-brief")

        let pack = DictationPack(vocabulary: [], replacements: [], recipes: [
            DictationRecipe(id: "status-brief", name: "Theirs", instruction: "Theirs.")
        ])
        let preview = PackImportPreview(pack: pack, library: feature.currentPackLibrary())
        _ = feature.applyPackImport(preview: preview, selection: .init(recipeIDs: ["status-brief"]))
        #expect(text.customRecipes.map(\.name) == ["Theirs"])
        #expect(DictationTextPreferences.snapshot(in: suite.defaults, bundleIdentifier: nil).polishRecipe == nil)
        // The content still counts as already there.
        let again = PackImportPreview(pack: pack, library: feature.currentPackLibrary())
        #expect(again.merge.newRecipes.isEmpty && again.merge.duplicateRecipeCount == 1)
    }

    @Test
    func importedDictionaryEntriesReachTheSharedDictionaryAndRecipesDoNot() async throws {
        let suite = ScratchDefaults("DictationPackSharedDictionaryTests")
        defer { suite.remove() }
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        var environment = DictationFeatureEnvironment.disposable(permissionsAreMissing: false)
        environment.sharedDictionaryRoot = root
        environment.sharedDictionaryIsSandboxed = false
        let feature = try DictationFeature(
            usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: suite.defaults,
            environment: environment)
        feature.confirmEnableSharedDictionary()
        await feature.scheduleSharedDictionarySync()?.value

        let pack = DictationPack(
            vocabulary: ["Alpha", "Beta"],
            replacements: [DictationReplacement(trigger: "sig", replacement: "Signature")],
            recipes: [DictationRecipe(id: "r1", name: "Crisp", instruction: "Make it crisp.")])
        _ = feature.applyPackImport(
            preview: PackImportPreview(pack: pack, library: feature.currentPackLibrary()),
            selection: .init(vocabulary: ["Alpha"], replacements: ["sig"], recipeIDs: ["r1"]))
        await feature.sharedDictionary.syncTask?.value

        let file = DictationSharedDictionaryStore(root: root, isSandboxed: false)
        let document = try #require(try? file.update { $0 }.get())
        #expect(document.vocabulary.filter { !$0.isTombstone }.map(\.term) == ["Alpha"])
        #expect(document.replacements.filter { !$0.isTombstone }.map(\.trigger) == ["sig"])
        #expect(!String(decoding: try document.encode(), as: UTF8.self).contains("Crisp"))
    }

    @Test
    func entryListStartsEmptyWhenNotEverythingFitsAndStopsAtTheByteCap() {
        let entries = ["a", "b", "c"].map { PackEntryItem(id: $0, title: $0) }
        #expect(PackEntryList(entries: entries, picked: nil, slots: 3).chosen == ["a", "b", "c"])
        #expect(PackEntryList(entries: entries, picked: nil, slots: 2).chosen.isEmpty)
        let full = PackEntryList(entries: entries, picked: ["b", "c"], slots: 2)
        #expect(!full.canToggle(entries[0]) && full.canToggle(entries[1]))
        #expect(full.allSelectableChosen && full.toggledCategorySelection().isEmpty)

        let heavy = (1...17).map {
            DictationRecipe(id: "r\($0)", name: "R\($0)", instruction: String(repeating: "😀", count: 480))
        }
        let recipes = PackEntryList(recipes: Array(heavy.suffix(2)), beside: Array(heavy.prefix(15)), picked: nil)
        #expect(recipes.selectable == ["r16"])
        #expect(recipes.chosen.isEmpty)
        let picked = PackEntryList(
            recipes: Array(heavy.suffix(2)), beside: Array(heavy.prefix(15)), picked: ["r17"])
        #expect(picked.chosen == ["r17"] && !picked.canToggle(picked.entries[0]))
    }

    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("secreteo-pack-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
