import DictationKit
import Foundation
import Synchronization
import Testing
import XCTest

@testable import DictationSession

@MainActor
final class PortavozPreferenceImportTests: XCTestCase {
    private func scratchDefaults() -> UserDefaults { scratchDefaults("PortavozPreferenceImportTests") }

    func testOnlyAllowedSettingsOfTheRightTypeAreOffered() throws {
        let portavoz: [String: Any] = [
            DictationController.languageKey: "es",
            DictationTextPreferences.modeKey: DictationTextMode.clean.rawValue,
            DictationSoundCue.defaultsKey: true,
            DictationController.defaultsKey: true,
            "dictationHotkeyKeyCode": 2,
            "dictationTranslationTarget": "en",
            "dictationLiveSpeechEngine": "parakeetUltra",
            "preferredInputUID": "usb-microphone",
            DictationCompactIndicator.defaultsKey: NSNumber(value: 1),
            DictationCorrections.defaultsKey: "yes",
            DictationAutoStop.pauseKey: 7.0,
        ]

        let gib: UInt64 = 1_024 * 1_024 * 1_024
        let found = PortavozPreferenceImport(
            portavoz: portavoz, current: scratchDefaults(), physicalMemory: 16 * gib)

        // Clean needs no write: the imported language makes Secreteo derive it, as Portavoz did.
        XCTAssertEqual(
            Set(found.values.keys),
            [DictationController.languageKey, DictationSoundCue.defaultsKey, DictationTextPreferences.translationKey])
        XCTAssertEqual(Set(found.changes.map(\.key)), Set(found.values.keys))

        let eightGiB = PortavozPreferenceImport(
            portavoz: portavoz, current: scratchDefaults(), physicalMemory: 8 * gib)
        XCTAssertEqual(eightGiB.values[LiveSpeechSelection.dictationKey] as? String, "parakeetUltra")
    }

    func testAValueSecreteoAlreadyUsesIsNotAChange() throws {
        let defaults = scratchDefaults()
        defaults.set("es", forKey: DictationController.languageKey)
        let portavoz: [String: Any] = [
            DictationController.languageKey: "es",
            DictationController.fillerFilterKey: true,
            DictationTextPreferences.modeKey: DictationTextMode.clean.rawValue,
        ]

        let found = PortavozPreferenceImport(portavoz: portavoz, current: defaults)

        XCTAssertEqual(found.changes, [], "Language matches, filler words default to on, and Secreteo already reads Clean")
    }

    func testAnUntouchedPortavozLeavesTheTextModeAlone() throws {
        let found = PortavozPreferenceImport(
            portavoz: [DictationSoundCue.defaultsKey: true], current: scratchDefaults())

        XCTAssertNil(found.values[DictationTextPreferences.modeKey])
    }

    func testOlderPortavozSettingsImportTheCleanModeTheyShowed() throws {
        let found = PortavozPreferenceImport(
            portavoz: [DictationController.defaultsKey: true], current: scratchDefaults())

        XCTAssertEqual(found.values[DictationTextPreferences.modeKey] as? String, DictationTextMode.clean.rawValue)
    }

    func testALiteralModeStaysLiteralWhenOlderKeysArrive() throws {
        let defaults = scratchDefaults()
        let portavoz: [String: Any] = [
            DictationTextPreferences.modeKey: DictationTextMode.literal.rawValue,
            DictationController.languageKey: "es",
        ]
        let found = PortavozPreferenceImport(portavoz: portavoz, current: defaults)

        for (key, value) in found.values { defaults.set(value, forKey: key) }

        XCTAssertEqual(DictationTextPreferences.globalMode(in: defaults), .literal)
        XCTAssertEqual(PortavozPreferenceImport(portavoz: portavoz, current: defaults).changes, [])
    }

    func testAPolishModeIsImportedNowThatSettingsShowsIt() throws {
        let found = PortavozPreferenceImport(
            portavoz: [DictationTextPreferences.modeKey: DictationTextMode.polish.rawValue], current: scratchDefaults())

        XCTAssertEqual(found.values[DictationTextPreferences.modeKey] as? String, DictationTextMode.polish.rawValue)
    }

    func testRecipesAreImportedOnlyWhenSecreteoCanReadThem() throws {
        let recipe = DictationRecipe(id: "custom-1", name: "Standup", instruction: "Write it as a standup note.")
        let readable = try DictationTextPreferences.encodeRecipes([recipe])
        let defaults = scratchDefaults()

        let found = PortavozPreferenceImport(
            portavoz: [DictationTextPreferences.recipesKey: readable, DictationTextPreferences.polishRecipeKey: "custom-1"],
            current: defaults)
        let unreadable = PortavozPreferenceImport(
            portavoz: [DictationTextPreferences.recipesKey: "not json", DictationTextPreferences.translationKey: "fr"],
            current: defaults)

        XCTAssertEqual(found.values[DictationTextPreferences.recipesKey] as? String, readable)
        XCTAssertEqual(found.values[DictationTextPreferences.polishRecipeKey] as? String, "custom-1")
        XCTAssertEqual(unreadable.changes, [])
    }

