import AppKit
import DictationKit
import Foundation
import UniformTypeIdentifiers

struct PackExportSnapshot: Equatable, Sendable {
    let vocabulary: [String]
    let replacements: [DictationReplacement]
    let recipes: [DictationRecipe]
    let replacementsUnreadable: Bool
    let recipesUnreadable: Bool
    let unsupportedTerms: Set<String>
    let unsupportedTriggers: Set<String>
    let unsupportedRecipeIDs: Set<String>
}

struct PackSelection: Equatable, Sendable {
    var vocabulary: Set<String> = []
    var replacements: Set<String> = []
    var recipeIDs: Set<String> = []
}

/// The saved lists a pack meets; nil means saved but unreadable.
struct PackLibrary: Sendable {
    let vocabulary: String
    let replacements: [DictationReplacement]?
    let recipes: [DictationRecipe]?

    func merging(_ pack: DictationPack) -> DictationPack.MergeResult {
        pack.merging(intoVocabulary: vocabulary, replacements: replacements, recipes: recipes)
    }
}

struct PackImportPreview: Identifiable, Equatable, Sendable {
    let id = UUID()
    let metadata: DictationPack.Metadata?
    let storedRecipes: [DictationRecipe]
    let merge: DictationPack.MergeResult

    init(pack: DictationPack, library: PackLibrary) {
        metadata = pack.metadata
        storedRecipes = library.recipes ?? []
        merge = library.merging(pack)
    }
}

struct PackLoadOutcome: Sendable {
    let preview: PackImportPreview?
    let errorMessage: String?
}

struct PackSaveOutcome: Sendable {
    let saved: Bool
    let message: String?
}

extension DictationFeature {
    var hasExportablePack: Bool {
        hasExportableDictionary || !textSettings.customRecipes.isEmpty
    }

    func currentPackExportSnapshot() -> PackExportSnapshot {
        let library = currentPackLibrary()
        let vocabulary = uniqueVocabularyTerms(DictationVocabularyNormalizer.parse(library.vocabulary))
        let replacements = library.replacements.map(DictationTextRules.canonical) ?? []
        let recipes = library.recipes ?? []
        // The codec decides what a pack can hold, so an entry the sheet offers is never dropped later.
        let packableRecipes = DictationPack(vocabulary: [], replacements: [], recipes: recipes).recipes

        return PackExportSnapshot(
            vocabulary: vocabulary,
            replacements: replacements,
            recipes: recipes,
            replacementsUnreadable: library.replacements == nil,
            recipesUnreadable: library.recipes == nil,
            unsupportedTerms: Set(vocabulary.filter {
                DictationPack(vocabulary: [$0], replacements: []).vocabulary.isEmpty
            }),
            unsupportedTriggers: Set(replacements.filter {
                DictationPack(vocabulary: [], replacements: [$0]).replacements.isEmpty
            }.map(\.trigger)),
            unsupportedRecipeIDs: Set(recipes.map(\.id)).subtracting(packableRecipes.map(\.id)))
    }

    func currentPackLibrary() -> PackLibrary {
        PackLibrary(
            vocabulary: defaults.string(forKey: DictationController.vocabularyKey) ?? "",
            replacements: DictationTextPreferences.storedReplacements(in: defaults),
            recipes: try? DictationTextPreferences.loadRecipes(in: defaults))
    }

