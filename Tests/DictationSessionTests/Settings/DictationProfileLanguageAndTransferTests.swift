import DictationKit
import Foundation
import LiveSpeech
import Testing
@testable import DictationSession

@MainActor
@Suite(.serialized, .exclusiveArgumentDomain)
struct DictationProfileLanguageAndTransferTests {
    @Test
    func applicationProfilePersistsLanguageOverrideAndFeedsSessionSnapshot() async throws {
        let suite = ScratchDefaults("DictationProfileLanguageTests")
        defer { suite.remove() }
        let defaults = suite.defaults

        let model = DictationTextSettingsModel(defaults: defaults, temporary: false)
        model.setProfile(bundleIdentifier: "com.tinyspeck.slackmacgap", mode: .clean)
        model.setProfile(bundleIdentifier: "com.tinyspeck.slackmacgap", language: .english)
        model.setProfile(bundleIdentifier: "net.whatsapp.WhatsApp", mode: .clean)
        model.setProfile(bundleIdentifier: "net.whatsapp.WhatsApp", language: .spanish)

        // Mode/code updates must preserve the saved language override.
        model.setProfile(bundleIdentifier: "com.tinyspeck.slackmacgap", mode: .polish)
        let slackProfile = model.profiles.first { $0.bundleIdentifier == "com.tinyspeck.slackmacgap" }
        #expect(slackProfile?.language == .english)

        let slackSnapshot = DictationTextPreferences.snapshot(
            in: defaults, bundleIdentifier: "com.tinyspeck.slackmacgap")
        let whatsAppSnapshot = DictationTextPreferences.snapshot(
            in: defaults, bundleIdentifier: "net.whatsapp.WhatsApp")
        #expect(slackSnapshot.languageOverride == .english)
        #expect(whatsAppSnapshot.languageOverride == .spanish)

        let harness = DictationControllerHarness(text: "hola")
        defer { harness.controller.cancel() }
        var deps = harness.dependencies
        deps.defaults = defaults
        defaults.set("es", forKey: DictationController.languageKey)
        #expect(deps.resolvedLanguage(languageOverride: nil) == "es")
        #expect(deps.resolvedLanguage(languageOverride: .english) == "en")
        #expect(deps.resolvedLanguage(languageOverride: .automatic) == nil)

        // Apple Speech cannot run automatic: `.automatic` falls back to the concrete global language.
        defaults.set(LiveSpeechSelection.appleSpeech.rawValue, forKey: LiveSpeechSelection.dictationKey)
        #expect(deps.resolvedLanguage(languageOverride: .automatic) == "es")
        #expect(deps.resolvedLanguage(languageOverride: .english) == "en")

        // Session start snapshots the resolved per-app language for runtime acquisition, ASR, History, and Translation.
        var acquiredLanguage: String??
        var translatedSource: String??
        var savedRecord: DictationRecord?
        model.setProfile(bundleIdentifier: "com.tinyspeck.slackmacgap", mode: .clean)
        model.setProfile(bundleIdentifier: "com.tinyspeck.slackmacgap", translationTarget: .spanish)
        deps.captureDestination = {
            CapturedDictationDestination(
                name: "Slack", bundleIdentifier: "com.tinyspeck.slackmacgap", canRetry: true) { _ in .verified }
        }
        deps.acquireRuntimeForLanguage = { language in
            acquiredLanguage = language
            return try await harness.dependencies.acquireRuntime()
        }
        deps.translateDictation = { text, source, _ in
            translatedSource = source
            return .translated("translated \(text)")
        }
        deps.beginHistory = {
            { record in
                savedRecord = record
                return true
            }
        }

        harness.controller.toggle(using: deps)
        // Changing the profile mid-session must not alter the snapshotted session language.
        model.setProfile(bundleIdentifier: "com.tinyspeck.slackmacgap", language: .spanish)
        for _ in 0..<200 where harness.controller.partialText != "hola" {
            try await Task.sleep(for: .milliseconds(5))
        }
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: deps)
        for _ in 0..<200 where savedRecord == nil {
            try await Task.sleep(for: .milliseconds(5))
        }

