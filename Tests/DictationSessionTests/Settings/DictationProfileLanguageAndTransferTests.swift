import DictationKit
import Foundation
import LiveSpeech
import Testing
@testable import DictationSession

@MainActor
struct DictationProfileLanguageAndTransferTests {
    @Test
    func applicationProfilePersistsLanguageOverrideAndFeedsSessionSnapshot() async throws {
        let suite = "DictationProfileLanguageTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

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
        // Mutating global defaults mid-session must not alter the snapshotted session language.
        defaults.set("es", forKey: DictationController.languageKey)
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
    func legacyApplicationProfileJsonDecodesWithoutLanguageField() throws {
        let legacyJSON = #"[{"bundleIdentifier":"com.apple.Terminal","mode":"clean","preservesCodeTokens":true}]"#
        let profiles = try DictationTextPreferences.decodeProfiles(legacyJSON)
        #expect(profiles.count == 1)
        #expect(profiles[0].language == nil)
        #expect(profiles[0].keepsCodeTokens)
    }

    @Test
    func featureDictionaryImportMergesValidFilesHandlesSymlinksAndMapsErrors() async throws {
        let suite = "DictationDictionaryTransferTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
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
}
