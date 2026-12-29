import DictationKit
import Foundation

/// Portavoz's dictation settings that Secreteo's Settings can show and change. Activation,
/// shortcuts, the microphone and the engines stay out.
@MainActor
struct PortavozPreferenceImport {
    static let domain = KnownDictationPeers.release

    struct Change: Equatable, Identifiable {
        let key: String
        let name: String
        var id: String { key }
    }

    /// The dictionary entries an import writes, as the sheet listed them.
    struct DictionaryEntries {
        var vocabulary: [String] = []
        var replacements: [DictationReplacement] = []
    }

    private struct Entry {
        let key: String
        let name: String
        /// What Secreteo reads when nothing is saved, so a match with it is not a change.
        let fallback: Any
        let accepts: (Any) -> Bool
    }

    let changes: [Change]
    let values: [String: Any]
    let dictionary: DictationDictionaryBackup.MergeResult
    /// Portavoz has recipes, and the saved ones cannot be read, so none arrive.
    let recipesUnreadable: Bool
    var skipped: DictationDictionaryBackup.Skipped { dictionary.skipped }

    /// Where the user makes room or resets a list, when the import has nothing else to offer.
    var tabToFix: SettingsTab? {
        guard changes.isEmpty else { return nil }
        if skipped.needsDictionaryEdit { return .text }
        return recipesUnreadable ? .polish : nil
    }

    /// One sentence per reason something is left out, given the entries chosen in each list.
    func notices(vocabulary: PortavozImportList, replacements: PortavozImportList) -> [String] {
        let dictionary = DictationDictionaryBackup.Skipped(
            vocabularyAtLimit: vocabulary.leftOut, replacementsAtLimit: replacements.leftOut,
            tooLong: skipped.tooLong, replacementsUnreadable: skipped.replacementsUnreadable
        ).messages
        guard recipesUnreadable else { return dictionary }
        return dictionary + [L10n.text("Your saved Polish Recipes could not be read, so none were added.")]
    }

    /// Applying `values` and comparing again yields no changes.
    init(
        portavoz domain: [String: Any], current defaults: UserDefaults,
        physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) {
        let source = Self.normalizedSource(domain, current: defaults)
        let legacyKeys = Self.legacyModeKeys
        var changes: [Change] = []
        var seenChangeNames: Set<String> = []
        var values: [String: Any] = [:]
        // Recipes and profiles replace a list, so they arrive only where Secreteo has none of its own to lose.
        var ownLists: Set<String> = []
        // An unreadable list still belongs to the user until they reset it.
        let ownRecipes = try? DictationTextPreferences.loadRecipes(in: defaults)
        let incomingRecipes = (source[DictationTextPreferences.recipesKey] as? String)
            .flatMap { try? DictationTextPreferences.decodeRecipes($0) } ?? []
        recipesUnreadable = ownRecipes == nil && !incomingRecipes.isEmpty
        if ownRecipes?.isEmpty != true {
            ownLists.insert(DictationTextPreferences.recipesKey)
        }
        if (try? DictationTextPreferences.loadProfiles(in: defaults))?.isEmpty != true {
            ownLists.insert(DictationTextPreferences.profilesKey)
        }
        let entries = Self.entries(current: defaults, physicalMemory: physicalMemory)
        for entry in entries where !ownLists.contains(entry.key) {
            guard let value = source[entry.key], entry.accepts(value) else { continue }
            guard !(value as AnyObject).isEqual(defaults.object(forKey: entry.key) ?? entry.fallback) else { continue }
            if seenChangeNames.insert(entry.name).inserted {
                changes.append(Change(key: entry.key, name: entry.name))
            }
            values[entry.key] = value
        }
        // Vocabulary and text replacements merge non-destructively so Secreteo's own terms survive import.
        let dictionaryMerge = Self.mergeDictionaryEntries(from: source, into: defaults)
        changes.append(contentsOf: dictionaryMerge.changes)
        for (key, value) in dictionaryMerge.values { values[key] = value }
        // Secreteo derives its mode from the same older keys, so compare with the mode after the import.
        let modes = DictationTextMode.allCases.map(\.rawValue)
        if let mode = source[DictationTextPreferences.modeKey] as? String, modes.contains(mode) {
            let saved = defaults.string(forKey: DictationTextPreferences.modeKey).flatMap(DictationTextMode.init)
            let hasLegacy = legacyKeys.contains { defaults.object(forKey: $0) != nil || values[$0] != nil }
            let derived: DictationTextMode = hasLegacy ? .clean : .literal
            if (saved ?? derived).rawValue != mode {
                changes.append(Change(key: DictationTextPreferences.modeKey, name: L10n.text("Text Mode")))
                values[DictationTextPreferences.modeKey] = mode
            }
        }
        self.changes = changes
        self.values = values
        dictionary = dictionaryMerge.merged
    }

