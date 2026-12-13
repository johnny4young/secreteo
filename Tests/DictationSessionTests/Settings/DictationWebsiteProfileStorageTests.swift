import DictationKit
import Foundation
import Testing
@testable import DictationSession

@MainActor
@Suite(.serialized, .exclusiveArgumentDomain)
struct DictationWebsiteProfileStorageTests {
    private typealias Preferences = DictationTextPreferences
    private typealias Profile = DictationApplicationTextProfile
    private static let safari = "com.apple.Safari"
    private static let chrome = "com.google.Chrome"
    private static let notes = "com.example.notes"

    /// The shape and rules of a build without website rules: one entry per application.
    private struct EarlierProfile: Decodable {
        let bundleIdentifier: String
        let mode: DictationTextMode
    }

    private func earlierBuildReads(_ json: String?) -> [String]? {
        guard let json, let entries = try? JSONDecoder().decode([EarlierProfile].self, from: Data(json.utf8)),
              Set(entries.map(\.bundleIdentifier)).count == entries.count else { return nil }
        return entries.map(\.bundleIdentifier).sorted()
    }

    private func scratch(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "DictationWebsiteProfileStorageTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    private func websiteIDs(in defaults: UserDefaults) -> [String]? {
        defaults.string(forKey: Preferences.websiteProfilesKey)
            .flatMap { try? Preferences.decodeProfiles($0) }?.map(\.id)
    }

    @Test
    func websiteRulesStayOutOfTheListAnEarlierBuildReads() throws {
        try scratch { defaults in
            let model = DictationTextSettingsModel(defaults: defaults, temporary: false)
            model.setProfile(bundleIdentifier: Self.safari, mode: .literal)
            model.setProfile(bundleIdentifier: Self.notes, mode: .polish)
            #expect(model.addDomainProfile(bundleIdentifier: Self.safari, rawDomain: "github.com"))
            #expect(model.addDomainProfile(bundleIdentifier: Self.safari, rawDomain: "mail.google.com"))
            #expect(model.addDomainProfile(bundleIdentifier: Self.chrome, rawDomain: "linear.app"))

            let applications = defaults.string(forKey: Preferences.profilesKey)
            #expect(earlierBuildReads(applications) == [Self.safari, Self.notes])
            #expect(applications?.contains("domain") == false)
            #expect(websiteIDs(in: defaults) == [
                "com.apple.Safari#github.com", "com.apple.Safari#mail.google.com", "com.google.Chrome#linear.app"
            ])

