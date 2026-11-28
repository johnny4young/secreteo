import AppKit
import Darwin
import DictationKit
import Foundation
import UniformTypeIdentifiers

extension DictationFeature {
    var hasExportableDictionary: Bool {
        _ = preferenceRevision
        return !currentDictionaryBackup().isEmpty
    }

    func currentDictionaryBackup() -> DictationDictionaryBackup {
        let vocabulary = DictationVocabularyNormalizer.parse(
            defaults.string(forKey: DictationController.vocabularyKey) ?? "")
        let replacements = DictationTextRules.decode(
            replacements: defaults.string(forKey: DictationController.replacementsKey) ?? "")
        return DictationDictionaryBackup(vocabulary: vocabulary, replacements: replacements)
    }

    /// Exports Personal Vocabulary and Text Replacements to a user-selected JSON file.
    /// Returns a brief status message when an export completed or failed; nil if cancelled.
    func exportDictionary() async -> String? {
        let backup = currentDictionaryBackup()
        guard !backup.isEmpty else { return nil }
        guard let window = transferSheetWindow else {
            return L10n.text("Open Settings to export your dictionary.")
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "secreteo-dictionary.json"
        guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return nil }
        do {
            let data = try backup.encode()
            try await Task.detached(priority: .userInitiated) {
                try data.write(to: url, options: .atomic)
            }.value
            return L10n.text("Dictionary exported.")
        } catch {
            return L10n.text("Could not export the dictionary.")
        }
    }

    /// Imports a versioned JSON dictionary and merges it into existing Vocabulary and Replacements.
    /// Returns a brief status message when an import completed or failed; nil if cancelled.
    func importDictionary() async -> String? {
        guard let window = transferSheetWindow else {
            return L10n.text("Open Settings to import a dictionary.")
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return nil }
        return await importDictionary(from: url)
    }

    /// Reads at most `maximumBytes + 1` bytes from a regular local file and merges valid rules.
    func importDictionary(from url: URL) async -> String {
        do {
            let data = try await Task.detached(priority: .userInitiated) {
                try Self.readBoundedRegularFile(at: url, maximumBytes: DictationDictionaryBackup.maximumBytes)
            }.value
            guard !data.isEmpty else { return L10n.text("That dictionary file is empty.") }
            let backup = try DictationDictionaryBackup.decode(data)
            let merged = backup.merging(
                intoVocabulary: defaults.string(forKey: DictationController.vocabularyKey) ?? "",
                replacements: DictationTextRules.decode(
                    replacements: defaults.string(forKey: DictationController.replacementsKey) ?? ""))
            store([
                DictationController.vocabularyKey: merged.vocabulary,
                DictationController.replacementsKey: DictationTextRules.encode(merged.replacements)
            ])
            return Self.importStatusMessage(for: merged)
        } catch DictationDictionaryBackup.Failure.tooLarge {
            return L10n.text("That dictionary file is too large.")
        } catch DictationDictionaryBackup.Failure.unsupportedVersion {
            return L10n.text("That dictionary file was created by a newer version of Secreteo.")
        } catch DictationDictionaryBackup.Failure.empty {
            return L10n.text("That dictionary file has no usable entries.")
        } catch DictationDictionaryBackup.Failure.invalidFormat {
            return L10n.text("Choose a valid dictionary JSON file.")
        } catch {
            return L10n.text("Could not read that dictionary file.")
        }
    }

    private var transferSheetWindow: NSWindow? {
        NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: \.isVisible)
    }

    private static func importStatusMessage(for merged: DictationDictionaryBackup.MergeResult) -> String {
        let total = merged.importedVocabularyCount + merged.importedReplacementCount
        let hitLimit = merged.skippedAtLimitCount > 0
        if total == 0 {
            return hitLimit
                ? L10n.text("Your dictionary is already full.")
                : L10n.text("Your dictionary already has all of these entries.")
        }
        if total == 1 {
            return hitLimit
                ? L10n.text("Imported 1 dictionary entry. Additional entries exceeded the limit.")
                : L10n.text("Imported 1 dictionary entry.")
        }
        return hitLimit
            ? L10n.format("Imported %d dictionary entries. Additional entries exceeded the limit.", total)
            : L10n.format("Imported %d dictionary entries.", total)
    }

    /// Opens non-blocking and validates `S_ISREG` on the open descriptor to follow symlinks without TOCTOU.
    nonisolated private static func readBoundedRegularFile(at url: URL, maximumBytes: Int) throws -> Data {
        let resolvedPath = url.resolvingSymlinksInPath().path
        let descriptor = Darwin.open(resolvedPath, O_RDONLY | O_NONBLOCK)
        guard descriptor >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            throw DictationDictionaryBackup.Failure.invalidFormat
        }
        if info.st_size > Int64(maximumBytes) {
            throw DictationDictionaryBackup.Failure.tooLarge
        }
        return try handle.read(upToCount: maximumBytes + 1) ?? Data()
    }
}
