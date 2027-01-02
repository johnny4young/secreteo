import Foundation
import DictationKit

/// One bounded preference snapshot for one captured destination. It owns no platform input.
struct DictationTextPreferenceSnapshot: Sendable {
    var mode: DictationTextMode
    let removeFillers: Bool
    let replacements: [DictationReplacement]
    var vocabulary: [String] = []
    /// Ephemeral terms read from the active window for this session only; never persisted.
    var ephemeralVocabulary: [String] = []
    var preservesCodeTokens: Bool = false
    /// Off while spoken corrections are on, since they look for the words that were said.
    var writesAmounts = true
    /// Off in a terminal, where a line break may run the line before it.
    var formatsLists = true
    var languageOverride: DictationLanguageChoice?
    var recipeID: String?
    /// The built-in and custom recipes read with the snapshot, for a session choice.
    var recipes: [DictationRecipe] = []
    /// Translation after the text mode; a session choice may change it until Stop.
    var translationTarget: DictationTranslationTarget = .off
    var insertMethod: DictationInsertMethod = .paste
    var pressReturnAfterInsert: Bool = false
    var lexicon = DictationLexicon.system

    /// No session: nothing optional applies.
    static let inert = Self(mode: .literal, removeFillers: false, replacements: [])

    /// A recipe that no longer exists falls back to the conservative copy edit.
    var polishRecipe: DictationRecipe? {
        guard mode == .polish, let recipeID else { return nil }
        return recipes.first { $0.id == recipeID }
    }

    var choice: DictationTextChoice { DictationTextChoice(mode: mode, recipeID: polishRecipe?.id) }

    var effectiveVocabulary: [String] {
        DictationScreenVocabulary.merge(personal: vocabulary, screen: ephemeralVocabulary)
    }

    func applying(to text: String) -> String {
        DictationTextRules.apply(
            text, replacements: mode.appliesCleanRules ? replacements : [],
            removeFillers: mode.appliesCleanRules && removeFillers, spokenCommands: mode.appliesCleanRules,
            vocabulary: mode.appliesCleanRules ? effectiveVocabulary : [],
            preservesCodeTokens: mode.appliesCleanRules && preservesCodeTokens, writesAmounts: writesAmounts,
            formatsLists: formatsLists, lexicon: lexicon)
    }

    func literalPhrases(in text: String) -> [String] {
        guard mode.appliesCleanRules else { return [] }
        return DictationTextRules.literalPhrases(
            in: text, replacements: replacements, preservesCodeTokens: preservesCodeTokens, lexicon: lexicon)
    }
}

@MainActor
enum DictationTextPreferences {
    static let modeKey = "dictationTextMode"
    static let polishRecipeKey = "dictationPolishRecipe"
    static let translationKey = "dictationTranslationTarget"
    static let recipesKey = "dictationRecipes"
    static let maximumRecipeBytes = DictationRecipe.maximumEncodedBytes
    static let profilesKey = "dictationApplicationTextProfiles"
    static let websiteProfilesKey = "dictationWebsiteTextProfiles"
    static let maximumProfiles = 64
    static let maximumProfileBytes = 32_768

    enum ProfileFailure: Error { case invalid, tooMany }

    /// Call before the first enable toggle can create the legacy marker. The temporary
    /// app initializes only its volatile domain, never a persistent preference file.
    static func initialize(in defaults: UserDefaults, temporary: Bool) {
        guard defaults.object(forKey: modeKey) == nil else { return }
        store(globalMode(in: defaults).rawValue, forKey: modeKey, in: defaults, temporary: temporary)
    }

    /// The temporary app writes only its volatile argument domain, never a preference file.
    /// A persistent edit supersedes a startup override, as in `HotkeySetting.save`;
    /// otherwise Settings would show a mode that the next session never reads.
    static func store(_ value: String, forKey key: String, in defaults: UserDefaults, temporary: Bool) {
        var domain = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        if temporary {
            domain[key] = value
        } else {
            defaults.set(value, forKey: key)
            guard domain.removeValue(forKey: key) != nil else { return }
        }
        defaults.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
    }

