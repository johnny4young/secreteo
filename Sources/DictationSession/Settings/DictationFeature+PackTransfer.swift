import AppKit
import Darwin
import DictationKit
import Foundation
import UniformTypeIdentifiers

struct PackExportSnapshot: Equatable, Sendable {
    let vocabulary: [String]
    let replacements: [DictationReplacement]
    let recipes: [DictationRecipe]
    let replacementsUnreadable: Bool
    let recipesUnreadable: Bool
    let overlongVocabularyTerms: Set<String>
    let overlongReplacementTriggers: Set<String>
    let overlongRecipeIDs: Set<String>

    var hasReadableItems: Bool {
        !vocabulary.isEmpty || !replacements.isEmpty || !recipes.isEmpty
    }
}

struct PackExportSelection: Equatable, Sendable {
    var vocabulary: Set<String>
    var replacements: Set<String>
    var recipeIDs: Set<String>
    var includeUnreadable: Bool

    init(
        vocabulary: Set<String> = [],
        replacements: Set<String> = [],
        recipeIDs: Set<String> = [],
        includeUnreadable: Bool = false
    ) {
        self.vocabulary = vocabulary
        self.replacements = replacements
        self.recipeIDs = recipeIDs
        self.includeUnreadable = includeUnreadable
    }
}

struct PackImportPreview: Identifiable, Equatable, Sendable {
    let id = UUID()
    let pack: DictationPack
    let storedRecipes: [DictationRecipe]
    let merge: DictationPack.MergeResult
}

