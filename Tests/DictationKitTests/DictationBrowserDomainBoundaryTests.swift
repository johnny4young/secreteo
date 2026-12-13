import DictationKit
import Foundation
import Testing

struct DictationBrowserDomainBoundaryTests {
    private static let safari = "com.apple.Safari"
    private static let profiles = [
        DictationApplicationTextProfile(bundleIdentifier: safari, mode: .clean),
        DictationApplicationTextProfile(bundleIdentifier: safari, domain: "github.com", mode: .literal)
    ]

    @Test(arguments: ["github.com", "gist.github.com", "a.b.github.com", "xn--caf-dma.github.com"])
    func aRuleMatchesItsOwnHostAndEverySubdomain(host: String) {
        #expect(DictationBrowserDomain.hostMatches(host, ruleDomain: "github.com"))
    }

    @Test(arguments: [
        "notgithub.com", "xgithub.com", "-github.com", ".github.com", "hub.com", "com", "github.co",
        "github.com.evil.example", "github.community", "github.comx", ""
    ])
    func aHostThatOnlySharesASuffixOrPrefixDoesNotMatch(host: String) {
        #expect(!DictationBrowserDomain.hostMatches(host, ruleDomain: "github.com"))
    }

    @Test(arguments: ["GitHub.com", "GITHUB.COM.", "github.com...", "Gist.GitHub.Com.", "WWW.github.com"])
    func theActiveHostMatchesWhateverItsCaseOrTrailingDots(host: String) {
        let match = DictationBrowserDomain.matchingProfile(
            in: Self.profiles, bundleIdentifier: Self.safari, activeHost: host)
        #expect(match?.domain == "github.com")
    }

    @Test(arguments: [
        "notgithub.com", "github.com.evil.example", "github.community", ".github.com", "github.com:443",
        "git hub.com", "github", "", "."
    ])
    func aLookalikeOrMalformedHostFallsBackToTheBrowserWideProfile(host: String) {
        let match = DictationBrowserDomain.matchingProfile(
            in: Self.profiles, bundleIdentifier: Self.safari, activeHost: host)
        #expect(match == Self.profiles[0])
    }

    @Test
    func aRuleOnlyAppliesToTheBrowserItWasSavedFor() {
        #expect(DictationBrowserDomain.matchingProfile(
            in: Self.profiles, bundleIdentifier: "com.google.Chrome", activeHost: "github.com") == nil)
        #expect(DictationBrowserDomain.matchingProfile(
            in: Self.profiles, bundleIdentifier: nil, activeHost: "github.com") == nil)
    }

    @Test
    func theLongestMatchingRuleWinsWhateverTheOrder() {
        let rules = ["github.com", "docs.internal.github.com", "internal.github.com"].map {
            DictationApplicationTextProfile(bundleIdentifier: Self.safari, domain: $0, mode: .literal)
        }
        for ordered in [rules, rules.reversed()] {
            #expect(DictationBrowserDomain.matchingProfile(
                in: ordered, bundleIdentifier: Self.safari, activeHost: "api.docs.internal.github.com"
            )?.domain == "docs.internal.github.com")
            #expect(DictationBrowserDomain.matchingProfile(
                in: ordered, bundleIdentifier: Self.safari, activeHost: "x.internal.github.com"
            )?.domain == "internal.github.com")
        }
    }

    @Test
    func aStoredDomainIsLowercaseWithoutATrailingDotAndWithinDNSLengths() {
        #expect(DictationBrowserDomain.isValidDomain("github.com"))
        #expect(!DictationBrowserDomain.isValidDomain("GitHub.com"))
        #expect(!DictationBrowserDomain.isValidDomain("github.com."))
        #expect(!DictationBrowserDomain.isValidDomain("github"))

        let longestLabel = String(repeating: "a", count: 63)
        #expect(DictationBrowserDomain.isValidDomain("\(longestLabel).com"))
        #expect(!DictationBrowserDomain.isValidDomain("a\(longestLabel).com"))
        #expect(DictationBrowserDomain.normalize("  *.\(longestLabel.uppercased()).COM.. ") == "\(longestLabel).com")
    }
}