        #expect(acquiredLanguage == .some("en"))
        #expect(harness.hints?.language == "en")
        #expect(translatedSource == .some("en"))
        #expect(savedRecord?.language == "en")

        // Clearing language returns the profile to following the global default.
        model.setProfile(bundleIdentifier: "com.tinyspeck.slackmacgap", language: nil)
        #expect(DictationTextPreferences.snapshot(
            in: defaults, bundleIdentifier: "com.tinyspeck.slackmacgap").languageOverride == nil)
    }

    @Test
    func unknownLanguageValueFallsBackWithoutDroppingProfiles() throws {
        let json = #"[{"bundleIdentifier":"com.apple.Terminal","mode":"clean","language":"pt"}]"#
        let profiles = try DictationTextPreferences.decodeProfiles(json)
        #expect(profiles.map(\.bundleIdentifier) == ["com.apple.Terminal"])
        #expect(profiles[0].language == nil)
    }

    @Test
    func exportReportsEntriesBeyondTheBackupLimits() async throws {
        let suite = ScratchDefaults("DictationDictionaryTransferTests")
        defer { suite.remove() }
        let defaults = suite.defaults
        defaults.set("FastAPI", forKey: DictationController.vocabularyKey)
        let feature = try DictationFeature(usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: defaults)
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let url = tempDir.appendingPathComponent("export.json")

        #expect(await feature.exportDictionary(to: url) == "Dictionary exported.")

        let long = String(repeating: "x", count: DictationDictionaryBackup.maximumReplacementCharacters + 1)
        defaults.set(DictationTextRules.encode([
            DictationReplacement(trigger: "sig", replacement: long),
            DictationReplacement(trigger: "sig2", replacement: long)
        ]), forKey: DictationController.replacementsKey)
        #expect(await feature.exportDictionary(to: url)
            == "Dictionary exported. 2 entries exceeded the backup limits and were left out.")
        let exported = try DictationDictionaryBackup.decode(Data(contentsOf: url))
        #expect(exported.vocabulary == ["FastAPI"])
        #expect(exported.replacements.isEmpty)
    }

    @Test
    func legacyApplicationProfileJsonDecodesWithoutLanguageField() throws {
        let legacyJSON = #"[{"bundleIdentifier":"com.apple.Terminal","mode":"clean","preservesCodeTokens":true}]"#
        let profiles = try DictationTextPreferences.decodeProfiles(legacyJSON)
        #expect(profiles.count == 1)
        #expect(profiles[0].language == nil)
        #expect(profiles[0].keepsCodeTokens)
    }

    @Test
    func featureDictionaryImportMergesValidFilesHandlesSymlinksAndMapsErrors() async throws {
        let suite = ScratchDefaults("DictationDictionaryTransferTests")
        defer { suite.remove() }
        let defaults = suite.defaults
        defaults.set("Secreteo, C++", forKey: DictationController.vocabularyKey)

        let feature = try DictationFeature(usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: defaults)
        #expect(feature.hasExportableDictionary)
        #expect(feature.currentDictionaryBackup().vocabulary == ["Secreteo", "C++"])

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let singleURL = tempDir.appendingPathComponent("single.json")
        try DictationDictionaryBackup(vocabulary: ["FastAPI"], replacements: []).encode().write(to: singleURL)
        #expect(await feature.importDictionary(from: singleURL) == "Imported 1 dictionary entry.")

        let goodURL = tempDir.appendingPathComponent("dict.json")
        let linkURL = tempDir.appendingPathComponent("dict-link.json")
        let backup = DictationDictionaryBackup(
            vocabulary: ["FastAPI", "Node.js"],
            replacements: [DictationReplacement(trigger: "fase API", replacement: "FastAPI")])
        try backup.encode().write(to: goodURL)
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: goodURL)

        let message = await feature.importDictionary(from: linkURL)
        #expect(message == "Imported 2 dictionary entries.")
        #expect(feature.customVocabularyTerms == ["Secreteo", "C++", "FastAPI", "Node.js"])
        let rules = DictationTextRules.decode(
            replacements: defaults.string(forKey: DictationController.replacementsKey) ?? "")
        #expect(rules == [DictationReplacement(trigger: "fase API", replacement: "FastAPI")])

        let secondPass = await feature.importDictionary(from: goodURL)
        #expect(secondPass == "Your dictionary already has all of these entries.")

        let hugeURL = tempDir.appendingPathComponent("huge.json")
        try Data(repeating: 0x20, count: DictationDictionaryBackup.maximumBytes + 10).write(to: hugeURL)
        #expect(await feature.importDictionary(from: hugeURL) == "That dictionary file is too large.")

        let futureURL = tempDir.appendingPathComponent("future.json")
        try Data(#"{"version":2,"vocabulary":["Secreteo"]}"#.utf8).write(to: futureURL)
        #expect(await feature.importDictionary(from: futureURL)
            == "That dictionary file was created by a newer version of Secreteo.")

        let zeroVersionURL = tempDir.appendingPathComponent("v0.json")
        try Data(#"{"version":0,"vocabulary":["Secreteo"]}"#.utf8).write(to: zeroVersionURL)
        #expect(await feature.importDictionary(from: zeroVersionURL) == "Choose a valid dictionary JSON file.")

        let badJSONURL = tempDir.appendingPathComponent("bad.json")
        try Data("not json".utf8).write(to: badJSONURL)
        #expect(await feature.importDictionary(from: badJSONURL) == "Choose a valid dictionary JSON file.")
    }

    @Test
    func vocabularyOnlyImportLeavesStoredReplacementsUntouched() async throws {
        let suite = ScratchDefaults("DictationDictionaryTransferTests")
        defer { suite.remove() }
        let defaults = suite.defaults
        let unreadable = #"[{"trigger":"sig""#
        defaults.set(unreadable, forKey: DictationController.replacementsKey)

        let feature = try DictationFeature(usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: defaults)
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let url = tempDir.appendingPathComponent("vocab.json")
        try DictationDictionaryBackup(vocabulary: ["FastAPI"], replacements: []).encode().write(to: url)
        #expect(await feature.importDictionary(from: url) == "Imported 1 dictionary entry.")
        #expect(defaults.string(forKey: DictationController.replacementsKey) == unreadable)
    }

    @Test
    func skippedEntriesNameTheirReason() {
        typealias Skipped = DictationDictionaryBackup.Skipped
        #expect(Skipped().messages == [])
        #expect(Skipped(vocabularyAtLimit: 1).messages == ["Vocabulary full: 1 not added."])
        #expect(Skipped(vocabularyAtLimit: 3, replacementsAtLimit: 1, tooLong: 3).messages == [
            "Vocabulary full: 3 not added.",
            "Text Replacements full: 1 not added.",
            "Too long: 3 not added."
        ])
    }

    @Test
    func dictionaryImportSaysWhichEntriesDidNotFitAndWhy() async throws {
        let suite = ScratchDefaults("DictationDictionaryTransferTests")
        defer { suite.remove() }
        let defaults = suite.defaults
        let feature = try DictationFeature(usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: defaults)
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let url = tempDir.appendingPathComponent("dict.json")
        let limit = DictationDictionaryBackup.maximumVocabularyTerms
        let long = String(repeating: "a", count: DictationDictionaryBackup.maximumVocabularyTermCharacters + 1)
        func importing(_ vocabulary: [String], into stored: [String]) async throws -> String {
            defaults.set(stored.joined(separator: ", "), forKey: DictationController.vocabularyKey)
            // The public initializer drops overlong terms, so the file is written by hand.
            try JSONSerialization.data(withJSONObject: ["version": 1, "vocabulary": vocabulary] as [String: Any])
                .write(to: url)
            return await feature.importDictionary(from: url)
        }

        #expect(try await importing(["Known", long], into: ["Known"]) == "Too long: 1 not added.")
        #expect(try await importing([long], into: []) == "Too long: 1 not added.")
        #expect(try await importing(["!!!"], into: []) == "That dictionary file has no usable entries.")
        let full = (1...limit).map { "Term\($0)" }
        #expect(try await importing(["New"], into: full) == "Vocabulary full: 1 not added.")
        #expect(try await importing(["New1", "New2", long], into: Array(full.dropLast()))
            == "Imported 1 dictionary entry. Vocabulary full: 1 not added. Too long: 1 not added.")
    }
}