struct PackImportSelection: Equatable, Sendable {
    var vocabulary: Set<String>
    var replacements: Set<String>
    var recipeIDs: Set<String>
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
        _ = preferenceRevision
        _ = textSettingsIfCreated?.customRecipes
        _ = textSettingsIfCreated?.hasInvalidRecipes
        return currentPackExportSnapshot().hasReadableItems
    }

    func currentPackExportSnapshot() -> PackExportSnapshot {
        let vocabulary = uniqueVocabularyTerms(
            DictationVocabularyNormalizer.parse(defaults.string(forKey: DictationController.vocabularyKey) ?? ""))
        let storedReplacements = DictationTextPreferences.storedReplacements(in: defaults)
        let replacements = storedReplacements.map(DictationTextRules.canonical) ?? []
        let storedRecipes = try? DictationTextPreferences.loadRecipes(in: defaults)
        let recipes = storedRecipes ?? []

        let overlongTerms = Set(vocabulary.filter {
            DictationDictionaryBackup(vocabulary: [$0], replacements: []).vocabulary.isEmpty
        })
        let overlongTriggers = Set(replacements.filter {
            DictationDictionaryBackup(vocabulary: [], replacements: [$0]).replacements.isEmpty
        }.map(\.trigger))
        let overlongRecipes = Set(recipes.filter { !$0.isValid || $0.isBuiltIn }.map(\.id))

        return PackExportSnapshot(
            vocabulary: vocabulary,
            replacements: replacements,
            recipes: recipes,
            replacementsUnreadable: storedReplacements == nil,
            recipesUnreadable: storedRecipes == nil,
            overlongVocabularyTerms: overlongTerms,
            overlongReplacementTriggers: overlongTriggers,
            overlongRecipeIDs: overlongRecipes)
    }

    func makePackImportPreview(for pack: DictationPack) -> PackImportPreview {
        let storedVocabulary = defaults.string(forKey: DictationController.vocabularyKey) ?? ""
        let storedReplacements = DictationTextPreferences.storedReplacements(in: defaults)
        let storedRecipes = try? DictationTextPreferences.loadRecipes(in: defaults)
        let merge = pack.merging(
            intoVocabulary: storedVocabulary,
            replacements: storedReplacements,
            recipes: storedRecipes)
        return PackImportPreview(pack: pack, storedRecipes: storedRecipes ?? [], merge: merge)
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
        let storedVocabulary = defaults.string(forKey: DictationController.vocabularyKey) ?? ""
        let storedReplacements = DictationTextPreferences.storedReplacements(in: defaults)
        let storedRecipes = try? DictationTextPreferences.loadRecipes(in: defaults)
        do {
            let preview = try await Task.detached(priority: .userInitiated) { () throws -> PackImportPreview? in
                let data = try Self.readBoundedRegularFile(at: url, maximumBytes: DictationPack.maximumBytes)
                guard !data.isEmpty else { return nil }
                let pack = try DictationPack.decode(data)
                let merge = pack.merging(
                    intoVocabulary: storedVocabulary,
                    replacements: storedReplacements,
                    recipes: storedRecipes)
                return PackImportPreview(pack: pack, storedRecipes: storedRecipes ?? [], merge: merge)
            }.value
            guard !Task.isCancelled else { return PackLoadOutcome(preview: nil, errorMessage: nil) }
            guard let preview else {
                return PackLoadOutcome(preview: nil, errorMessage: L10n.text("That pack file is empty."))
            }
            return PackLoadOutcome(preview: preview, errorMessage: nil)
        } catch let failure as DictationPack.Failure {
            return PackLoadOutcome(preview: nil, errorMessage: Self.packErrorMessage(failure))
        } catch let failure as DictationDictionaryBackup.Failure {
            return PackLoadOutcome(preview: nil, errorMessage: Self.packErrorMessage(failure))
        } catch {
            return PackLoadOutcome(preview: nil, errorMessage: L10n.text("Could not read that pack file."))
        }
    }

    func applyPackImport(preview: PackImportPreview, selection: PackImportSelection) -> String {
        let liveVocabulary = defaults.string(forKey: DictationController.vocabularyKey) ?? ""
        let liveReplacements = DictationTextPreferences.storedReplacements(in: defaults)
        let liveRecipes = try? DictationTextPreferences.loadRecipes(in: defaults)
        let merged = preview.pack.merging(
            intoVocabulary: liveVocabulary,
            replacements: liveReplacements,
            recipes: liveRecipes,
            selectedVocabulary: selection.vocabulary,
            selectedReplacements: selection.replacements,
            selectedRecipeIDs: selection.recipeIDs)

        var updates: [String: Any] = [:]
        if merged.importedVocabularyCount > 0 {
            updates[DictationController.vocabularyKey] = merged.vocabulary
        }
        if merged.importedReplacementCount > 0 {
            guard let encodedRules = try? DictationTextRules.encodeStrict(merged.replacements) else {
                return L10n.text("Could not save the selected Text Replacements.")
            }
            updates[DictationController.replacementsKey] = encodedRules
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
        return Self.packImportStatusMessage(for: merged)
    }

    func presentPackSavePanel(
        metadata: DictationPack.Metadata?, selection: PackExportSelection, for window: NSWindow?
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
        return await writePack(metadata: metadata, selection: selection, to: url)
    }

    func exportPack(
        metadata: DictationPack.Metadata?, selection: PackExportSelection, to url: URL
    ) async -> String {
        await writePack(metadata: metadata, selection: selection, to: url).message
            ?? L10n.text("Could not export the pack.")
    }

    private func writePack(
        metadata: DictationPack.Metadata?, selection: PackExportSelection, to url: URL
    ) async -> PackSaveOutcome {
        let snapshot = currentPackExportSnapshot()
        if selection.includeUnreadable
            || (snapshot.replacementsUnreadable && !selection.replacements.isEmpty)
            || (snapshot.recipesUnreadable && !selection.recipeIDs.isEmpty) {
            return PackSaveOutcome(
                saved: false,
                message: L10n.text("One of the selected sections could not be read, so the pack was not exported."))
        }
        let chosenVocabulary = snapshot.vocabulary.filter {
            selection.vocabulary.contains($0) && !snapshot.overlongVocabularyTerms.contains($0)
        }
        let chosenReplacements = snapshot.replacements.filter {
            selection.replacements.contains($0.trigger)
                && !snapshot.overlongReplacementTriggers.contains($0.trigger)
        }
        let chosenRecipes = snapshot.recipes.filter {
            selection.recipeIDs.contains($0.id) && !snapshot.overlongRecipeIDs.contains($0.id)
        }
        let pack = DictationPack(
            metadata: metadata,
            vocabulary: chosenVocabulary,
            replacements: chosenReplacements,
            recipes: chosenRecipes)
        guard !pack.vocabulary.isEmpty || !pack.replacements.isEmpty || !pack.recipes.isEmpty else {
            return PackSaveOutcome(saved: false, message: L10n.text("Select at least one item to export."))
        }
        do {
            try await Task.detached(priority: .userInitiated) {
                let data = try pack.encode()
                try Self.writePrivateAtomicFile(data, to: url)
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

    /// Writes owner-only (`0o600`) bytes via a short sibling temp file, `fsync`, and atomic `rename`.
    nonisolated private static func writePrivateAtomicFile(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        let template = directory.appendingPathComponent(".secreteo-pack-XXXXXX").path
        var buffer = Array(template.utf8CString)
        let descriptor = buffer.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress) }
        guard descriptor >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard let tempPath = String(bytes: buffer.dropLast().map { UInt8(bitPattern: $0) }, encoding: .utf8) else {
            Darwin.close(descriptor)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL))
        }
        var closed = false
        var renamed = false
        defer {
            if !closed { Darwin.close(descriptor) }
            if !renamed { Darwin.unlink(tempPath) }
        }
        guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0,
              fchmod(descriptor, S_IRUSR | S_IWUSR) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var written = 0
            while written < rawBuffer.count {
                let count = Darwin.write(descriptor, base.advanced(by: written), rawBuffer.count - written)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
                written += count
            }
        }
        guard fsync(descriptor) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard Darwin.close(descriptor) == 0 else {
            closed = true
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        closed = true
        guard Darwin.rename(tempPath, url.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        renamed = true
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

    private static func packErrorMessage(_ failure: DictationDictionaryBackup.Failure) -> String {
        switch failure {
        case .tooLarge: L10n.text("That pack file is too large.")
        case .unsupportedVersion: L10n.text("That pack file was created by a newer version of Secreteo.")
        case .empty: L10n.text("That pack file has no usable entries.")
        case .invalidFormat: L10n.text("Choose a valid pack JSON file.")
        }
    }

    private static func packImportStatusMessage(for merged: DictationPack.MergeResult) -> String {
        let total = merged.importedVocabularyCount + merged.importedReplacementCount + merged.importedRecipeCount
        var sentences = merged.skipped.messages
        if merged.existingRecipeIDConflicts > 0 {
            sentences.append(L10n.format("Kept yours (same ID): %d.", merged.existingRecipeIDConflicts))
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
        if builtInRecipes > 0 {
            result.append(L10n.format("Built-in recipes skipped: %d.", builtInRecipes))
        }
        if invalidRecipes > 0 {
            result.append(L10n.format("Invalid recipes skipped: %d.", invalidRecipes))
        }
        return result
    }
}