    func choosePackImportFile() async -> PackLoadOutcome? {
        guard let window = transferSheetWindow else {
            return PackLoadOutcome(preview: nil, errorMessage: L10n.text("Open Settings to import a pack."))
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let directory = packPickerDirectory { panel.directoryURL = directory }
        guard await panel.beginSheetModal(for: window) == .OK, !Task.isCancelled, let url = panel.url else {
            return nil
        }
        return await loadPackPreview(from: url)
    }

    func loadPackPreview(from url: URL) async -> PackLoadOutcome {
        let library = currentPackLibrary()
        do {
            let preview = try await Task.detached(priority: .userInitiated) { () throws -> PackImportPreview? in
                let data = try Self.readBoundedRegularFile(at: url, maximumBytes: DictationPack.maximumBytes)
                return data.isEmpty ? nil : PackImportPreview(pack: try DictationPack.decode(data), library: library)
            }.value
            guard !Task.isCancelled else { return PackLoadOutcome(preview: nil, errorMessage: nil) }
            guard let preview else {
                return PackLoadOutcome(preview: nil, errorMessage: L10n.text("That pack file is empty."))
            }
            return PackLoadOutcome(preview: preview, errorMessage: nil)
        } catch let failure as DictationPack.Failure {
            return PackLoadOutcome(preview: nil, errorMessage: Self.packErrorMessage(failure))
        } catch {
            return PackLoadOutcome(preview: nil, errorMessage: L10n.text("Could not read that pack file."))
        }
    }

    /// Merges only the chosen entries, into what is saved now.
    func applyPackImport(preview: PackImportPreview, selection: PackSelection) -> String {
        let offered = preview.merge
        let merged = currentPackLibrary().merging(DictationPack(
            vocabulary: offered.newVocabulary.filter(selection.vocabulary.contains),
            replacements: offered.newReplacements.filter { selection.replacements.contains($0.trigger) },
            // A deleted recipe leaves its ID in the text settings, so an ID from a file could switch this one on.
            recipes: offered.newRecipes.filter { selection.recipeIDs.contains($0.id) }.map {
                DictationRecipe(id: UUID().uuidString, name: $0.name, instruction: $0.instruction)
            }))

        var updates: [String: Any] = [:]
        if merged.importedVocabularyCount > 0 {
            updates[DictationController.vocabularyKey] = merged.vocabulary
        }
        if merged.importedReplacementCount > 0 {
            updates[DictationController.replacementsKey] = DictationTextRules.encode(merged.replacements)
        }
        if merged.importedRecipeCount > 0 {
            guard let encodedRecipes = try? DictationTextPreferences.encodeRecipes(merged.recipes) else {
                return L10n.text("Could not save the selected Polish Recipes.")
            }
            updates[DictationTextPreferences.recipesKey] = encodedRecipes
        }
        if !updates.isEmpty {
            store(updates)
            textSettingsIfCreated?.reload()
        }
        var skipped = offered.skipped
        skipped.vocabularyAtLimit = merged.skipped.vocabularyAtLimit
        skipped.replacementsAtLimit = merged.skipped.replacementsAtLimit
        skipped.recipesAtLimit = merged.skipped.recipesAtLimit
        skipped.replacementsUnreadable = skipped.replacementsUnreadable || merged.skipped.replacementsUnreadable
        skipped.recipesUnreadable = skipped.recipesUnreadable || merged.skipped.recipesUnreadable
        return Self.packImportStatusMessage(
            imported: merged.importedVocabularyCount + merged.importedReplacementCount + merged.importedRecipeCount,
            skipped: skipped, existingRecipeIDConflicts: offered.existingRecipeIDConflicts)
    }

    func presentPackSavePanel(
        metadata: DictationPack.Metadata?, selection: PackSelection, from snapshot: PackExportSnapshot,
        for window: NSWindow?
    ) async -> PackSaveOutcome {
        do {
            _ = try metadata?.validated()
        } catch {
            return PackSaveOutcome(saved: false, message: L10n.text("Check the pack details and try again."))
        }
        guard let targetWindow = window else {
            return PackSaveOutcome(saved: false, message: L10n.text("Open Settings to export a pack."))
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "secreteo-pack.json"
        if let directory = packPickerDirectory { panel.directoryURL = directory }
        guard await panel.beginSheetModal(for: targetWindow) == .OK, !Task.isCancelled, let url = panel.url else {
            return PackSaveOutcome(saved: false, message: nil)
        }
        return await exportPack(metadata: metadata, selection: selection, from: snapshot, to: url)
    }

    /// Writes the values the sheet showed, not what a sync may have saved since.
    func exportPack(
        metadata: DictationPack.Metadata?, selection: PackSelection, from snapshot: PackExportSnapshot, to url: URL
    ) async -> PackSaveOutcome {
        let terms = snapshot.vocabulary.filter { selection.vocabulary.contains($0) }
        let rules = snapshot.replacements.filter { selection.replacements.contains($0.trigger) }
        let recipes = snapshot.recipes.filter { selection.recipeIDs.contains($0.id) }
        guard !terms.isEmpty || !rules.isEmpty || !recipes.isEmpty else {
            return PackSaveOutcome(saved: false, message: L10n.text("Select at least one item to export."))
        }
        let pack = DictationPack(metadata: metadata, vocabulary: terms, replacements: rules, recipes: recipes)
        guard pack.vocabulary.count == terms.count, pack.replacements.count == rules.count,
              pack.recipes.count == recipes.count else {
            return PackSaveOutcome(saved: false, message: L10n.text("Could not export the pack."))
        }
        do {
            try await Task.detached(priority: .userInitiated) {
                try Self.writeOwnerOnly(pack.encode(), to: url)
            }.value
            guard !Task.isCancelled else { return PackSaveOutcome(saved: false, message: nil) }
            return PackSaveOutcome(saved: true, message: L10n.text("Pack exported."))
        } catch DictationPack.Failure.tooLarge {
            return PackSaveOutcome(saved: false, message: L10n.text("That pack file is too large."))
        } catch DictationPack.Failure.invalidFormat {
            return PackSaveOutcome(saved: false, message: L10n.text("Check the pack details and try again."))
        } catch {
            return PackSaveOutcome(saved: false, message: L10n.text("Could not export the pack."))
        }
    }

    /// Stages the file in a private folder on the same volume, so it never has wider permissions.
    nonisolated private static func writeOwnerOnly(_ data: Data, to url: URL) throws {
        let files = FileManager.default
        let folder = try files.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { try? files.removeItem(at: folder) }
        let staged = folder.appendingPathComponent(url.lastPathComponent)
        guard files.createFile(atPath: staged.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        _ = try files.replaceItemAt(url, withItemAt: staged, options: .usingNewMetadataOnly)
    }

    private var packPickerDirectory: URL? {
        DictationPackPickerUITestFixture.directory(
            arguments: launchArguments,
            environment: ProcessInfo.processInfo.environment,
            usesTemporaryStore: usesTemporaryMeetingStore)
    }

    private func uniqueVocabularyTerms(_ terms: [String]) -> [String] {
        var seen = Set<String>()
        return terms.filter {
            seen.insert($0.precomposedStringWithCanonicalMapping.lowercased()).inserted
        }
    }

    private static func packErrorMessage(_ failure: DictationPack.Failure) -> String {
        switch failure {
        case .tooLarge: L10n.text("That pack file is too large.")
        case .unsupportedVersion: L10n.text("That pack file was created by a newer version of Secreteo.")
        case .empty: L10n.text("That pack file has no usable entries.")
        case .invalidFormat: L10n.text("Choose a valid pack JSON file.")
        }
    }

    private static func packImportStatusMessage(
        imported total: Int, skipped: DictationPack.Skipped, existingRecipeIDConflicts: Int
    ) -> String {
        var sentences = skipped.messages
        if existingRecipeIDConflicts > 0 {
            sentences.append(L10n.format("Kept yours (same ID): %d.", existingRecipeIDConflicts))
        }
        if total == 0 {
            return sentences.isEmpty
                ? L10n.text("Your library already has all of these entries.")
                : sentences.joined(separator: " ")
        }
        sentences.insert(
            total == 1
                ? L10n.text("Imported 1 pack entry.")
                : L10n.format("Imported %d pack entries.", total),
            at: 0)
        return sentences.joined(separator: " ")
    }
}

extension DictationPack.Skipped {
    var messages: [String] {
        var result: [String] = []
        if vocabularyAtLimit > 0 {
            result.append(L10n.format("Vocabulary full: %d not added.", vocabularyAtLimit))
        }
        if replacementsAtLimit > 0 {
            result.append(L10n.format("Text Replacements full: %d not added.", replacementsAtLimit))
        }
        if recipesAtLimit > 0 {
            result.append(L10n.format("Polish Recipes full: %d not added.", recipesAtLimit))
        }
        if replacementsUnreadable {
            result.append(L10n.text("Your saved Text Replacements could not be read, so none were added."))
        }
        if recipesUnreadable {
            result.append(L10n.text("Your saved Polish Recipes could not be read, so none were added."))
        }
        if tooLong > 0 {
            result.append(L10n.format("Too long: %d not added.", tooLong))
        }
        if unsafe > 0 {
            result.append(L10n.format("Hidden or control characters: %d not added.", unsafe))
        }
        if builtInRecipes > 0 {
            result.append(L10n.format("Built-in recipes skipped: %d.", builtInRecipes))
        }
        if invalidRecipes > 0 {
            result.append(L10n.format("Invalid recipes skipped: %d.", invalidRecipes))
        }
        return result
    }
}