    func testApplicationProfilesAreImportedOnlyWhenSecreteoCanReadThem() throws {
        let readable = try DictationTextPreferences.encodeProfiles(
            [DictationApplicationTextProfile(bundleIdentifier: "com.example.notes", mode: .polish)])
        let defaults = scratchDefaults()

        let found = PortavozPreferenceImport(portavoz: [DictationTextPreferences.profilesKey: readable], current: defaults)
        let unreadable = PortavozPreferenceImport(
            portavoz: [DictationTextPreferences.profilesKey: #"[{"bundleIdentifier":"a b","mode":"clean"}]"#],
            current: defaults)

        XCTAssertEqual(found.values[DictationTextPreferences.profilesKey] as? String, readable)
        XCTAssertEqual(unreadable.changes, [])
    }

    func testAnUnreadableWebsiteKeyKeepsTheApplicationProfilesFromBeingReplaced() throws {
        let own = try DictationTextPreferences.encodeProfiles(
            [DictationApplicationTextProfile(bundleIdentifier: "com.example.terminal", mode: .literal)])
        let theirs = try DictationTextPreferences.encodeProfiles(
            [DictationApplicationTextProfile(bundleIdentifier: "com.example.notes", mode: .polish)])
        let defaults = scratchDefaults()
        defaults.set(own, forKey: DictationTextPreferences.profilesKey)
        defaults.set("not json", forKey: DictationTextPreferences.websiteProfilesKey)

        let found = PortavozPreferenceImport(portavoz: [DictationTextPreferences.profilesKey: theirs], current: defaults)

        XCTAssertNil(found.values[DictationTextPreferences.profilesKey])
    }

    func testRecipesNeverReplaceOnesWrittenInSecreteo() throws {
        let own = DictationRecipe(id: "own-1", name: "Mine", instruction: "Keep it short.")
        let theirs = DictationRecipe(id: "custom-1", name: "Standup", instruction: "Write it as a standup note.")
        let defaults = scratchDefaults()
        defaults.set(try DictationTextPreferences.encodeRecipes([own]), forKey: DictationTextPreferences.recipesKey)

        let found = PortavozPreferenceImport(
            portavoz: [DictationTextPreferences.recipesKey: try DictationTextPreferences.encodeRecipes([theirs])],
            current: defaults)

        XCTAssertEqual(found.changes, [])
    }

    func testProfilesNeverReplaceOnesSavedInSecreteo() throws {
        let own = DictationApplicationTextProfile(bundleIdentifier: "com.example.mail", mode: .clean)
        let theirs = DictationApplicationTextProfile(bundleIdentifier: "com.example.notes", mode: .polish)
        let defaults = scratchDefaults()
        defaults.set(try DictationTextPreferences.encodeProfiles([own]), forKey: DictationTextPreferences.profilesKey)

        let found = PortavozPreferenceImport(
            portavoz: [DictationTextPreferences.profilesKey: try DictationTextPreferences.encodeProfiles([theirs])],
            current: defaults)

        XCTAssertEqual(found.changes, [])
    }

    func testImportingTwiceChangesNothingTheSecondTime() throws {
        let defaults = scratchDefaults()
        // A disposable launch writes to the process-wide argument domain.
        addTeardownBlock { @MainActor in
            var domain = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
            for key in PortavozPreferenceImport.fixture.keys { domain.removeValue(forKey: key) }
            UserDefaults.standard.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
        }
        let feature = try DictationFeature(
            usesTemporaryStore: true, arguments: [], defaults: defaults,
            environment: .disposable(permissionsAreMissing: false, seedsPortavozPreferences: true))
        feature.refreshPortavozImport()
        let offered = try XCTUnwrap(feature.portavozImport).changes.count

        feature.importPortavozPreferences()

        XCTAssertEqual(offered, 3)
        XCTAssertNil(feature.portavozImport)
        XCTAssertEqual(defaults.string(forKey: DictationController.languageKey), "es")
        XCTAssertTrue(defaults.bool(forKey: DictationSoundCue.defaultsKey))
        XCTAssertNil(defaults.object(forKey: "dictationHotkeyKeyCode"))
        feature.refreshPortavozImport()
        XCTAssertNil(feature.portavozImport)
    }

    func testVocabularyImportMergesWithoutOverwritingAndIsIdempotent() throws {
        let defaults = scratchDefaults()
        defaults.set("Parakeet, Secreteo", forKey: DictationController.vocabularyKey)
        let portavoz: [String: Any] = [
            DictationController.vocabularyKey: "secreteo, Portavoz, Herdr"
        ]

        let first = PortavozPreferenceImport(portavoz: portavoz, current: defaults)
        XCTAssertEqual(first.changes.map(\.key), [DictationController.vocabularyKey])
        XCTAssertEqual(first.changes.first?.name, L10n.format("Vocabulary (add %d terms)", 2))
        XCTAssertEqual(
            first.values[DictationController.vocabularyKey] as? String,
            "Parakeet, Secreteo, Portavoz, Herdr")
        XCTAssertEqual(first.skipped, DictationDictionaryBackup.Skipped())

        for (key, value) in first.values { defaults.set(value, forKey: key) }
        let second = PortavozPreferenceImport(portavoz: portavoz, current: defaults)
        XCTAssertEqual(second.changes, [])
        XCTAssertTrue(second.values.isEmpty)
    }

    func testVocabularyMergeKeepsWordsThatDifferOnlyUnderFullCaseFolding() throws {
        let defaults = scratchDefaults()
        defaults.set("Masse, Maße", forKey: DictationController.vocabularyKey)
        let portavoz: [String: Any] = [DictationController.vocabularyKey: "Herdr, MASSE"]

        let found = PortavozPreferenceImport(portavoz: portavoz, current: defaults)

        XCTAssertEqual(found.values[DictationController.vocabularyKey] as? String, "Masse, Maße, Herdr")
    }

    func testEntriesLongerThanABackupHoldsAreCountedAsTooLong() throws {
        let defaults = scratchDefaults()
        let portavoz: [String: Any] = [
            DictationController.replacementsKey: DictationTextRules.encode([
                DictationReplacement(trigger: "sig", replacement: String(repeating: "a", count: 2_001))
            ]),
            DictationController.vocabularyKey: String(repeating: "b", count: 65)
        ]

        let found = PortavozPreferenceImport(portavoz: portavoz, current: defaults)

        XCTAssertNil(found.values[DictationController.replacementsKey])
        XCTAssertNil(found.values[DictationController.vocabularyKey])
        XCTAssertEqual(found.skipped, DictationDictionaryBackup.Skipped(tooLong: 2))
    }

    func testReplacementsImportMergesCaseInsensitivelyWithoutOverwritingExistingTriggers() throws {
        let defaults = scratchDefaults()
        let existing = [DictationReplacement(trigger: "secreteo", replacement: "Secreteo")]
        defaults.set(DictationTextRules.encode(existing), forKey: DictationController.replacementsKey)
        let portavoz: [String: Any] = [
            DictationController.replacementsKey: DictationTextRules.encode([
                DictationReplacement(trigger: "Secreteo", replacement: "Other"),
                DictationReplacement(trigger: "kognosus", replacement: "Cognosos")
            ])
        ]

        let first = PortavozPreferenceImport(portavoz: portavoz, current: defaults)
        XCTAssertEqual(first.changes.map(\.key), [DictationController.replacementsKey])
        XCTAssertEqual(first.changes.first?.name, L10n.text("Text Replacements (add 1 rule)"))
        let merged = DictationTextRules.decode(
            replacements: try XCTUnwrap(first.values[DictationController.replacementsKey] as? String))
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged.first { $0.trigger.lowercased() == "secreteo" }?.replacement, "Secreteo")
        XCTAssertEqual(merged.first { $0.trigger.lowercased() == "kognosus" }?.replacement, "Cognosos")

        for (key, value) in first.values { defaults.set(value, forKey: key) }
        XCTAssertEqual(PortavozPreferenceImport(portavoz: portavoz, current: defaults).changes, [])
    }