            let reopened = DictationTextSettingsModel(defaults: defaults, temporary: false)
            #expect(!reopened.hasInvalidProfiles)
            #expect(reopened.profiles == model.profiles)
            #expect(reopened.profiles.map(\.id) == [
                "com.apple.Safari", "com.apple.Safari#github.com", "com.apple.Safari#mail.google.com",
                "com.example.notes", "com.google.Chrome#linear.app"
            ])
        }
    }

    @Test
    func rulesLeftInTheApplicationListStillApplyAndMoveOnTheNextSave() throws {
        try scratch { defaults in
            let mixed = try Preferences.encodeProfiles([
                Profile(bundleIdentifier: Self.safari, mode: .polish),
                Profile(bundleIdentifier: Self.safari, domain: "github.com", mode: .clean, preservesCodeTokens: true),
                Profile(bundleIdentifier: Self.safari, domain: "mail.google.com", mode: .literal)
            ])
            defaults.set(mixed, forKey: Preferences.profilesKey)

            #expect(Preferences.hasDomainProfiles(in: defaults, for: Self.safari))
            let matched = Preferences.snapshot(
                in: defaults, bundleIdentifier: Self.safari, activeDomain: "gist.github.com")
            #expect(matched.mode == .clean && matched.preservesCodeTokens)
            #expect(Preferences.snapshot(
                in: defaults, bundleIdentifier: Self.safari, activeDomain: "example.org").mode == .polish)

            let model = DictationTextSettingsModel(defaults: defaults, temporary: false)
            #expect(!model.hasInvalidProfiles)
            #expect(model.profiles.count == 3)
            #expect(defaults.string(forKey: Preferences.profilesKey) == mixed, "Reading never rewrites the list")
            #expect(defaults.object(forKey: Preferences.websiteProfilesKey) == nil)

            model.setProfile(bundleIdentifier: Self.safari, domain: "github.com", language: .english)
            let applications = defaults.string(forKey: Preferences.profilesKey)
            #expect(earlierBuildReads(applications) == [Self.safari])
            #expect(applications?.contains("domain") == false)
            #expect(websiteIDs(in: defaults) == ["com.apple.Safari#github.com", "com.apple.Safari#mail.google.com"])
            let moved = Preferences.snapshot(in: defaults, bundleIdentifier: Self.safari, activeDomain: "github.com")
            #expect(moved.mode == .clean && moved.preservesCodeTokens && moved.languageOverride == .english)
        }
    }

    @Test
    func removingTheLastWebsiteRuleClearsItsKey() throws {
        try scratch { defaults in
            let model = DictationTextSettingsModel(defaults: defaults, temporary: false)
            model.setProfile(bundleIdentifier: Self.notes, mode: .clean)
            #expect(defaults.object(forKey: Preferences.websiteProfilesKey) == nil, "No rule, no key")
            #expect(!Preferences.hasDomainProfiles(in: defaults, for: Self.safari))

            #expect(model.addDomainProfile(bundleIdentifier: Self.safari, rawDomain: "github.com"))
            #expect(Preferences.hasDomainProfiles(in: defaults, for: Self.safari))
            #expect(!Preferences.hasDomainProfiles(in: defaults, for: Self.chrome))
            #expect(!Preferences.hasDomainProfiles(in: defaults, for: nil))

            model.removeProfile(bundleIdentifier: Self.safari, domain: "github.com")
            #expect(defaults.string(forKey: Preferences.websiteProfilesKey) == "[]")
            #expect(!Preferences.hasDomainProfiles(in: defaults, for: Self.safari))
            #expect(model.profiles.map(\.id) == [Self.notes])

            #expect(model.addDomainProfile(bundleIdentifier: Self.safari, rawDomain: "github.com"))
            model.resetProfiles()
            #expect(defaults.string(forKey: Preferences.profilesKey) == "[]")
            #expect(defaults.string(forKey: Preferences.websiteProfilesKey) == "[]")
        }
    }

    @Test
    func everyReaderSeesTheRulesOfBothKeys() throws {
        try scratch { defaults in
            try Preferences.storeProfiles([
                Profile(bundleIdentifier: "com.example.terminal", mode: .clean, preservesCodeTokens: true),
                Profile(bundleIdentifier: Self.safari, domain: "github.com", mode: .clean,
                        preservesCodeTokens: true, language: .spanish)
            ], in: defaults, temporary: false)
            defaults.set("en", forKey: DictationController.languageKey)
            defaults.set(true, forKey: DictationCaretCase.defaultsKey)

            let caret = try #require(DictationCaretCase.live(defaults))
            #expect(caret.preservesCodeTokens(bundleIdentifier: Self.safari, activeDomain: "github.com"))
            #expect(caret.preservesCodeTokens(bundleIdentifier: "com.example.terminal", activeDomain: nil))
            #expect(!caret.preservesCodeTokens(bundleIdentifier: Self.safari, activeDomain: "example.org"))
            #expect(AppleSpeechAssetPreparation.requiredLanguages(in: defaults) == ["en", "es"])
            #expect(Preferences.snapshot(
                in: defaults, bundleIdentifier: Self.safari, activeDomain: "github.com").languageOverride == .spanish)
            #expect(Preferences.profiles(in: defaults).map(\.id) == ["com.apple.Safari#github.com", "com.example.terminal"])
        }
    }

    @Test
    func aRuleSavedUnderBothKeysCountsOnceAndItsOwnKeyWins() throws {
        try scratch { defaults in
            defaults.set(try Preferences.encodeProfiles([
                Profile(bundleIdentifier: Self.safari, domain: "github.com", mode: .literal)
            ]), forKey: Preferences.profilesKey)
            defaults.set(try Preferences.encodeProfiles([
                Profile(bundleIdentifier: Self.safari, domain: "github.com", mode: .clean)
            ]), forKey: Preferences.websiteProfilesKey)

            let profiles = try Preferences.loadProfiles(in: defaults)
            #expect(profiles.map(\.id) == ["com.apple.Safari#github.com"])
            #expect(profiles.first?.mode == .clean)
        }
    }

    @Test(arguments: ["not json", #"[{"bundleIdentifier":"com.apple.Safari","mode":"clean"}]"#])
    func anUnreadableWebsiteKeyTurnsEveryProfileOffUntilReset(_ stored: String) throws {
        try scratch { defaults in
            defaults.set(try Preferences.encodeProfiles([Profile(bundleIdentifier: Self.notes, mode: .polish)]),
                         forKey: Preferences.profilesKey)
            defaults.set(stored, forKey: Preferences.websiteProfilesKey)

            #expect(throws: Preferences.ProfileFailure.invalid) { try Preferences.loadProfiles(in: defaults) }
            #expect(Preferences.snapshot(in: defaults, bundleIdentifier: Self.notes).mode == .literal)
            let model = DictationTextSettingsModel(defaults: defaults, temporary: false)
            #expect(model.hasInvalidProfiles && model.profiles.isEmpty)
            #expect(defaults.string(forKey: Preferences.websiteProfilesKey) == stored)

            model.resetProfiles()
            #expect(!model.hasInvalidProfiles)
            #expect(defaults.string(forKey: Preferences.profilesKey) == "[]")
            #expect(defaults.string(forKey: Preferences.websiteProfilesKey) == "[]")
        }
    }

    @Test
    func theProfileLimitCountsBothKeysTogether() throws {
        try scratch { defaults in
            let applications = (0..<Preferences.maximumProfiles - 1).map {
                Profile(bundleIdentifier: "com.example.app\($0)", mode: .clean)
            }
            let model = DictationTextSettingsModel(defaults: defaults, temporary: false)
            try Preferences.storeProfiles(applications, in: defaults, temporary: false)
            model.reload()
            #expect(model.addDomainProfile(bundleIdentifier: Self.safari, rawDomain: "github.com"))
            #expect(!model.addDomainProfile(bundleIdentifier: Self.safari, rawDomain: "linear.app"))
            #expect(model.profiles.count == Preferences.maximumProfiles)
            #expect(throws: Preferences.ProfileFailure.tooMany) {
                try Preferences.storeProfiles(
                    model.profiles + [Profile(bundleIdentifier: Self.chrome, domain: "linear.app", mode: .clean)],
                    in: defaults, temporary: false)
            }
            #expect(Preferences.profiles(in: defaults).count == Preferences.maximumProfiles)
        }
    }

    @Test
    func aTemporaryStoreKeepsBothKeysOutOfThePreferenceFile() throws {
        let suite = "DictationWebsiteProfileStorageTests.temporary.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = DictationTextSettingsModel(defaults: defaults, temporary: true)
        model.setProfile(bundleIdentifier: Self.safari, mode: .literal)
        #expect(model.addDomainProfile(bundleIdentifier: Self.safari, rawDomain: "github.com"))

        #expect(defaults.persistentDomain(forName: suite) == nil)
        let volatile = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        #expect(earlierBuildReads(volatile[Preferences.profilesKey] as? String) == [Self.safari])
        #expect(volatile[Preferences.websiteProfilesKey] is String)
        #expect(Preferences.hasDomainProfiles(in: defaults, for: Self.safari))
    }

    @Test
    func portavozProfilesArriveOnlyAsApplicationsAndNeverOverWebsiteRules() throws {
        try scratch { defaults in
            let theirs = try Preferences.encodeProfiles([Profile(bundleIdentifier: Self.notes, mode: .polish)])
            let withDomain = try Preferences.encodeProfiles([
                Profile(bundleIdentifier: Self.safari, domain: "github.com", mode: .clean)
            ])
            #expect(PortavozPreferenceImport(portavoz: [Preferences.profilesKey: withDomain], current: defaults)
                .changes.isEmpty)
            let arriving = PortavozPreferenceImport(portavoz: [Preferences.profilesKey: theirs], current: defaults)
            #expect(arriving.values[Preferences.profilesKey] as? String == theirs)
            #expect(arriving.values[Preferences.websiteProfilesKey] == nil)

            try Preferences.storeProfiles(
                [Profile(bundleIdentifier: Self.safari, domain: "github.com", mode: .clean)],
                in: defaults, temporary: false)
            #expect(PortavozPreferenceImport(portavoz: [Preferences.profilesKey: theirs], current: defaults)
                .changes.isEmpty)
        }
    }
}