    private static func mergeDictionaryEntries(
        from source: [String: Any], into defaults: UserDefaults
    ) -> (changes: [Change], values: [String: Any], merged: DictationDictionaryBackup.MergeResult) {
        var changes: [Change] = []
        var values: [String: Any] = [:]
        let merged = DictationDictionaryMerge.merge(
            vocabulary: DictationVocabularyNormalizer.parse(
                source[DictationController.vocabularyKey] as? String ?? ""),
            replacements: DictationTextRules.decode(
                replacements: source[DictationController.replacementsKey] as? String ?? ""),
            intoVocabulary: defaults.string(forKey: DictationController.vocabularyKey) ?? "",
            replacements: DictationTextPreferences.storedReplacements(in: defaults))

        if merged.importedReplacementCount > 0 {
            let label = merged.importedReplacementCount == 1
                ? L10n.text("Text Replacements (add 1 rule)")
                : L10n.format("Text Replacements (add %d rules)", merged.importedReplacementCount)
            changes.append(Change(key: DictationController.replacementsKey, name: label))
            values[DictationController.replacementsKey] = DictationTextRules.encode(merged.replacements)
        }
        if merged.importedVocabularyCount > 0 {
            let label = merged.importedVocabularyCount == 1
                ? L10n.text("Vocabulary (add 1 term)")
                : L10n.format("Vocabulary (add %d terms)", merged.importedVocabularyCount)
            changes.append(Change(key: DictationController.vocabularyKey, name: label))
            values[DictationController.vocabularyKey] = merged.vocabulary
        }
        return (changes, values, merged)
    }

    private static let legacyModeKeys = [
        DictationController.defaultsKey, DictationController.languageKey,
        DictationController.fillerFilterKey, DictationController.replacementsKey
    ]

    private static func normalizedSource(
        _ domain: [String: Any], current defaults: UserDefaults
    ) -> [String: Any] {
        var source = domain
        // Portavoz shows Clean when older settings exist but the mode was never saved.
        if source[DictationTextPreferences.modeKey] == nil, legacyModeKeys.contains(where: { domain[$0] != nil }) {
            source[DictationTextPreferences.modeKey] = DictationTextMode.clean.rawValue
        }
        // Keep Apple Speech and Model Memory coherent with Secreteo's UI constraints so import is idempotent.
        let effectiveEngine = (source[LiveSpeechSelection.dictationKey] as? String).flatMap(LiveSpeechSelection.init)
            .flatMap { LiveSpeechSelection.selectable().contains($0) ? $0 : nil }
            ?? LiveSpeechSelection.dictation(defaults: defaults)
        if effectiveEngine == .appleSpeech {
            let candidate = source[DictationController.languageKey] as? String
            let current = defaults.string(forKey: DictationController.languageKey)
            let candidateNeedsLocale = candidate.map { !LiveSpeechSelection.dictationLanguages.contains($0) }
                ?? (current.map { !LiveSpeechSelection.dictationLanguages.contains($0) } ?? true)
            if candidateNeedsLocale {
                source[DictationController.languageKey] = DictationFeature.preferredConcreteLanguage()
            }
        }
        let sourcePrewarm = source[DictationPrewarmPolicy.defaultsKey] as? Bool
        let sourcePrewarms = sourcePrewarm == true
        let currentMemory = DictationModelMemory.current(in: defaults)
        let savedProfile = (source[DictationModelMemory.key] as? String).flatMap(DictationModelMemory.init)
        let effectiveMemory: DictationModelMemory
        if let savedProfile {
            effectiveMemory = savedProfile == .balanced && sourcePrewarms ? .alwaysReady : savedProfile
        } else if let sourcePrewarm, sourcePrewarm || currentMemory == .alwaysReady {
            effectiveMemory = sourcePrewarm ? .alwaysReady : .balanced
        } else {
            effectiveMemory = currentMemory
        }
        if effectiveMemory == .alwaysReady, source[DictationModelMemory.key] != nil || sourcePrewarms {
            source[DictationModelMemory.key] = DictationModelMemory.alwaysReady.rawValue
            source[DictationPrewarmPolicy.defaultsKey] = true
        } else if effectiveMemory == .lightweight, source[DictationPrewarmPolicy.defaultsKey] != nil {
            source[DictationPrewarmPolicy.defaultsKey] = false
        } else if effectiveMemory == .balanced, source[DictationModelMemory.key] != nil || sourcePrewarm != nil {
            source[DictationModelMemory.key] = DictationModelMemory.balanced.rawValue
            source[DictationPrewarmPolicy.defaultsKey] = false
        }
        return source
    }