    func testVocabularyImportRespectsLimitAndReportsSkippedCountIdempotently() throws {
        let defaults = scratchDefaults()
        let limit = DictationDictionaryBackup.maximumVocabularyTerms
        let existing = (1..<limit).map { "Term\($0)" }.joined(separator: ", ")
        defaults.set(existing, forKey: DictationController.vocabularyKey)
        let portavoz: [String: Any] = [
            DictationController.vocabularyKey: "Term1, AlphaNew, BetaNew, GammaNew"
        ]

        let partial = PortavozPreferenceImport(portavoz: portavoz, current: defaults)
        XCTAssertEqual(partial.changes.map(\.key), [DictationController.vocabularyKey])
        XCTAssertEqual(partial.changes.first?.name, L10n.text("Vocabulary (add 1 term)"))
        XCTAssertEqual(partial.skipped, DictationDictionaryBackup.Skipped(vocabularyAtLimit: 2))
        let storedTerms = DictationVocabularyNormalizer.parse(
            try XCTUnwrap(partial.values[DictationController.vocabularyKey] as? String))
        XCTAssertEqual(storedTerms.count, limit)
        XCTAssertTrue(storedTerms.contains("AlphaNew"))
        XCTAssertFalse(storedTerms.contains("BetaNew"))

        for (key, value) in partial.values { defaults.set(value, forKey: key) }
        let atLimit = PortavozPreferenceImport(portavoz: portavoz, current: defaults)
        XCTAssertEqual(atLimit.changes, [])
        XCTAssertTrue(atLimit.values.isEmpty)
        XCTAssertEqual(atLimit.skipped, DictationDictionaryBackup.Skipped(vocabularyAtLimit: 2))
    }