    static func globalMode(in defaults: UserDefaults) -> DictationTextMode {
        if let raw = defaults.string(forKey: modeKey), let mode = DictationTextMode(rawValue: raw) { return mode }
        // Presence matters: a saved false filler/enable choice must not be mistaken for absence.
        let legacyKeys = [DictationController.defaultsKey, DictationController.languageKey,
                          DictationController.fillerFilterKey, DictationController.replacementsKey]
        return legacyKeys.contains { defaults.object(forKey: $0) != nil } ? .clean : .literal
    }

    static func snapshot(
        in defaults: UserDefaults, bundleIdentifier: String?, activeDomain: String? = nil
    ) -> DictationTextPreferenceSnapshot {
        let profiles = profiles(in: defaults)
        let profile = DictationBrowserDomain.matchingProfile(
            in: profiles, bundleIdentifier: bundleIdentifier, activeHost: activeDomain)
        // The site may not be known yet, and Return can send a message that its own rule holds back.
        let siteMayRefuseReturn = activeDomain == nil && profiles.contains {
            $0.bundleIdentifier == bundleIdentifier && $0.domain != nil && !$0.pressesReturnAfterInsert
        }
        return DictationTextPreferenceSnapshot(
            mode: profile?.mode ?? globalMode(in: defaults),
            removeFillers: DictationController.fillerFilterEnabled(in: defaults),
            replacements: storedReplacements(in: defaults) ?? [],
            vocabulary: DictationVocabularyNormalizer.parse(
                defaults.string(forKey: DictationController.vocabularyKey) ?? ""),
            preservesCodeTokens: profile?.keepsCodeTokens ?? false,
            writesAmounts: !DictationCorrections.isEnabled(in: defaults),
            formatsLists: !DictationProfilePreset.isTerminal(bundleIdentifier: bundleIdentifier),
            languageOverride: profile?.language,
            recipeID: profile.map(\.polishRecipeID) ?? globalRecipeID(in: defaults),
            recipes: recipes(in: defaults),
            translationTarget: profile?.translationTarget ?? globalTranslationTarget(in: defaults),
            insertMethod: profile?.effectiveInsertMethod ?? .paste,
            pressReturnAfterInsert: !siteMayRefuseReturn && profile?.pressesReturnAfterInsert == true)
    }

    /// `nil` when the saved list cannot be read; writing it back would erase it.
    static func storedReplacements(in defaults: UserDefaults) -> [DictationReplacement]? {
        (try? storedJSON(forKey: DictationController.replacementsKey, in: defaults))
            .flatMap(DictationTextRules.decodeStored(replacements:))
    }

    private static func storedJSON(forKey key: String, in defaults: UserDefaults) throws -> String {
        guard let raw = defaults.object(forKey: key) else { return "[]" }
        guard let json = raw as? String else { throw ProfileFailure.invalid }
        return json
    }

    static func globalTranslationTarget(in defaults: UserDefaults) -> DictationTranslationTarget {
        defaults.string(forKey: translationKey).flatMap(DictationTranslationTarget.init(rawValue:)) ?? .off
    }

    static func globalRecipeID(in defaults: UserDefaults) -> String? {
        defaults.string(forKey: polishRecipeKey).flatMap { $0.isEmpty ? nil : $0 }
    }

    static func loadRecipes(in defaults: UserDefaults) throws -> [DictationRecipe] {
        try decodeRecipes(try storedJSON(forKey: recipesKey, in: defaults))
    }

    /// Built-ins first; unreadable custom recipes contribute none until they are reset.
    static func recipes(in defaults: UserDefaults) -> [DictationRecipe] {
        DictationRecipe.builtIns + ((try? loadRecipes(in: defaults)) ?? [])
    }

    static func decodeRecipes(_ json: String) throws -> [DictationRecipe] {
        guard json.utf8.count <= maximumRecipeBytes, let data = json.data(using: .utf8),
              let recipes = try? JSONDecoder().decode([DictationRecipe].self, from: data)
        else { throw ProfileFailure.invalid }
        try validate(recipes)
        return recipes
    }

    static func encodeRecipes(_ recipes: [DictationRecipe]) throws -> String {
        try validate(recipes)
        let data = try JSONEncoder().encode(recipes)
        guard data.count <= maximumRecipeBytes, let json = String(data: data, encoding: .utf8)
        else { throw ProfileFailure.invalid }
        return json
    }

