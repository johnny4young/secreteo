import AppKit
import ApplicationServices
import DictationKit
import Foundation
import LiveSpeech
import Observation
import Synchronization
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
        #expect(Skipped(replacementsUnreadable: true).messages == [
            "Your saved Text Replacements could not be read, so none were added."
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

    @Test
    func dictionaryTransferProtectsUnreadableStoredReplacementsAndRefusesExport() async throws {
        let suite = ScratchDefaults("DictationUnreadableTransferTests")
        defer { suite.remove() }
        let defaults = suite.defaults
        let feature = try DictationFeature(usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: defaults)
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rulesOnlyURL = tempDir.appendingPathComponent("rules-only.json")
        try DictationDictionaryBackup(
            vocabulary: [], replacements: [DictationReplacement(trigger: "sig", replacement: "Signature")]
        ).encode().write(to: rulesOnlyURL)
        let mixedURL = tempDir.appendingPathComponent("mixed.json")
        try DictationDictionaryBackup(
            vocabulary: ["FastAPI"],
            replacements: [DictationReplacement(trigger: "sig", replacement: "Signature")]
        ).encode().write(to: mixedURL)
        let exportURL = tempDir.appendingPathComponent("export.json")

        let unreadableValues: [Any] = [
            #"[{"trigger":"a","replacement":"b"},{"trigger":"c"}]"#,
            ["sig"]
        ]
        for raw in unreadableValues {
            defaults.setVolatileDomain([:], forName: UserDefaults.argumentDomain)
            defaults.removeObject(forKey: DictationController.vocabularyKey)
            defaults.set(raw, forKey: DictationController.replacementsKey)
            let rulesStatus = await feature.importDictionary(from: rulesOnlyURL)
            #expect(rulesStatus == "Your saved Text Replacements could not be read, so none were added.")
            #expect((defaults.object(forKey: DictationController.replacementsKey) as AnyObject).isEqual(raw))

            let mixedStatus = await feature.importDictionary(from: mixedURL)
            #expect(mixedStatus
                == "Imported 1 dictionary entry. Your saved Text Replacements could not be read, so none were added.")
            #expect(feature.customVocabularyTerms == ["FastAPI"])
            #expect((defaults.object(forKey: DictationController.replacementsKey) as AnyObject).isEqual(raw))

            let exportStatus = await feature.exportDictionary(to: exportURL)
            #expect(exportStatus
                == "Your saved Text Replacements could not be read, so the dictionary was not exported.")
            #expect(!FileManager.default.fileExists(atPath: exportURL.path))
            #expect((defaults.object(forKey: DictationController.replacementsKey) as AnyObject).isEqual(raw))
        }
    }

    @Test
    func nonStringPlistValuesForRecipesAndProfilesAreMarkedInvalid() {
        let suite = ScratchDefaults("DictationNonStringListsTests")
        defer { suite.remove() }
        let defaults = suite.defaults
        defaults.set(["not-a-json-string"], forKey: DictationTextPreferences.recipesKey)
        defaults.set(["not-a-json-string"], forKey: DictationTextPreferences.profilesKey)
        let model = DictationTextSettingsModel(defaults: defaults, temporary: false)
        #expect(model.hasInvalidRecipes)
        #expect(model.hasInvalidProfiles)

        defaults.set("[]", forKey: DictationTextPreferences.profilesKey)
        defaults.set(["not-a-json-string"], forKey: DictationTextPreferences.websiteProfilesKey)
        model.reload()
        #expect(model.hasInvalidProfiles)
        #expect(throws: DictationTextPreferences.ProfileFailure.invalid) {
            _ = try DictationTextPreferences.loadRecipes(in: defaults)
        }
        #expect(throws: DictationTextPreferences.ProfileFailure.invalid) {
            _ = try DictationTextPreferences.loadProfiles(in: defaults)
        }
    }

    @Test
    func updateReplacementsPreservesLiveWritesRefusesUnreadableAndRecoversAfterReset() throws {
        let suite = ScratchDefaults("DictationUpdateReplacementsTests")
        defer { suite.remove() }
        let defaults = suite.defaults
        defaults.set("not json", forKey: DictationController.replacementsKey)
        let feature = try DictationFeature(usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: defaults)

        #expect(feature.storedReplacements == nil)
        #expect(!feature.updateReplacements { $0 + [DictationReplacement(trigger: "sig", replacement: "Signature")] })
        #expect(defaults.string(forKey: DictationController.replacementsKey) == "not json")

        feature.resetReplacements()
        #expect(feature.storedReplacements == [])
        #expect(defaults.string(forKey: DictationController.replacementsKey) == "[]")

        // Simulate a rule learned from the dictation strip before the Settings add runs.
        let external = DictationReplacement(trigger: "friday", replacement: "monday")
        DictationTextPreferences.store(
            DictationTextRules.encode([external]), forKey: DictationController.replacementsKey,
            in: defaults, temporary: true)

        #expect(!feature.updateReplacements { _ in nil })
        let added = DictationReplacement(trigger: "sig", replacement: "Signature")
        #expect(feature.updateReplacements { $0 + [added] })
        #expect(feature.storedReplacements == [external, added])
    }

    @Test
    func resetKeepsAListRepairedWhileTheNoticeWasOpen() throws {
        let suite = ScratchDefaults("DictationResetRepairedListTests")
        defer { suite.remove() }
        suite.defaults.set("not json", forKey: DictationController.replacementsKey)
        let feature = try DictationFeature(
            usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: suite.defaults)
        #expect(feature.storedReplacements == nil)

        let repaired = DictationReplacement(trigger: "sig", replacement: "Signature")
        suite.defaults.set(DictationTextRules.encode([repaired]), forKey: DictationController.replacementsKey)
        let revision = feature.preferenceRevision
        feature.resetReplacements()

        #expect(feature.storedReplacements == [repaired])
        #expect(feature.preferenceRevision == revision + 1, "Settings must show the repaired list")
    }

    @Test
    func settingsRereadsReplacementsOnRefocusAndAfterARefusedWrite() throws {
        let suite = ScratchDefaults("DictationUnreadableInvalidationTests")
        defer { suite.remove() }
        let feature = try DictationFeature(
            usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: suite.defaults)
        func rereads(after change: () -> Void) -> Bool {
            let changed = Mutex(false)
            withObservationTracking {
                _ = feature.storedReplacements
            } onChange: {
                changed.withLock { $0 = true }
            }
            change()
            return changed.withLock { $0 }
        }

        #expect(rereads { feature.settingsActivations += 1 })

        suite.defaults.set("not json", forKey: DictationController.replacementsKey)
        #expect(rereads { feature.updateReplacements { $0 } })
    }
    @Test
    func aRefusedExportWritesNothingAndWorksAgainAfterTheReset() async throws {
        let refusal = "Your saved Text Replacements could not be read, so the dictionary was not exported."
        let suite = ScratchDefaults("DictationRefusedExportTests")
        defer { suite.remove() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let earlier = directory.appendingPathComponent("earlier.json")
        try Data("earlier backup".utf8).write(to: earlier)
        suite.defaults.set("Secreteo", forKey: DictationController.vocabularyKey)
        suite.defaults.set("not json", forKey: DictationController.replacementsKey)
        let feature = try DictationFeature(
            usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: suite.defaults)

        #expect(await feature.exportDictionary() == refusal, "Refused before asking where to save")
        #expect(await feature.exportDictionary(to: earlier) == refusal)
        #expect(try Data(contentsOf: earlier) == Data("earlier backup".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["earlier.json"])
        #expect(suite.defaults.string(forKey: DictationController.replacementsKey) == "not json")

        feature.resetReplacements()
        #expect(await feature.exportDictionary(to: earlier) == "Dictionary exported.")
        #expect(try DictationDictionaryBackup.decode(Data(contentsOf: earlier)).vocabulary == ["Secreteo"])
    }

    @Test
    func profilePersistsInsertMethodAndPressReturnAcrossModeAndAppReselect() {
        let suite = ScratchDefaults("DictationProfileDeliveryTests")
        defer { suite.remove() }
        let defaults = suite.defaults

        let model = DictationTextSettingsModel(defaults: defaults, temporary: false)
        model.setProfile(bundleIdentifier: "com.tinyspeck.slackmacgap", mode: .clean)
        model.setProfile(bundleIdentifier: "com.tinyspeck.slackmacgap", insertMethod: .type)
        model.setProfile(bundleIdentifier: "com.tinyspeck.slackmacgap", pressReturnAfterInsert: true)

        // Updating mode/code toggle via the 4-parameter setter must preserve delivery fields.
        model.setProfile(
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            choice: DictationTextChoice(mode: .polish),
            preservesCodeTokens: true)
        let saved = model.profiles.first { $0.bundleIdentifier == "com.tinyspeck.slackmacgap" }
        #expect(saved?.insertMethod == .type)
        #expect(saved?.pressReturnAfterInsert == true)

        let snap = DictationTextPreferences.snapshot(
            in: defaults, bundleIdentifier: "com.tinyspeck.slackmacgap")
        #expect(snap.insertMethod == .type)
        #expect(snap.pressReturnAfterInsert == true)

        // Default `.paste` normalizes to nil, compares equal to nil, and is omitted from JSON.
        #expect(
            DictationApplicationTextProfile(bundleIdentifier: "com.apple.TextEdit", mode: .clean, insertMethod: .paste)
                == DictationApplicationTextProfile(bundleIdentifier: "com.apple.TextEdit", mode: .clean))
        model.setProfile(bundleIdentifier: "com.tinyspeck.slackmacgap", insertMethod: .paste)
        #expect(model.profiles.first { $0.bundleIdentifier == "com.tinyspeck.slackmacgap" }?.insertMethod == nil)
        let storedJSON = defaults.string(forKey: DictationTextPreferences.profilesKey) ?? ""
        #expect(!storedJSON.contains("insertMethod"))
    }

    @Test
    func unknownInsertMethodFallsBackToPasteWithoutDroppingProfiles() throws {
        let json = """
        [
          {"bundleIdentifier":"com.tinyspeck.slackmacgap","mode":"clean","insertMethod":"voice","pressReturnAfterInsert":"yes"},
          {"bundleIdentifier":"com.apple.TextEdit","mode":"literal","insertMethod":"type","pressReturnAfterInsert":true}
        ]
        """
        let profiles = try DictationTextPreferences.decodeProfiles(json)
        #expect(profiles.count == 2)
        let slack = try #require(profiles.first { $0.bundleIdentifier == "com.tinyspeck.slackmacgap" })
        let textEdit = try #require(profiles.first { $0.bundleIdentifier == "com.apple.TextEdit" })
        #expect(slack.effectiveInsertMethod == .paste)
        #expect(slack.pressesReturnAfterInsert == false)
        #expect(textEdit.effectiveInsertMethod == .type)
        #expect(textEdit.pressesReturnAfterInsert == true)
    }

    @Test
    func terminalProfileJSONForcesPressReturnOff() throws {
        let suite = ScratchDefaults("DictationTerminalReturnTests")
        defer { suite.remove() }
        let defaults = suite.defaults
        let json = """
        [
          {"bundleIdentifier":"com.apple.Terminal","domain":" . ","mode":"clean","insertMethod":"type","pressReturnAfterInsert":true},
          {"bundleIdentifier":"com.googlecode.iterm2","domain":"example.com","mode":"clean","insertMethod":"type","pressReturnAfterInsert":true}
        ]
        """
        let profiles = try DictationTextPreferences.decodeProfiles(json)
        let terminal = try #require(profiles.first { $0.bundleIdentifier == "com.apple.Terminal" })
        let iterm = try #require(profiles.first { $0.bundleIdentifier == "com.googlecode.iterm2" })
        #expect(terminal.domain == nil)
        #expect(terminal.pressReturnAfterInsert == nil)
        #expect(terminal.pressesReturnAfterInsert == false)
        #expect(iterm.pressReturnAfterInsert == nil)
        #expect(iterm.pressesReturnAfterInsert == false)

        defaults.set(json, forKey: DictationTextPreferences.profilesKey)
        let snap = DictationTextPreferences.snapshot(in: defaults, bundleIdentifier: "com.apple.Terminal")
        #expect(snap.insertMethod == .type)
        #expect(snap.pressReturnAfterInsert == false)

        let model = DictationTextSettingsModel(defaults: defaults, temporary: false)
        model.setProfile(bundleIdentifier: "com.apple.Terminal", pressReturnAfterInsert: true)
        model.setProfile(
            bundleIdentifier: "com.googlecode.iterm2", domain: "example.com", pressReturnAfterInsert: true)
        #expect(model.profiles.first { $0.bundleIdentifier == "com.apple.Terminal" }?.pressReturnAfterInsert == nil)
        #expect(model.profiles.first { $0.bundleIdentifier == "com.googlecode.iterm2" }?.pressReturnAfterInsert == nil)
    }

    @Test
    func browserDomainRuleOverridesInsertMethodAndReturnOnBothRoutes() {
        let suite = ScratchDefaults("DictationBrowserDeliveryTests")
        defer { suite.remove() }
        let defaults = suite.defaults
        let safari = "com.apple.Safari"
        let model = DictationTextSettingsModel(defaults: defaults, temporary: false)
        model.setProfile(bundleIdentifier: safari, mode: .clean)
        model.setProfile(bundleIdentifier: safari, insertMethod: .paste)
        model.setProfile(bundleIdentifier: safari, pressReturnAfterInsert: false)
        #expect(model.addDomainProfile(bundleIdentifier: safari, rawDomain: "app.slack.com"))
        model.setProfile(bundleIdentifier: safari, domain: "app.slack.com", insertMethod: .type)
        model.setProfile(bundleIdentifier: safari, domain: "app.slack.com", pressReturnAfterInsert: true)

        let baseSnap = DictationTextPreferences.snapshot(in: defaults, bundleIdentifier: safari)
        #expect(baseSnap.insertMethod == .paste)
        #expect(baseSnap.pressReturnAfterInsert == false)
        let slackSnap = DictationTextPreferences.snapshot(
            in: defaults, bundleIdentifier: safari, activeDomain: "app.slack.com")
        #expect(slackSnap.insertMethod == .type)
        #expect(slackSnap.pressReturnAfterInsert == true)

        var resolvedHosts: [String?] = []
        let board = NSPasteboard(name: .init("com.johnny4young.secreteo.policy-test." + UUID().uuidString))
        defer { board.releaseGlobally() }
        let resolver: @MainActor (String?, String?) -> (DictationInsertMethod, Bool) = { bundleID, host in
            resolvedHosts.append(host)
            let snap = DictationTextPreferences.snapshot(
                in: defaults, bundleIdentifier: bundleID, activeDomain: host)
            return (snap.insertMethod, snap.pressReturnAfterInsert)
        }
        let session = TextInserter.sessionDestination(for: .current, pasteboard: board, deliveryPolicy: resolver)
        session.applyResolvedDomain("app.slack.com")
        let pinned = TextInserter.pinnedDestination(
            for: .current, element: AXUIElementCreateSystemWide(), security: .regular,
            pasteboard: board, deliveryPolicy: resolver)
        pinned.applyResolvedDomain("app.slack.com")
        #expect(resolvedHosts == [nil, "app.slack.com", nil, "app.slack.com"])

        var regularTarget = TextInserter.Target(processID: 101, isTerminal: false, validate: { nil })
        TextInserter.applyDeliveryPolicy((.type, true), to: &regularTarget)
        #expect(regularTarget.insertMethod == .type)
        #expect(regularTarget.pressReturnAfterInsert == true)
        var terminalTarget = TextInserter.Target(processID: 101, isTerminal: true, validate: { nil })
        TextInserter.applyDeliveryPolicy((.type, true), to: &terminalTarget)
        #expect(terminalTarget.insertMethod == .type)
        #expect(terminalTarget.pressReturnAfterInsert == false)
    }
}