    func testVocabularyAndReplacementsDeduplicateAcrossUnicodeNormalizationForms() throws {
        let defaults = scratchDefaults()
        defaults.set("cafe\u{0301}", forKey: DictationController.vocabularyKey)
        defaults.set(
            DictationTextRules.encode([DictationReplacement(trigger: "cafe\u{0301}", replacement: "LocalCafé")]),
            forKey: DictationController.replacementsKey)
        let portavoz: [String: Any] = [
            DictationController.vocabularyKey: "Café, Secreteo",
            DictationController.replacementsKey: DictationTextRules.encode([
                DictationReplacement(trigger: "CAFÉ", replacement: "Other"),
                DictationReplacement(trigger: "portavoz", replacement: "Portavoz")
            ])
        ]

        let found = PortavozPreferenceImport(portavoz: portavoz, current: defaults)
        XCTAssertEqual(
            found.values[DictationController.vocabularyKey] as? String,
            "cafe\u{0301}, Secreteo")
        let rules = DictationTextRules.decode(
            replacements: try XCTUnwrap(found.values[DictationController.replacementsKey] as? String))
        XCTAssertEqual(rules.count, 2)
        XCTAssertTrue(rules.contains { $0.replacement == "LocalCafé" })
        XCTAssertTrue(rules.contains { $0.replacement == "Portavoz" })
    }

    func testReplacementsImportRespectsLimitAndReportsSkippedCount() throws {
        let defaults = scratchDefaults()
        let limit = DictationDictionaryBackup.maximumReplacements
        let existing = (1..<limit).map { DictationReplacement(trigger: "t\($0)", replacement: "r\($0)") }
        defaults.set(DictationTextRules.encode(existing), forKey: DictationController.replacementsKey)
        let portavoz: [String: Any] = [
            DictationController.replacementsKey: DictationTextRules.encode([
                DictationReplacement(trigger: "t1", replacement: "dup"),
                DictationReplacement(trigger: "newOne", replacement: "one"),
                DictationReplacement(trigger: "newTwo", replacement: "two")
            ])
        ]

        let found = PortavozPreferenceImport(portavoz: portavoz, current: defaults)
        XCTAssertEqual(found.changes.map(\.key), [DictationController.replacementsKey])
        XCTAssertEqual(found.changes.first?.name, L10n.text("Text Replacements (add 1 rule)"))
        XCTAssertEqual(found.skipped, DictationDictionaryBackup.Skipped(replacementsAtLimit: 1))
        let merged = DictationTextRules.decode(
            replacements: try XCTUnwrap(found.values[DictationController.replacementsKey] as? String))
        XCTAssertEqual(merged.count, limit)
    }
}

/// A disposable feature writes the process-wide argument domain, so this runs with the suites that guard it.
@Suite(.serialized, .exclusiveArgumentDomain)
@MainActor
struct PortavozImportIntoOpenSettingsTests {
    @Test
    func anOpenTextSectionShowsWhatWasImported() throws {
        let suite = ScratchDefaults("PortavozImportIntoOpenSettingsTests")
        defer { suite.remove() }
        let defaults = suite.defaults
        var environment = DictationFeatureEnvironment.disposable(permissionsAreMissing: false)
        environment.portavozPreferences = { [DictationTextPreferences.translationKey: "en"] }
        let feature = try DictationFeature(
            usesTemporaryStore: true, arguments: [], defaults: defaults, environment: environment)
        #expect(feature.textSettings.globalTranslationTarget == .off)
        feature.refreshPortavozImport()

        feature.importPortavozPreferences()

        #expect(feature.textSettings.globalTranslationTarget == .english)
    }

    @Test
    func importRecomputesMergeAgainstEditsMadeWhileSheetIsOpen() throws {
        let suite = ScratchDefaults("PortavozImportConcurrentEditTests")
        defer { suite.remove() }
        let defaults = suite.defaults
        defaults.set("Secreteo", forKey: DictationController.vocabularyKey)
        var environment = DictationFeatureEnvironment.disposable(permissionsAreMissing: false)
        environment.portavozPreferences = { [DictationController.vocabularyKey: "Portavoz"] }
        let feature = try DictationFeature(
            usesTemporaryStore: true, arguments: [], defaults: defaults, environment: environment)
        feature.refreshPortavozImport()

        // User edits vocabulary after the sheet preview was computed.
        defaults.set("Secreteo, AddedWhileOpen", forKey: DictationController.vocabularyKey)
        feature.importPortavozPreferences()

        let merged = DictationVocabularyNormalizer.parse(
            defaults.string(forKey: DictationController.vocabularyKey) ?? "")
        #expect(merged == ["Secreteo", "AddedWhileOpen", "Portavoz"])
    }

    @Test
    func importWritesOnlyTheSettingsTheSheetListed() throws {
        let suite = ScratchDefaults("PortavozImportListedOnlyTests")
        defer { suite.remove() }
        let defaults = suite.defaults
        let portavoz = Mutex<[String: Any]>([DictationController.vocabularyKey: "Portavoz"])
        var environment = DictationFeatureEnvironment.disposable(permissionsAreMissing: false)
        environment.portavozPreferences = { portavoz.withLock { $0 } }
        let feature = try DictationFeature(
            usesTemporaryStore: true, arguments: [], defaults: defaults, environment: environment)
        feature.refreshPortavozImport()

        // Portavoz changes a setting the open sheet never showed.
        portavoz.withLock { $0[DictationTextPreferences.translationKey] = "en" }
        feature.importPortavozPreferences()

        #expect(defaults.string(forKey: DictationController.vocabularyKey) == "Portavoz")
        #expect(feature.textSettings.globalTranslationTarget == .off)
    }