    private static func validate(_ recipes: [DictationRecipe]) throws {
        guard recipes.count <= DictationRecipe.maximumCustomRecipes else { throw ProfileFailure.tooMany }
        guard recipes.allSatisfy({ $0.isValid && !$0.isBuiltIn }),
              Set(recipes.map(\.id)).count == recipes.count else { throw ProfileFailure.invalid }
    }

    nonisolated static func isValidBundleIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 255 else { return false }
        return value.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
                || $0 == 45 || $0 == 46 || $0 == 95
        }
    }

    static func hasDomainProfiles(in defaults: UserDefaults, for bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier else { return false }
        return profiles(in: defaults).contains { $0.bundleIdentifier == bundleIdentifier && $0.domain != nil }
    }

    static func domainProfilesSetLanguage(in defaults: UserDefaults, for bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier else { return false }
        return profiles(in: defaults).contains {
            $0.bundleIdentifier == bundleIdentifier && $0.domain != nil && $0.language != nil
        }
    }

    /// The one read every picker and validator shares. Website rules have their own key, so
    /// the application list keeps the shape a build without them reads.
    static func loadProfiles(in defaults: UserDefaults) throws -> [DictationApplicationTextProfile] {
        let stored = try decodeProfiles(try storedJSON(forKey: profilesKey, in: defaults))
        let websites = try decodeProfiles(try storedJSON(forKey: websiteProfilesKey, in: defaults))
        guard websites.allSatisfy({ $0.domain != nil }) else { throw ProfileFailure.invalid }
        // Website rules found in the application list still apply, and the next save moves them.
        let moved = Set(websites.map(\.id))
        let merged = stored.filter { !moved.contains($0.id) } + websites
        try validate(merged)
        return sortedProfiles(merged)
    }

    /// Unreadable profiles contribute none until they are reset.
    static func profiles(in defaults: UserDefaults) -> [DictationApplicationTextProfile] {
        (try? loadProfiles(in: defaults)) ?? []
    }

    static func storeProfiles(
        _ profiles: [DictationApplicationTextProfile], in defaults: UserDefaults, temporary: Bool
    ) throws {
        try validate(profiles)
        let websites = profiles.filter { $0.domain != nil }
        let applicationJSON = try encodeProfiles(profiles.filter { $0.domain == nil })
        let websiteJSON = try encodeProfiles(websites)
        // Website rules land first so moving them out of the application list never drops them.
        // Someone who never adds a website rule never gets the key.
        if !websites.isEmpty || defaults.object(forKey: websiteProfilesKey) != nil {
            store(websiteJSON, forKey: websiteProfilesKey, in: defaults, temporary: temporary)
        }
        store(applicationJSON, forKey: profilesKey, in: defaults, temporary: temporary)
    }

    static func sortedProfiles(_ profiles: [DictationApplicationTextProfile]) -> [DictationApplicationTextProfile] {
        profiles.sorted { ($0.bundleIdentifier, $0.domain ?? "") < ($1.bundleIdentifier, $1.domain ?? "") }
    }

    static func decodeProfiles(_ json: String) throws -> [DictationApplicationTextProfile] {
        guard json.utf8.count <= maximumProfileBytes, let data = json.data(using: .utf8),
              let profiles = try? JSONDecoder().decode([DictationApplicationTextProfile].self, from: data)
        else { throw ProfileFailure.invalid }
        try validate(profiles)
        return sortedProfiles(profiles)
    }

    static func encodeProfiles(_ profiles: [DictationApplicationTextProfile]) throws -> String {
        try validate(profiles)
        let ordered = sortedProfiles(profiles)
        let data = try JSONEncoder().encode(ordered)
        guard data.count <= maximumProfileBytes, let json = String(data: data, encoding: .utf8)
        else { throw ProfileFailure.invalid }
        return json
    }

    private static func validate(_ profiles: [DictationApplicationTextProfile]) throws {
        guard profiles.count <= maximumProfiles else { throw ProfileFailure.tooMany }
        guard profiles.allSatisfy({
            isValidBundleIdentifier($0.bundleIdentifier)
                && ($0.domain.map(DictationBrowserDomain.isValidDomain) ?? true)
        }),
              Set(profiles.map(\.id)).count == profiles.count else { throw ProfileFailure.invalid }
    }
}
