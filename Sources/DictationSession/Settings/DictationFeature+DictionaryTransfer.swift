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
        let (vocabulary, replacements) = storedDictionary()
        return DictationDictionaryBackup(vocabulary: vocabulary, replacements: replacements ?? [])
    }

    private func storedDictionary() -> (vocabulary: [String], replacements: [DictationReplacement]?) {
        (DictationVocabularyNormalizer.parse(defaults.string(forKey: DictationController.vocabularyKey) ?? ""),
         DictationTextPreferences.storedReplacements(in: defaults))
    }

    /// Exports Personal Vocabulary and Text Replacements to a user-selected JSON file.
    /// Returns a brief status message when an export completed or failed; nil if cancelled.
    func exportDictionary() async -> String? {
        guard storedDictionary().replacements != nil else { return Self.exportRefusal }
        guard !currentDictionaryBackup().isEmpty else { return nil }
        guard let window = transferSheetWindow else {
            return L10n.text("Open Settings to export your dictionary.")
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "secreteo-dictionary.json"
        guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return nil }
        return await exportDictionary(to: url)
    }

    private static var exportRefusal: String {
        L10n.text("Your saved Text Replacements could not be read, so the dictionary was not exported.")
    }

    /// Writes the backup and names how many entries exceeded the backup limits. Writes nothing while the
    /// saved replacements are unreadable, so a partial file never looks complete.
    func exportDictionary(to url: URL) async -> String {
        let (vocabulary, storedReplacements) = storedDictionary()
        guard let replacements = storedReplacements else { return Self.exportRefusal }
        let backup = DictationDictionaryBackup(vocabulary: vocabulary, replacements: replacements)
        do {
            let data = try backup.encode()
            try await Task.detached(priority: .userInitiated) {
                try data.write(to: url, options: .atomic)
            }.value
        } catch {
            return L10n.text("Could not export the dictionary.")
        }
        switch DictationDictionaryBackup.omittedCount(vocabulary: vocabulary, replacements: replacements) {
        case 0: return L10n.text("Dictionary exported.")
        case 1: return L10n.text("Dictionary exported. 1 entry exceeded the backup limits and was left out.")
        case let omitted:
            return L10n.format(
                "Dictionary exported. %d entries exceeded the backup limits and were left out.", omitted)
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
            let backup = try await Task.detached(priority: .userInitiated) { () throws -> DictationDictionaryBackup? in
                let data = try Self.readBoundedRegularFile(
                    at: url, maximumBytes: DictationDictionaryBackup.maximumBytes)
                return data.isEmpty ? nil : try DictationDictionaryBackup.decodeImport(data)
            }.value
            guard let backup else { return L10n.text("That dictionary file is empty.") }
            let merged = backup.merging(
                intoVocabulary: defaults.string(forKey: DictationController.vocabularyKey) ?? "",
                replacements: DictationTextPreferences.storedReplacements(in: defaults))
            var updates: [String: Any] = [:]
            if merged.importedVocabularyCount > 0 {
                updates[DictationController.vocabularyKey] = merged.vocabulary
            }
            if merged.importedReplacementCount > 0 {
                updates[DictationController.replacementsKey] = DictationTextRules.encode(merged.replacements)
            }
            if !updates.isEmpty { store(updates) }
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

    var transferSheetWindow: NSWindow? {
        NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: \.isVisible)
    }

    private static func importStatusMessage(for merged: DictationDictionaryBackup.MergeResult) -> String {
        let total = merged.importedVocabularyCount + merged.importedReplacementCount
        var sentences = merged.skipped.messages
        if total == 0 {
            return sentences.isEmpty
                ? L10n.text("Your dictionary already has all of these entries.") : sentences.joined(separator: " ")
        }
        sentences.insert(
            total == 1
                ? L10n.text("Imported 1 dictionary entry.") : L10n.format("Imported %d dictionary entries.", total),
            at: 0)
        return sentences.joined(separator: " ")
    }

    /// Resolves symlinks, then opens non-blocking and checks `S_ISREG` on the descriptor so pipes and devices are rejected.
    nonisolated static func readBoundedRegularFile(at url: URL, maximumBytes: Int) throws -> Data {
        let resolvedPath = url.resolvingSymlinksInPath().path
        let descriptor = Darwin.open(resolvedPath, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            if errno == ELOOP { throw DictationDictionaryBackup.Failure.invalidFormat }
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

extension DictationDictionaryBackup.Skipped {
    /// One sentence per reason. The count comes last, so each reads right for one and for many.
    var messages: [String] {
        var messages: [String] = []
        if vocabularyAtLimit > 0 {
            messages.append(L10n.format("Vocabulary full: %d not added.", vocabularyAtLimit))
        }
        if replacementsAtLimit > 0 {
            messages.append(L10n.format("Text Replacements full: %d not added.", replacementsAtLimit))
        }
        if replacementsUnreadable {
            messages.append(L10n.text("Your saved Text Replacements could not be read, so none were added."))
        }
        if tooLong > 0 {
            messages.append(L10n.format("Too long: %d not added.", tooLong))
        }
        return messages
    }
}