    @Test
    func importWritesTheEntriesTheSheetListedWhenPortavozChangesThem() throws {
        let suite = ScratchDefaults("PortavozImportChangedEntriesTests")
        defer { suite.remove() }
        let defaults = suite.defaults
        let shown = DictationReplacement(trigger: "kog", replacement: "Cognosos")
        let portavoz = Mutex<[String: Any]>([
            DictationController.vocabularyKey: "herdr",
            DictationController.replacementsKey: DictationTextRules.encode([shown])
        ])
        var environment = DictationFeatureEnvironment.disposable(permissionsAreMissing: false)
        environment.portavozPreferences = { portavoz.withLock { $0 } }
        let feature = try DictationFeature(
            usesTemporaryStore: true, arguments: [], defaults: defaults, environment: environment)
        feature.refreshPortavozImport()

        portavoz.withLock {
            $0[DictationController.vocabularyKey] = "Herdr, Unseen"
            $0[DictationController.replacementsKey] = DictationTextRules.encode([
                DictationReplacement(trigger: "kog", replacement: "CHANGED")
            ])
        }
        feature.importPortavozPreferences(entries: .init(vocabulary: ["herdr"], replacements: [shown]))

        #expect(defaults.string(forKey: DictationController.vocabularyKey) == "herdr")
        #expect(DictationTextRules.decode(
            replacements: defaults.string(forKey: DictationController.replacementsKey) ?? "") == [shown])
    }

    private func feature(
        _ defaults: UserDefaults, isEnabled: Bool = true, portavoz: [String: any Sendable]
    ) throws -> DictationFeature {
        defaults.set(isEnabled, forKey: DictationController.defaultsKey)
        var environment = DictationFeatureEnvironment.disposable(permissionsAreMissing: false)
        environment.portavozPreferences = { portavoz }
        let feature = try DictationFeature(
            usesTemporaryStore: true, arguments: [], defaults: defaults, environment: environment)
        feature.refreshPortavozImport()
        return feature
    }

    private static let fullVocabulary = (1...DictationDictionaryBackup.maximumVocabularyTerms)
        .map { "Term\($0)" }.joined(separator: ", ")

    @Test
    func aFullVocabularyIsOfferedUntilThereIsRoom() throws {
        let suite = ScratchDefaults("PortavozImportFullVocabularyTests")
        defer { suite.remove() }
        let defaults = suite.defaults
        defaults.set(Self.fullVocabulary, forKey: DictationController.vocabularyKey)
        let feature = try feature(defaults, portavoz: [DictationController.vocabularyKey: "NewTerm"])

        #expect(feature.offersPortavozImport)
        #expect(feature.portavozImport?.changes == [])
        #expect(feature.portavozImport?.skipped == DictationDictionaryBackup.Skipped(vocabularyAtLimit: 1))

        feature.importPortavozPreferences()
        #expect(defaults.string(forKey: DictationController.vocabularyKey) == Self.fullVocabulary)
        #expect(feature.offersPortavozImport)

        defaults.set("Term1", forKey: DictationController.vocabularyKey)
        feature.refreshPortavozImport()
        #expect(feature.portavozImport?.changes.map(\.key) == [DictationController.vocabularyKey])

        feature.importPortavozPreferences()
        #expect(defaults.string(forKey: DictationController.vocabularyKey) == "Term1, NewTerm")
        #expect(!feature.offersPortavozImport)
    }

    @Test
    func fullReplacementsAreOfferedAndNothingIsWritten() throws {
        let suite = ScratchDefaults("PortavozImportFullReplacementsTests")
        defer { suite.remove() }
        let defaults = suite.defaults
        let stored = DictationTextRules.encode((1...DictationDictionaryBackup.maximumReplacements).map {
            DictationReplacement(trigger: "t\($0)", replacement: "x")
        })
        defaults.set(stored, forKey: DictationController.replacementsKey)
        let incoming = DictationTextRules.encode([DictationReplacement(trigger: "new", replacement: "New")])
        let feature = try feature(defaults, portavoz: [DictationController.replacementsKey: incoming])

        #expect(feature.offersPortavozImport)
        #expect(feature.portavozImport?.changes == [])
        #expect(feature.portavozImport?.skipped == DictationDictionaryBackup.Skipped(replacementsAtLimit: 1))
        feature.importPortavozPreferences()
        #expect(defaults.string(forKey: DictationController.replacementsKey) == stored)
    }

    @Test
    func aFullListAloneIsOfferedOnlyWhileDictationIsOn() throws {
        let suite = ScratchDefaults("PortavozImportDictationOffTests")
        defer { suite.remove() }
        let defaults = suite.defaults
        defaults.set(Self.fullVocabulary, forKey: DictationController.vocabularyKey)
        let off = try feature(defaults, isEnabled: false, portavoz: [DictationController.vocabularyKey: "NewTerm"])
        #expect(!off.offersPortavozImport, "The Text tab that makes room is hidden")

        off.setEnabled(true)
        #expect(off.offersPortavozImport)
    }

    @Test
    func aChangeIsOfferedWhileDictationIsOff() throws {
        let suite = ScratchDefaults("PortavozImportChangeWhileOffTests")
        defer { suite.remove() }
        let feature = try feature(
            suite.defaults, isEnabled: false, portavoz: [DictationController.vocabularyKey: "NewTerm"])
        #expect(feature.offersPortavozImport)
    }

    @Test
    func overlongEntriesAloneAreNotOffered() throws {
        let suite = ScratchDefaults("PortavozImportOverlongTests")
        defer { suite.remove() }
        let long = String(repeating: "a", count: DictationDictionaryBackup.maximumVocabularyTermCharacters + 1)
        let feature = try feature(suite.defaults, portavoz: [DictationController.vocabularyKey: long])
        #expect(feature.portavozImport == nil)
        #expect(!feature.offersPortavozImport)
    }

    @Test
    func anUnreadableReplacementListIsReportedAndKept() throws {
        let suite = ScratchDefaults("PortavozImportUnreadableReplacementsTests")
        defer { suite.remove() }
        let defaults = suite.defaults
        let unreadable = #"[{"trigger":"a","replacement":"b"},{"trigger":"c"}]"#
        defaults.set(unreadable, forKey: DictationController.replacementsKey)
        let feature = try feature(
            defaults, portavoz: [
                DictationController.vocabularyKey: "PortavozTerm",
                DictationController.replacementsKey: DictationTextRules.encode(
                    [DictationReplacement(trigger: "sig", replacement: "Signature")])
            ])
        let offer = try #require(feature.portavozImport)
        #expect(offer.changes.map(\.key) == [DictationController.vocabularyKey])
        #expect(offer.skipped == .init(replacementsUnreadable: true))

        feature.importPortavozPreferences()
        #expect(defaults.string(forKey: DictationController.vocabularyKey) == "PortavozTerm")
        #expect(defaults.string(forKey: DictationController.replacementsKey) == unreadable)
        #expect(feature.offersPortavozImport, "The notice stays while the Text tab can reset the list")

        feature.setEnabled(false)
        #expect(!feature.offersPortavozImport, "The Text tab that resets the list is hidden while off")
    }

    @Test
    func replacementsCorruptedAfterPreviewAreNotOverwrittenOnImport() throws {
        let suite = ScratchDefaults("PortavozImportReplacementsTOCTOUTests")
        defer { suite.remove() }
        let defaults = suite.defaults
        let incoming = DictationTextRules.encode([DictationReplacement(trigger: "sig", replacement: "Signature")])
        let feature = try feature(defaults, portavoz: [DictationController.replacementsKey: incoming])
        #expect(feature.portavozImport?.values[DictationController.replacementsKey] != nil)

        defaults.set("corrupted-after-preview", forKey: DictationController.replacementsKey)
        feature.importPortavozPreferences()
        #expect(defaults.string(forKey: DictationController.replacementsKey) == "corrupted-after-preview")
    }

    @Test
    func unreadableStoredRecipesAreNotOverwrittenByPortavozImport() throws {
        let recipe = DictationRecipe(id: "custom-1", name: "Standup", instruction: "Write it as a standup note.")
        let incoming = try DictationTextPreferences.encodeRecipes([recipe])
        for raw in ["not json", ["not-a-json-string"]] as [Any] {
            let suite = ScratchDefaults("PortavozImportUnreadableRecipesTests")
            defer { suite.remove() }
            let defaults = suite.defaults
            defaults.set(raw, forKey: DictationTextPreferences.recipesKey)
            let found = PortavozPreferenceImport(
                portavoz: [DictationTextPreferences.recipesKey: incoming], current: defaults)
            #expect(found.values[DictationTextPreferences.recipesKey] == nil)
            #expect(found.changes.isEmpty)
        }
    }

    @Test
    func aPickedEntryTakesTheSlotOfARemovedOne() throws {
        let suite = ScratchDefaults("PortavozImportPickTests")
        defer { suite.remove() }
        let defaults = suite.defaults
        let terms = (1...DictationDictionaryBackup.maximumVocabularyTerms + 1).map { "P\($0)" }
        let rules = (1...DictationDictionaryBackup.maximumReplacements + 1).map {
            DictationReplacement(trigger: "r\($0)", replacement: "R\($0)")
        }
        let feature = try feature(defaults, portavoz: [
            DictationController.vocabularyKey: terms.joined(separator: ", "),
            DictationController.replacementsKey: DictationTextRules.encode(rules)
        ])
        feature.importPortavozPreferences()
        let keptTerms = terms.dropLast().filter { $0 != "P10" }
        let keptRules = rules.dropLast().filter { $0.trigger != "r10" }
        feature.store([
            DictationController.vocabularyKey: keptTerms.joined(separator: ", "),
            DictationController.replacementsKey: DictationTextRules.encode(keptRules)
        ])
        feature.refreshPortavozImport()
        let dictionary = try #require(feature.portavozImport?.dictionary)
        #expect(dictionary.newVocabulary == ["P10", "P101"])
        #expect(dictionary.newReplacements.map(\.trigger) == ["r10", "r501"])

        feature.importPortavozPreferences(entries: .init(vocabulary: ["P101"], replacements: [rules[500]]))

        #expect(defaults.string(forKey: DictationController.vocabularyKey)
            == (keptTerms + ["P101"]).joined(separator: ", "))
        #expect(DictationTextRules.decode(
            replacements: defaults.string(forKey: DictationController.replacementsKey) ?? "")
            == keptRules + [rules[500]])
    }

    @Test
    func emptyDictionarySelectionStillImportsOtherSettings() throws {
        let suite = ScratchDefaults("PortavozImportEmptySelectionOtherSettingsTests")
        defer { suite.remove() }
        let defaults = suite.defaults
        let stored = (1...(DictationDictionaryBackup.maximumVocabularyTerms - 1))
            .map { "Term\($0)" }.joined(separator: ", ")
        defaults.set(stored, forKey: DictationController.vocabularyKey)
        let feature = try feature(
            defaults,
            portavoz: [
                DictationController.vocabularyKey: "Secreteo, Portavoz",
                DictationSoundCue.defaultsKey: true
            ])

        feature.importPortavozPreferences(entries: .init())

        #expect(defaults.bool(forKey: DictationSoundCue.defaultsKey))
        #expect(defaults.string(forKey: DictationController.vocabularyKey) == stored)
    }

    @Test
    func concurrentFillWhileSheetIsOpenCapsSelectedImportAtLiveLimit() throws {
        let suite = ScratchDefaults("PortavozImportConcurrentFillTests")
        defer { suite.remove() }
        let defaults = suite.defaults
        let limit = DictationDictionaryBackup.maximumVocabularyTerms
        let initial = (1...(limit - 2)).map { "Term\($0)" }.joined(separator: ", ")
        defaults.set(initial, forKey: DictationController.vocabularyKey)
        let feature = try feature(
            defaults, portavoz: [DictationController.vocabularyKey: "Alpha, Beta, Gamma"])

        // One slot fills while the sheet is open, leaving room for only one of the two selected terms.
        feature.store([DictationController.vocabularyKey: "\(initial), AddedWhileOpen"])
        feature.importPortavozPreferences(entries: .init(vocabulary: ["Beta", "Gamma"]))

        let finalTerms = DictationVocabularyNormalizer.parse(
            defaults.string(forKey: DictationController.vocabularyKey) ?? "")
        #expect(finalTerms.count == limit)
        #expect(finalTerms.contains("AddedWhileOpen"))
        #expect(finalTerms.contains("Beta"))
        #expect(!finalTerms.contains("Gamma"))
        #expect(!finalTerms.contains("Alpha"))
    }

    /// What the sheet says when nothing has been chosen in it yet.
    private func notices(_ offer: PortavozPreferenceImport) -> [String] {
        offer.notices(
            vocabulary: .init(
                entries: offer.dictionary.newVocabulary.map { .init(id: $0) },
                slots: offer.dictionary.importedVocabularyCount, picked: nil),
            replacements: .init(
                entries: offer.dictionary.newReplacements.map { .init(id: $0.trigger) },
                slots: offer.dictionary.importedReplacementCount, picked: nil))
    }

    @Test
    func anUnreadableRecipeListIsReportedAndKeptUntilItsReset() throws {
        let recipe = DictationRecipe(id: "custom-1", name: "Standup", instruction: "Write it as a standup note.")
        let incoming = try DictationTextPreferences.encodeRecipes([recipe])
        for raw in ["not json", ["not-a-json-string"]] as [Any] {
            let suite = ScratchDefaults("PortavozImportRecipeNoticeTests")
            defer { suite.remove() }
            let defaults = suite.defaults
            defaults.setVolatileDomain([:], forName: UserDefaults.argumentDomain)
            defaults.set(raw, forKey: DictationTextPreferences.recipesKey)
            let feature = try feature(defaults, portavoz: [
                DictationTextPreferences.recipesKey: incoming, DictationSoundCue.defaultsKey: true
            ])
            let offer = try #require(feature.portavozImport)
            #expect(offer.changes.map(\.key) == [DictationSoundCue.defaultsKey])
            #expect(offer.tabToFix == nil, "There is still a setting to import")
            #expect(notices(offer) == ["Your saved Polish Recipes could not be read, so none were added."])

            feature.importPortavozPreferences()
            #expect(defaults.bool(forKey: DictationSoundCue.defaultsKey))
            #expect((defaults.object(forKey: DictationTextPreferences.recipesKey) as AnyObject).isEqual(raw))
            #expect(feature.offersPortavozImport, "The notice stays while the Polish tab can reset the list")
            #expect(feature.portavozImport?.tabToFix == .polish)
            feature.setEnabled(false)
            #expect(!feature.offersPortavozImport, "The Polish tab that resets the list is hidden while off")
            feature.setEnabled(true)

            feature.textSettings.resetRecipes()
            feature.refreshPortavozImport()
            let afterReset = try #require(feature.portavozImport)
            #expect(afterReset.changes.map(\.key) == [DictationTextPreferences.recipesKey])
            #expect(notices(afterReset).isEmpty)
            feature.importPortavozPreferences()
            #expect(try DictationTextPreferences.loadRecipes(in: defaults) == [recipe])
            #expect(feature.portavozImport == nil)
        }
    }

    @Test
    func recipesCorruptedAfterPreviewAreNotOverwrittenOnImport() throws {
        let suite = ScratchDefaults("PortavozImportRecipesTOCTOUTests")
        defer { suite.remove() }
        let recipe = DictationRecipe(id: "custom-1", name: "Standup", instruction: "Write it as a standup note.")
        let feature = try feature(suite.defaults, portavoz: [
            DictationTextPreferences.recipesKey: try DictationTextPreferences.encodeRecipes([recipe])
        ])
        #expect(feature.portavozImport?.values[DictationTextPreferences.recipesKey] != nil)

        suite.defaults.set("corrupted-after-preview", forKey: DictationTextPreferences.recipesKey)
        feature.importPortavozPreferences()
        #expect(suite.defaults.string(forKey: DictationTextPreferences.recipesKey) == "corrupted-after-preview")
        #expect(feature.portavozImport?.tabToFix == .polish)
    }

    @Test
    func recipesAreNotReportedWhenThereIsNothingToLose() throws {
        let own = DictationRecipe(id: "custom-1", name: "Mine", instruction: "Keep it short.")
        let theirs = DictationRecipe(id: "custom-2", name: "Standup", instruction: "Write it as a standup note.")
        let saved = try DictationTextPreferences.encodeRecipes([own])
        let incoming = try DictationTextPreferences.encodeRecipes([theirs])
        for (stored, portavoz) in [(saved, incoming), ("not json", "[]"), ("not json", "not json")] {
            let suite = ScratchDefaults("PortavozImportNoRecipeNoticeTests")
            defer { suite.remove() }
            suite.defaults.set(stored, forKey: DictationTextPreferences.recipesKey)
            let feature = try feature(suite.defaults, portavoz: [DictationTextPreferences.recipesKey: portavoz])
            #expect(feature.portavozImport == nil, "\(stored) and \(portavoz)")
            #expect(suite.defaults.string(forKey: DictationTextPreferences.recipesKey) == stored)
        }
    }

    @Test
    func pickingVocabularyKeepsAnUnreadableReplacementList() throws {
        let suite = ScratchDefaults("PortavozImportPickUnreadableTests")
        defer { suite.remove() }
        let defaults = suite.defaults
        let own = (1..<DictationDictionaryBackup.maximumVocabularyTerms).map { "Own\($0)" }.joined(separator: ", ")
        defaults.set(own, forKey: DictationController.vocabularyKey)
        defaults.set("not json", forKey: DictationController.replacementsKey)
        let rule = DictationReplacement(trigger: "sig", replacement: "Signature")
        let feature = try feature(defaults, portavoz: [
            DictationController.vocabularyKey: "Alpha, Beta",
            DictationController.replacementsKey: DictationTextRules.encode([rule])
        ])
        let offer = try #require(feature.portavozImport)
        #expect(offer.dictionary.newVocabulary == ["Alpha", "Beta"])
        #expect(offer.dictionary.newReplacements.isEmpty, "The picker must not offer rules it cannot save")
        #expect(notices(offer) == ["Your saved Text Replacements could not be read, so none were added."])

        feature.importPortavozPreferences(entries: .init(vocabulary: ["Beta"], replacements: [rule]))
        #expect(defaults.string(forKey: DictationController.vocabularyKey) == own + ", Beta")
        #expect(defaults.string(forKey: DictationController.replacementsKey) == "not json")
        #expect(feature.portavozImport?.tabToFix == .text)
    }
}