    private static func entries(current defaults: UserDefaults, physicalMemory: UInt64) -> [Entry] {
        func flag(_ key: String, _ name: String, _ fallback: Bool = false) -> Entry {
            // Any number bridges to Bool, so only a saved Boolean counts.
            Entry(key: key, name: name, fallback: fallback) { CFGetTypeID($0 as CFTypeRef) == CFBooleanGetTypeID() }
        }
        func text(_ key: String, _ name: String) -> Entry {
            Entry(key: key, name: name, fallback: "") { $0 is String }
        }
        func choice(_ key: String, _ name: String, _ options: [String], _ fallback: String) -> Entry {
            Entry(key: key, name: name, fallback: fallback) { options.contains($0 as? String ?? "") }
        }
        return [
            choice(DictationController.languageKey, L10n.text("Language"), ["auto", "es", "en"], "auto"),
            flag(DictationController.fillerFilterKey, L10n.text("Filter Out Filler Words"), true),
            flag(DictationSoundCue.defaultsKey, L10n.text("Play Start and Stop Sounds")),
            flag(DictationCompactIndicator.defaultsKey, L10n.text("Show Only a Small Indicator")),
            flag(DictationSpeechGate.defaultsKey, L10n.text("Skip Dictations Without Speech"),
                 DictationSpeechGate.enabledByDefault),
            flag(DictationAutoStop.defaultsKey, L10n.text("Stop After a Pause")),
            Entry(key: DictationAutoStop.pauseKey, name: L10n.text("Pause Length"),
                  fallback: DictationAutoStop.defaultPause) { DictationAutoStop.pauses.contains($0 as? Double ?? 0) },
            flag(DictationCorrections.defaultsKey, L10n.text("Correct the Last Dictation by Voice")),
            flag(DictationCaretCase.defaultsKey, L10n.text("Match Capitalization to the Cursor")),
            choice(DictationModelMemory.key, L10n.text("Keep Model in Memory"),
                   [DictationModelMemory.lightweight.rawValue, DictationModelMemory.balanced.rawValue,
                    DictationModelMemory.alwaysReady.rawValue],
                   DictationModelMemory.current(in: defaults).rawValue),
            flag(DictationPrewarmPolicy.defaultsKey, L10n.text("Keep Model in Memory"),
                 DictationModelMemory.current(in: defaults) == .alwaysReady),
            // Copied without downloading or loading anything: Ultra still needs its own Download.
            choice(LiveSpeechSelection.dictationKey, L10n.text("Speech Engine"),
                   LiveSpeechSelection.selectable().map(\.rawValue),
                   LiveSpeechSelection.defaultEngine(physicalMemory: physicalMemory).rawValue),
            // A recipe that no longer exists falls back to the conservative edit, so any name is safe.
            text(DictationTextPreferences.polishRecipeKey, L10n.text("Polish Recipe")),
            Entry(key: DictationTextPreferences.recipesKey, name: L10n.text("Polish Recipes"), fallback: "[]") {
                ($0 as? String).map { (try? DictationTextPreferences.decodeRecipes($0)) != nil } ?? false
            },
            Entry(key: DictationTextPreferences.profilesKey, name: L10n.text("Application Profiles"), fallback: "[]") {
                // Portavoz has no website rules, and this key holds applications only.
                ($0 as? String).flatMap { try? DictationTextPreferences.decodeProfiles($0) }?
                    .allSatisfy { $0.domain == nil } ?? false
            },
            choice(DictationTextPreferences.translationKey, L10n.text("Translate Dictation Into"),
                   DictationTranslationTarget.allCases.map(\.rawValue), DictationTranslationTarget.off.rawValue)
        ]
    }
}
