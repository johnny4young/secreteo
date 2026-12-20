import DictationKit
import Foundation
import Observation
import Synchronization
import Testing
@testable import DictationSession

@Suite(.serialized, .exclusiveArgumentDomain)
struct DictationBrowserDiscoveryTests {
    private static let appsDir = URL(fileURLWithPath: "/SyntheticApps", isDirectory: true)
    private static let userAppsDir = URL(fileURLWithPath: "/SyntheticHome/Applications", isDirectory: true)

    private static func webPlist(
        id: String,
        schemes: [String] = ["http", "https"],
        rank: Any? = nil,
        extraURLTypes: [Any] = [],
        uiElement: Any? = nil,
        backgroundOnly: Any? = nil
    ) -> [String: Any] {
        var entry: [String: Any] = ["CFBundleURLSchemes": schemes]
        if let rank { entry["LSHandlerRank"] = rank }
        var dict: [String: Any] = [
            "CFBundleIdentifier": id,
            "CFBundleURLTypes": extraURLTypes + [entry]
        ]
        if let uiElement { dict["LSUIElement"] = uiElement }
        if let backgroundOnly { dict["LSBackgroundOnly"] = backgroundOnly }
        return dict
    }

    @Test
    func discoversPrimaryWebBrowsersDeduplicatesAndRejectsMismatchedPreferredBundleID() {
        let chromeApp = URL(fileURLWithPath: "/SyntheticApps/Google Chrome.app")
        let braveCache = URL(fileURLWithPath: "/SyntheticHome/Library/Caches/Sparkle/Brave Browser.app")
        let braveApp = URL(fileURLWithPath: "/SyntheticApps/Brave Browser.app")
        let waterfoxApp = URL(fileURLWithPath: "/SyntheticHome/Applications/Waterfox.app")
        let staleCandidate = URL(fileURLWithPath: "/SyntheticHome/Library/Caches/Stale.app")
        let mismatchedTarget = URL(fileURLWithPath: "/SyntheticApps/DifferentApp.app")
        let ladybirdDMG = URL(fileURLWithPath: "/Volumes/Ladybird/Ladybird.app")
        let ladybirdApp = URL(fileURLWithPath: "/SyntheticApps/Ladybird.app")

        let preferred: [String: URL] = [
            "com.google.Chrome": chromeApp,
            "com.brave.Browser": braveApp,
            "net.waterfox.waterfox": waterfoxApp,
            "com.example.stale": mismatchedTarget,
            "org.ladybird.Ladybird": ladybirdDMG
        ]
        let discovery = DictationBrowserDiscovery(
            webHandlers: { [braveCache, chromeApp, waterfoxApp, braveApp, staleCandidate, ladybirdDMG, ladybirdApp] },
            preferredApplicationURL: { preferred[$0] },
            applicationDirectories: { [Self.appsDir, Self.userAppsDir] },
            infoDictionary: { url in
                switch url {
                case chromeApp:
                    Self.webPlist(id: "com.google.Chrome", uiElement: false, backgroundOnly: "NO")
                case braveCache:
                    Self.webPlist(id: "com.brave.Browser")
                case braveApp:
                    Self.webPlist(id: "com.brave.Browser", rank: "Default", backgroundOnly: NSNumber(value: 0))
                case waterfoxApp:
                    [
                        "CFBundleIdentifier": "net.waterfox.waterfox",
                        "CFBundleURLTypes": [
                            "malformed-entry",
                            ["CFBundleURLSchemes": ["http"]],
                            ["CFBundleURLSchemes": ["https"]]
                        ]
                    ]
                case staleCandidate:
                    Self.webPlist(id: "com.example.stale")
                case mismatchedTarget:
                    Self.webPlist(id: "com.example.different")
                case ladybirdDMG, ladybirdApp:
                    Self.webPlist(id: "org.ladybird.Ladybird")
                default:
                    nil
                }
            },
            ownBundleIdentifier: { "com.johnny4young.secreteo" }
        )

        let found = discovery.discover()
        #expect(found == [
            "com.brave.Browser": braveApp,
            "com.google.Chrome": chromeApp,
            "net.waterfox.waterfox": waterfoxApp,
            "org.ladybird.Ladybird": ladybirdApp
        ])
    }

    @Test
    func evaluatesHandlerRankOnlyOnHttpAndHttpsEntriesAndRejectsInvalidRanks() {
        let iterm = URL(fileURLWithPath: "/SyntheticApps/CustomTerminal.app")
        let noneRank = URL(fileURLWithPath: "/SyntheticApps/NoneRank.app")
        let bogusRank = URL(fileURLWithPath: "/SyntheticApps/BogusRank.app")
        let numericRank = URL(fileURLWithPath: "/SyntheticApps/NumericRank.app")
        let customOwner = URL(fileURLWithPath: "/SyntheticApps/CustomSchemeOwner.app")
        let primary = URL(fileURLWithPath: "/SyntheticApps/RealBrowser.app")

        let byID: [String: URL] = [
            "com.example.terminal": iterm,
            "com.example.nonerank": noneRank,
            "com.example.bogusrank": bogusRank,
            "com.example.numericrank": numericRank,
            "com.example.customowner": customOwner,
            "com.example.realbrowser": primary
        ]
        let discovery = DictationBrowserDiscovery(
            webHandlers: { [iterm, noneRank, bogusRank, numericRank, customOwner, primary] },
            preferredApplicationURL: { byID[$0] },
            applicationDirectories: { [Self.appsDir] },
            infoDictionary: { url in
                switch url {
                case iterm:
                    Self.webPlist(id: "com.example.terminal", rank: "Alternate")
                case noneRank:
                    Self.webPlist(id: "com.example.nonerank", rank: "None")
                case bogusRank:
                    Self.webPlist(id: "com.example.bogusrank", rank: "bogus")
                case numericRank:
                    Self.webPlist(id: "com.example.numericrank", rank: NSNumber(value: 1))
                case customOwner:
                    Self.webPlist(
                        id: "com.example.customowner",
                        schemes: ["https"],
                        rank: "Alternate",
                        extraURLTypes: [["CFBundleURLSchemes": ["myscheme"], "LSHandlerRank": "Owner"]]
                    )
                case primary:
                    Self.webPlist(
                        id: "com.example.realbrowser",
                        schemes: ["https"],
                        rank: "Owner",
                        extraURLTypes: [["CFBundleURLSchemes": ["mailto"], "LSHandlerRank": "Alternate"]]
                    )
                default:
                    nil
                }
            },
            ownBundleIdentifier: { "com.johnny4young.secreteo" }
        )

        #expect(discovery.discover() == ["com.example.realbrowser": primary])
    }

    @Test
    func excludesBackgroundHelpersNonWebSchemesOwnBundleAndPresetApps() {
        let boolUI = URL(fileURLWithPath: "/SyntheticApps/BoolUI.app")
        let stringUI = URL(fileURLWithPath: "/SyntheticApps/StringUI.app")
        let bgNumeric = URL(fileURLWithPath: "/SyntheticApps/BgNumeric.app")
        let mailOnly = URL(fileURLWithPath: "/SyntheticApps/MailOnly.app")
        let ownApp = URL(fileURLWithPath: "/SyntheticApps/Secreteo.app")
        let slackPreset = URL(fileURLWithPath: "/SyntheticApps/Slack.app")

        let byID: [String: URL] = [
            "com.example.boolui": boolUI,
            "com.example.stringui": stringUI,
            "com.example.bgnumeric": bgNumeric,
            "com.example.mailonly": mailOnly,
            "com.johnny4young.secreteo": ownApp,
            "com.tinyspeck.slackmacgap": slackPreset
        ]
        let discovery = DictationBrowserDiscovery(
            webHandlers: { [boolUI, stringUI, bgNumeric, mailOnly, ownApp, slackPreset] },
            preferredApplicationURL: { byID[$0] },
            applicationDirectories: { [Self.appsDir] },
            infoDictionary: { url in
                switch url {
                case boolUI: Self.webPlist(id: "com.example.boolui", uiElement: true)
                case stringUI: Self.webPlist(id: "com.example.stringui", uiElement: "YES")
                case bgNumeric: Self.webPlist(id: "com.example.bgnumeric", backgroundOnly: NSNumber(value: 1))
                case mailOnly: Self.webPlist(id: "com.example.mailonly", schemes: ["mailto"])
                case ownApp: Self.webPlist(id: "com.johnny4young.secreteo")
                case slackPreset: Self.webPlist(id: "com.tinyspeck.slackmacgap")
                default: nil
                }
            },
            ownBundleIdentifier: { "com.johnny4young.secreteo" }
        )

        #expect(discovery.discover().isEmpty)
    }

    @Test
    func enforcesApplicationDirectoryAllowlistAcrossCryptexSymlinkAndRejectsOutsideOrNestedApps() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("secreteo-browser-dirs-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let realApps = root.appendingPathComponent("Applications", isDirectory: true)
        let cryptexTarget = root.appendingPathComponent(
            "System/Volumes/Preboot/Cryptexes/App/System/Applications", isDirectory: true)
        let cryptexLinkParent = root.appendingPathComponent("System/Cryptexes/App/System", isDirectory: true)
        let cryptexLink = cryptexLinkParent.appendingPathComponent("Applications", isDirectory: true)
        try FileManager.default.createDirectory(at: realApps, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cryptexTarget, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cryptexLinkParent, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: cryptexLink, withDestinationURL: cryptexTarget)

        let safariCryptex = cryptexTarget.appendingPathComponent("Safari.app", isDirectory: true)
        let subfolderBrowser = realApps.appendingPathComponent("Browsers/Waterfox.app", isDirectory: true)
        let playwrightCopy = root.appendingPathComponent(
            "node_modules/playwright/.local-browsers/Google Chrome for Testing.app", isDirectory: true)
        let prefixSpoof = root.appendingPathComponent("ApplicationsFake/Spoof.app", isDirectory: true)
        let nestedHelper = realApps.appendingPathComponent(
            "Host.app/Contents/Helpers/EmbeddedBrowser.app", isDirectory: true)

        let byID: [String: URL] = [
            "com.apple.Safari": safariCryptex,
            "net.waterfox.waterfox": subfolderBrowser,
            "com.google.chrome.for.testing": playwrightCopy,
            "com.example.spoof": prefixSpoof,
            "com.example.nested": nestedHelper
        ]

        let discovery = DictationBrowserDiscovery(
            webHandlers: { [safariCryptex, subfolderBrowser, playwrightCopy, prefixSpoof, nestedHelper] },
            preferredApplicationURL: { byID[$0] },
            applicationDirectories: { [realApps, cryptexLink] },
            infoDictionary: { url in
                switch url {
                case safariCryptex: Self.webPlist(id: "com.apple.Safari", rank: "Default")
                case subfolderBrowser: Self.webPlist(id: "net.waterfox.waterfox")
                case playwrightCopy: Self.webPlist(id: "com.google.chrome.for.testing")
                case prefixSpoof: Self.webPlist(id: "com.example.spoof")
                case nestedHelper: Self.webPlist(id: "com.example.nested")
                default: nil
                }
            },
            ownBundleIdentifier: { "com.johnny4young.secreteo" }
        )

        #expect(discovery.discover() == [
            "com.apple.Safari": safariCryptex,
            "net.waterfox.waterfox": subfolderBrowser
        ])
    }

    @MainActor
    @Test
    func settingsModelSharesPredicateInvalidatesObserversAndNeverCallsDiscoveryOnRender() {
        let suite = ScratchDefaults("browser-discovery-settings")
        defer { suite.remove() }
        let defaults = suite.defaults

        let waterfoxURL = URL(fileURLWithPath: "/SyntheticApps/Waterfox.app")
        let ladybirdURL = URL(fileURLWithPath: "/SyntheticApps/Ladybird.app")
        let calls = Mutex(0)
        let extraExposed = Mutex(false)

        let model = DictationTextSettingsModel(defaults: defaults, temporary: true)
        model.isApplicationInstalled = { $0 == "com.apple.Safari" || $0 == "com.brave.Browser" }
        model.resolveApplication = { id in
            let names = [
                "com.apple.Safari": "Safari",
                "com.brave.Browser": "Brave Browser",
                "net.waterfox.waterfox": "Waterfox",
                "org.ladybird.Ladybird": "Ladybird",
                "com.example.PackagedWeb": "Packaged Web"
            ]
            return DictationApplicationDisplay(name: names[id] ?? id, icon: nil)
        }
        model.browserDiscovery = DictationBrowserDiscovery(
            webHandlers: {
                calls.withLock { $0 += 1 }
                var list = [waterfoxURL]
                if extraExposed.withLock({ $0 }) { list.append(ladybirdURL) }
                return list
            },
            preferredApplicationURL: { id in
                switch id {
                case "net.waterfox.waterfox": waterfoxURL
                case "org.ladybird.Ladybird": ladybirdURL
                default: nil
                }
            },
            applicationDirectories: { [Self.appsDir] },
            infoDictionary: { url in
                switch url {
                case waterfoxURL: Self.webPlist(id: "net.waterfox.waterfox")
                case ladybirdURL: Self.webPlist(id: "org.ladybird.Ladybird")
                default: nil
                }
            },
            ownBundleIdentifier: { "com.johnny4young.secreteo" }
        )

        // Reading availableBrowsers() never triggers LaunchServices discovery on its own.
        _ = model.availableBrowsers()
        _ = model.availableBrowsers()
        #expect(calls.withLock { $0 } == 0)
        #expect(!model.supportsWebsiteRules("net.waterfox.waterfox"))

        // Clicking Add Website… populates the cache once and invalidates @Observable readers.
        let invalidatedOnInitialCache = Mutex(false)
        _ = withObservationTracking {
            model.availableBrowsers()
        } onChange: {
            invalidatedOnInitialCache.withLock { $0 = true }
        }
        model.ensureBrowserInstallCache()
        #expect(invalidatedOnInitialCache.withLock { $0 })
        model.ensureBrowserInstallCache()
        #expect(calls.withLock { $0 } == 1)
        #expect(model.supportsWebsiteRules("net.waterfox.waterfox"))
        #expect(model.availableBrowsers() == [
            "com.apple.Safari",
            "com.brave.Browser",
            "net.waterfox.waterfox"
        ])

        #expect(model.addDomainProfile(bundleIdentifier: "net.waterfox.waterfox", rawDomain: "github.com"))
        model.setProfile(bundleIdentifier: "net.waterfox.waterfox", domain: "linear.app", mode: .clean)
        #expect(model.profiles.map(\.id) == [
            "net.waterfox.waterfox#github.com",
            "net.waterfox.waterfox#linear.app"
        ])

        // Non-browser app profile (domain == nil) never qualifies for website rules or the browser picker.
        model.setProfile(bundleIdentifier: "com.example.notes", mode: .clean)
        #expect(!model.supportsWebsiteRules("com.example.notes"))
        #expect(!model.addDomainProfile(bundleIdentifier: "com.apple.dt.Xcode", rawDomain: "github.com"))
        #expect(model.selectionError == .invalidApplication)

        // Re-expanding Application Profiles refreshes discovery and notifies @Observable observers.
        let invalidatedOnRefresh = Mutex(false)
        _ = withObservationTracking {
            model.availableBrowsers()
        } onChange: {
            invalidatedOnRefresh.withLock { $0 = true }
        }
        extraExposed.withLock { $0 = true }
        model.refreshInstalledPresets()
        #expect(invalidatedOnRefresh.withLock { $0 })
        #expect(calls.withLock { $0 } == 2)
        #expect(model.availableBrowsers() == [
            "com.apple.Safari",
            "com.brave.Browser",
            "org.ladybird.Ladybird",
            "net.waterfox.waterfox"
        ])
    }

    @MainActor
    @Test
    func savedWebsiteRuleKeepsUncuratedAppSupportedAndVisibleInPicker() throws {
        let suite = ScratchDefaults("browser-saved-rule")
        defer { suite.remove() }
        let defaults = suite.defaults
        try DictationTextPreferences.storeProfiles([
            DictationApplicationTextProfile(
                bundleIdentifier: "com.example.PackagedWeb", domain: "mail.google.com", mode: .polish)
        ], in: defaults, temporary: true)

        let model = DictationTextSettingsModel(defaults: defaults, temporary: true)
        model.isApplicationInstalled = { $0 == "com.apple.Safari" }
        model.browserDiscovery = DictationBrowserDiscovery(
            webHandlers: { [] },
            preferredApplicationURL: { _ in nil },
            applicationDirectories: { [Self.appsDir] },
            infoDictionary: { _ in nil },
            ownBundleIdentifier: { "com.johnny4young.secreteo" }
        )
        model.ensureBrowserInstallCache()

        #expect(model.supportsWebsiteRules("com.example.PackagedWeb"))
        #expect(model.availableBrowsers() == ["com.apple.Safari", "com.example.PackagedWeb"])
        #expect(model.addDomainProfile(bundleIdentifier: "com.example.PackagedWeb", rawDomain: "github.com"))
    }
}