struct PortavozImportListTests {
    private func list(_ ids: [String], slots: Int, picked: Set<String>? = nil) -> PortavozImportList {
        PortavozImportList(entries: ids.map { .init(id: $0) }, slots: slots, picked: picked)
    }

    @Test
    func aListThatFitsIsTakenWhole() {
        let list = list(["a", "b"], slots: 2)
        #expect(!list.isChoosing)
        #expect(list.chosen == ["a", "b"])
        #expect(list.leftOut == 0)
    }

    @Test
    func anOverflowingListStartsWithNothingChosen() {
        let list = list(["a", "b", "c"], slots: 2)
        #expect(list.isChoosing)
        #expect(list.chosen.isEmpty)
        #expect(list.entries.allSatisfy(list.canToggle))
    }

    @Test
    func entriesAreLeftOutOnlyOnceTheSlotsAreTaken() {
        #expect(list(["a", "b", "c"], slots: 2, picked: ["b"]).leftOut == 0)
        let full = list(["a", "b", "c"], slots: 2, picked: ["b", "c"])
        #expect(full.leftOut == 1)
        #expect(full.entries.map(full.canToggle) == [false, true, true])
        #expect(list(["a", "b"], slots: 0).leftOut == 2)
    }

    @Test
    func choicesSurviveAListThatChangesWhileTheSheetIsOpen() {
        #expect(list(["b", "c", "d"], slots: 1, picked: ["a", "b", "c"]).chosen == ["b"])
        let fitting = list(["b", "c"], slots: 2, picked: ["c"])
        #expect(fitting.isChoosing, "An unticked entry stays in view")
        #expect(fitting.chosen == ["c"])
        #expect(!list([], slots: 0, picked: ["c"]).isChoosing)
    }
}
