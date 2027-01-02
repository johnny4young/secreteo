import Foundation
import Observation
import DictationKit

/// Settings commands own preference writes; SwiftUI only renders the observable snapshot.
@MainActor
@Observable
final class DictationTextSettingsModel {
    enum SelectionError { case invalidApplication, invalidDomain, unavailableWindow }
    static let preferredBrowsers = DictationBrowserDomain.orderedBrowserBundleIdentifiers
    private(set) var globalMode: DictationTextMode
    private(set) var globalRecipeID: String?
    private(set) var globalTranslationTarget: DictationTranslationTarget
    private(set) var customRecipes: [DictationRecipe] = []
    private(set) var hasInvalidRecipes = false
    private(set) var profiles: [DictationApplicationTextProfile] = []
    private(set) var hasInvalidProfiles = false
    private(set) var selectionError: SelectionError?
    private(set) var isSelectingApplication = false
    /// Whether any session can use Clean or Polish, the modes that apply the
    /// filler filter and replacement rules, the one-shot shortcut's included. Unreadable
    /// profiles fall back to the default mode at runtime, so they do not count.
    var cleanModeInUse: Bool { isModeInUse(\.appliesCleanRules) }
    var polishModeInUse: Bool { isModeInUse { $0 == .polish } }

    private func isModeInUse(_ matches: (DictationTextMode) -> Bool) -> Bool {
        _ = DictationPreferenceSignal.shared.revision
        return matches(globalMode)
            || (!hasInvalidProfiles && profiles.contains { matches($0.mode) })
            || (SecondaryDictationShortcut.restore(from: defaults) != nil
                && matches(SecondaryDictationShortcut.mode(in: defaults)))
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let temporary: Bool
    @ObservationIgnored private var applicationDisplays: [String: DictationApplicationDisplay] = [:]
    @ObservationIgnored private var installedPresetApps: [String: Bool] = [:]
    @ObservationIgnored private var discoveredBrowsers: [String: URL] = [:]
    @ObservationIgnored private var hasDiscoveredBrowsers = false
    private var browserCacheRevision = 0
    @ObservationIgnored var browserDiscovery: DictationBrowserDiscovery = .live
    @ObservationIgnored var resolveApplication: (String) -> DictationApplicationDisplay = {
        DictationApplicationDisplay.resolve(bundleIdentifier: $0)
    }
    @ObservationIgnored var isApplicationInstalled: (String) -> Bool = {
        DictationApplicationDisplay.isInstalled(bundleIdentifier: $0)
    }

    /// A missing app is resolved again on the next render, so a later install or mount shows up.
    func applicationDisplay(for bundleIdentifier: String) -> DictationApplicationDisplay {
        if let cached = applicationDisplays[bundleIdentifier] { return cached }
        let resolved = resolveApplication(bundleIdentifier)
        if resolved.icon != nil { applicationDisplays[bundleIdentifier] = resolved }
        return resolved
    }

    func rememberApplicationURL(_ url: URL, for bundleIdentifier: String) {
        applicationDisplays[bundleIdentifier] = DictationApplicationDisplay.resolve(
            bundleIdentifier: bundleIdentifier, knownURL: url)
    }

    init(defaults: UserDefaults, temporary: Bool) {
        self.defaults = defaults
        self.temporary = temporary
        DictationTextPreferences.initialize(in: defaults, temporary: temporary)
        globalMode = DictationTextPreferences.globalMode(in: defaults)
        globalRecipeID = DictationTextPreferences.globalRecipeID(in: defaults)
        globalTranslationTarget = DictationTextPreferences.globalTranslationTarget(in: defaults)
        reload()
    }

    /// Reads the saved values again, for a writer outside this model such as an import.
    func reload() {
        globalMode = DictationTextPreferences.globalMode(in: defaults)
        globalRecipeID = DictationTextPreferences.globalRecipeID(in: defaults)
        globalTranslationTarget = DictationTextPreferences.globalTranslationTarget(in: defaults)
        do {
            customRecipes = try DictationTextPreferences.loadRecipes(in: defaults)
            hasInvalidRecipes = false
        } catch {
            customRecipes = []
            hasInvalidRecipes = true
        }
        do {
            profiles = try DictationTextPreferences.loadProfiles(in: defaults)
            hasInvalidProfiles = false
        } catch {
            profiles = []
            hasInvalidProfiles = true
        }
    }

    func setGlobalMode(_ mode: DictationTextMode) {
        setGlobalChoice(DictationTextChoice(mode: mode))
    }

    var globalChoice: DictationTextChoice { DictationTextChoice(mode: globalMode, recipeID: globalRecipeID) }
    var recipes: [DictationRecipe] { DictationRecipe.builtIns + customRecipes }

    func setGlobalChoice(_ choice: DictationTextChoice) {
        write(choice.mode.rawValue, forKey: DictationTextPreferences.modeKey)
        write(choice.recipeID ?? "", forKey: DictationTextPreferences.polishRecipeKey)
        globalMode = choice.mode
        globalRecipeID = choice.recipeID
    }

    func setProfile(bundleIdentifier: String, domain: String? = nil, mode: DictationTextMode) {
        setProfile(bundleIdentifier: bundleIdentifier, domain: domain, choice: DictationTextChoice(mode: mode))
    }

    func setProfile(
        bundleIdentifier: String,
        domain: String? = nil,
        choice: DictationTextChoice,
        preservesCodeTokens: Bool? = nil
    ) {
        let normalizedDomain: String?
        if let domain {
            guard supportsWebsiteRules(bundleIdentifier) else {
                selectionError = .invalidApplication
                return
            }
            guard let clean = DictationBrowserDomain.normalize(domain) else {
                selectionError = .invalidDomain
                return
            }
            normalizedDomain = clean
        } else {
            normalizedDomain = nil
        }
        guard !hasInvalidProfiles, DictationTextPreferences.isValidBundleIdentifier(bundleIdentifier) else {
            selectionError = .invalidApplication
            return
        }
        let targetID = Self.profileID(bundleIdentifier: bundleIdentifier, domain: normalizedDomain)
        let existing = profiles.first { $0.id == targetID }
        var updated = profiles.filter { $0.id != targetID }
        let translation = existing?.translationTarget
        let keepsCode = preservesCodeTokens ?? existing?.preservesCodeTokens
        let language = existing?.language
        updated.append(.init(
            bundleIdentifier: bundleIdentifier, domain: normalizedDomain, mode: choice.mode,
            polishRecipeID: choice.recipeID, translationTarget: translation,
            preservesCodeTokens: keepsCode, language: language,
            insertMethod: existing?.insertMethod,
            pressReturnAfterInsert: existing?.pressReturnAfterInsert))
        save(updated)
    }

    @discardableResult
    func addDomainProfile(bundleIdentifier: String, rawDomain: String) -> Bool {
        guard !hasInvalidProfiles,
              supportsWebsiteRules(bundleIdentifier) else {
            selectionError = .invalidApplication
            return false
        }
        guard let domain = DictationBrowserDomain.normalize(rawDomain) else {
            selectionError = .invalidDomain
            return false
        }
        let targetID = Self.profileID(bundleIdentifier: bundleIdentifier, domain: domain)
        if profiles.contains(where: { $0.id == targetID }) {
            selectionError = nil
            return true
        }
        guard profiles.count < DictationTextPreferences.maximumProfiles else {
            selectionError = .invalidDomain
            return false
        }
        let added: DictationApplicationTextProfile
        if let preset = DictationProfilePreset.suggested(forDomain: domain) {
            added = preset.makeProfile(bundleIdentifier: bundleIdentifier, domain: domain)
        } else {
            added = DictationApplicationTextProfile(
                bundleIdentifier: bundleIdentifier, domain: domain, mode: globalMode)
        }
        save(profiles + [added])
        return !hasInvalidProfiles && selectionError == nil
    }

    func supportsWebsiteRules(_ bundleIdentifier: String) -> Bool {
        _ = browserCacheRevision
        guard DictationTextPreferences.isValidBundleIdentifier(bundleIdentifier) else { return false }
        if DictationBrowserDomain.isBrowser(bundleIdentifier: bundleIdentifier) { return true }
        if discoveredBrowsers[bundleIdentifier] != nil { return true }
        return profiles.contains { $0.bundleIdentifier == bundleIdentifier && $0.domain != nil }
    }

    func ensureBrowserInstallCache() {
        var changed = false
        for identifier in Self.preferredBrowsers where installedPresetApps[identifier] == nil {
            installedPresetApps[identifier] = isApplicationInstalled(identifier)
            changed = true
        }
        if !hasDiscoveredBrowsers {
            if refreshDiscoveredBrowsers() { changed = true }
        }
        if changed { browserCacheRevision &+= 1 }
    }

    func availableBrowsers() -> [String] {
        _ = browserCacheRevision
        let configuredAny = Set(profiles.map(\.bundleIdentifier))
        var seen: Set<String> = []
        var result: [String] = []
        for identifier in Self.preferredBrowsers {
            let installed = (installedPresetApps[identifier] ?? false) || discoveredBrowsers[identifier] != nil
            if installed || configuredAny.contains(identifier), seen.insert(identifier).inserted {
                result.append(identifier)
            }
        }
        let extras = Set(discoveredBrowsers.keys).union(configuredAny)
            .filter { !seen.contains($0) && supportsWebsiteRules($0) }
            .map { (id: $0, name: applicationDisplay(for: $0).name) }
            .sorted { lhs, rhs in
                let order = lhs.name.localizedStandardCompare(rhs.name)
                return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
            }
            .map(\.id)
        result.append(contentsOf: extras)
        return result.isEmpty ? ["com.apple.Safari"] : result
    }

    @discardableResult
    private func refreshDiscoveredBrowsers() -> Bool {
        let found = browserDiscovery.discover()
        let changed = found != discoveredBrowsers
        discoveredBrowsers = found
        hasDiscoveredBrowsers = true
        return changed
    }

    func setProfile(bundleIdentifier: String, domain: String? = nil, preservesCodeTokens: Bool) {
        updateProfile(bundleIdentifier: bundleIdentifier, domain: domain) {
            $0.preservesCodeTokens = preservesCodeTokens ? true : nil
        }
    }

    /// Nil makes the application follow the global dictation language.
    func setProfile(bundleIdentifier: String, domain: String? = nil, language: DictationLanguageChoice?) {
        updateProfile(bundleIdentifier: bundleIdentifier, domain: domain) { $0.language = language }
    }

    /// Changes one saved profile and moves it to the end; an unknown profile or an invalid list is left alone.
    private func updateProfile(
        bundleIdentifier: String, domain: String?, _ change: (inout DictationApplicationTextProfile) -> Void
    ) {
        let targetID = Self.profileID(bundleIdentifier: bundleIdentifier, domain: domain)
        guard !hasInvalidProfiles, var profile = profiles.first(where: { $0.id == targetID }) else { return }
        change(&profile)
        save(profiles.filter { $0.id != targetID } + [profile])
    }

    /// Refreshes cached installation status for preset bundle identifiers when the disclosure opens.
    func refreshInstalledPresets() {
        let previousPresets = installedPresetApps
        installedPresetApps.removeAll()
        for preset in DictationProfilePreset.allCases {
            for identifier in preset.bundleIdentifiers {
                installedPresetApps[identifier] = isApplicationInstalled(identifier)
            }
        }
        for identifier in Self.preferredBrowsers {
            installedPresetApps[identifier] = isApplicationInstalled(identifier)
        }
        let discoveredChanged = refreshDiscoveredBrowsers()
        if installedPresetApps != previousPresets || discoveredChanged {
            browserCacheRevision &+= 1
        }
    }

    /// Installed applications matching `preset` that do not yet have a saved profile.
    func availableBundleIdentifiers(for preset: DictationProfilePreset) -> [String] {
        guard !hasInvalidProfiles else { return [] }
        let existing = Set(profiles.filter { $0.domain == nil }.map(\.bundleIdentifier))
        return preset.bundleIdentifiers.filter { identifier in
            guard !existing.contains(identifier) else { return false }
            if let cached = installedPresetApps[identifier] { return cached }
            let installed = isApplicationInstalled(identifier)
            installedPresetApps[identifier] = installed
            return installed
        }
    }

    /// Adds profiles for every installed application matching `preset` that is not already configured.
    @discardableResult
    func applyPreset(_ preset: DictationProfilePreset) -> Int {
        guard !hasInvalidProfiles else { return 0 }
        let room = max(0, DictationTextPreferences.maximumProfiles - profiles.count)
        let additions = availableBundleIdentifiers(for: preset).prefix(room)
        guard !additions.isEmpty else { return 0 }
        let newProfiles = additions.map { preset.makeProfile(bundleIdentifier: $0) }
        save(profiles + newProfiles)
        return newProfiles.count
    }

    func setGlobalTranslationTarget(_ target: DictationTranslationTarget) {
        write(target.rawValue, forKey: DictationTextPreferences.translationKey)
        globalTranslationTarget = target
    }

    /// Nil makes the application follow the default translation.
    func setProfile(bundleIdentifier: String, domain: String? = nil, translationTarget: DictationTranslationTarget?) {
        updateProfile(bundleIdentifier: bundleIdentifier, domain: domain) { $0.translationTarget = translationTarget }
    }

    /// Adds a recipe or replaces the one with its identifier. False when it does not fit.
    @discardableResult
    func saveRecipe(_ recipe: DictationRecipe) -> Bool {
        guard !hasInvalidRecipes, !recipe.isBuiltIn else { return false }
        var updated = customRecipes
        if let index = updated.firstIndex(where: { $0.id == recipe.id }) {
            updated[index] = recipe
        } else {
            updated.append(recipe)
        }
        return saveRecipes(updated)
    }

    /// A deleted recipe leaves its users on the conservative copy edit.
    func deleteRecipe(id: String) {
        guard !hasInvalidRecipes else { return }
        saveRecipes(customRecipes.filter { $0.id != id })
    }

    func resetRecipes() {
        hasInvalidRecipes = false
        saveRecipes([])
    }

    var canAddRecipe: Bool { !hasInvalidRecipes && customRecipes.count < DictationRecipe.maximumCustomRecipes }

    @discardableResult
    private func saveRecipes(_ updated: [DictationRecipe]) -> Bool {
        guard let json = try? DictationTextPreferences.encodeRecipes(updated) else { return false }
        write(json, forKey: DictationTextPreferences.recipesKey)
        customRecipes = updated
        hasInvalidRecipes = false
        return true
    }

    func removeProfile(bundleIdentifier: String, domain: String? = nil) {
        guard !hasInvalidProfiles else { return }
        let targetID = Self.profileID(bundleIdentifier: bundleIdentifier, domain: domain)
        save(profiles.filter { $0.id != targetID })
    }

    private static func profileID(bundleIdentifier: String, domain: String?) -> String {
        DictationApplicationTextProfile(bundleIdentifier: bundleIdentifier, domain: domain, mode: .literal).id
    }

    func beginApplicationSelection() -> Bool {
        guard !isSelectingApplication, !hasInvalidProfiles else { return false }
        isSelectingApplication = true
        selectionError = nil
        return true
    }

    func finishApplicationSelection() { isSelectingApplication = false }
    func clearSelectionError() { selectionError = nil }
    func resetProfiles() { save([]) }
    func reportSelectionError(_ error: SelectionError = .invalidApplication) { selectionError = error }

    private func save(_ updated: [DictationApplicationTextProfile]) {
        do {
            try DictationTextPreferences.storeProfiles(updated, in: defaults, temporary: temporary)
            profiles = DictationTextPreferences.sortedProfiles(updated)
            hasInvalidProfiles = false
            selectionError = nil
        } catch { selectionError = .invalidApplication }
    }

    private func write(_ value: String, forKey key: String) {
        DictationTextPreferences.store(value, forKey: key, in: defaults, temporary: temporary)
    }
}

extension DictationTextSettingsModel {
    func setProfile(bundleIdentifier: String, domain: String? = nil, insertMethod: DictationInsertMethod?) {
        updateProfile(bundleIdentifier: bundleIdentifier, domain: domain) {
            $0.insertMethod = insertMethod == .paste ? nil : insertMethod
        }
    }

    func setProfile(bundleIdentifier: String, domain: String? = nil, pressReturnAfterInsert: Bool) {
        updateProfile(bundleIdentifier: bundleIdentifier, domain: domain) {
            $0.pressReturnAfterInsert = pressReturnAfterInsert ? true : nil
        }
    }
}
