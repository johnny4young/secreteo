import DictationKit
import Foundation
import Testing

struct DictationBrowserDomainTests {
    @Test
    func normalizesUrlsWildcardsPortsAndWwwWhileRejectingInvalidHosts() {
        #expect(DictationBrowserDomain.normalize("github.com") == "github.com")
        #expect(DictationBrowserDomain.normalize("  HTTPS://www.GitHub.com:443/johnny4young/secreteo?tab=1#top ") == "github.com")
        #expect(DictationBrowserDomain.normalize("www.www.example.com") == "example.com")
        #expect(DictationBrowserDomain.normalize("en.wikipedia.org/wiki/Portal:Science") == "en.wikipedia.org")
        #expect(DictationBrowserDomain.normalize("github.com/org/repo?ref=feat:1") == "github.com")
        #expect(DictationBrowserDomain.normalize("localhost:3000?tab=1") == "localhost")
        #expect(DictationBrowserDomain.normalize("github.com:443#top") == "github.com")
        #expect(DictationBrowserDomain.normalize("*.linear.app") == "linear.app")
        #expect(DictationBrowserDomain.normalize("mail.google.com.") == "mail.google.com")
        #expect(DictationBrowserDomain.normalize("http://localhost:3000/dashboard") == "localhost")

        #expect(DictationBrowserDomain.normalize("") == nil)
        #expect(DictationBrowserDomain.normalize("   ") == nil)
        #expect(DictationBrowserDomain.normalize("not a domain") == nil)
        #expect(DictationBrowserDomain.normalize("-bad.com") == nil)
        #expect(DictationBrowserDomain.normalize("bad-.com") == nil)
        #expect(DictationBrowserDomain.normalize("192.168.1.1") == nil)
        #expect(DictationBrowserDomain.normalize("about:blank") == nil)
        #expect(DictationBrowserDomain.normalize("javascript:alert(1)/x") == nil)
        #expect(DictationBrowserDomain.normalize("file:///tmp/index.html") == nil)
    }

    @Test
    func extractsHostFromWebUrlWithoutKeepingCredentialsPathOrLongQuery() {
        #expect(DictationBrowserDomain.extractHost(
            fromURLString: "https://gist.github.com/user/secret?token=abc") == "gist.github.com")
        #expect(DictationBrowserDomain.extractHost(
            fromURLString: "HTTPS://user:secret@GitHub.com./org/repo") == "github.com")
        let longQueryURL = "https://outlook.office.com/mail/deeplink?" + String(repeating: "x=1&", count: 1_500) + "{raw}"
        #expect(DictationBrowserDomain.extractHost(fromURLString: longQueryURL) == "outlook.office.com")
        #expect(DictationBrowserDomain.extractHost(
            fromURLString: "https://www.linear.app/team/issue") == "www.linear.app")
        #expect(DictationBrowserDomain.extractHost(fromURLString: "about:blank") == nil)
        #expect(DictationBrowserDomain.extractHost(fromURLString: "chrome://settings") == nil)
        #expect(DictationBrowserDomain.extractHost(fromURLString: "file:///Volumes/Docs/spec.pdf") == nil)
    }

    @Test
    func resolvesMostSpecificDomainRuleBeforeBrowserFallbackAndBlocksSuffixCollisions() {
        let safari = "com.apple.Safari"
        let profiles = [
            DictationApplicationTextProfile(bundleIdentifier: safari, mode: .clean),
            DictationApplicationTextProfile(
                bundleIdentifier: safari, domain: "GitHub.com.", mode: .clean, preservesCodeTokens: true),
            DictationApplicationTextProfile(
                bundleIdentifier: safari, domain: "gist.github.com", mode: .literal),
            DictationApplicationTextProfile(
                bundleIdentifier: safari, domain: "mail.google.com", mode: .polish, polishRecipeID: "builtin.formal")
        ]

        let gist = DictationBrowserDomain.matchingProfile(
            in: profiles, bundleIdentifier: safari, activeHost: "gist.github.com")
        #expect(gist?.domain == "gist.github.com")
        #expect(gist?.mode == .literal)

        let wwwGitHub = DictationBrowserDomain.matchingProfile(
            in: profiles, bundleIdentifier: safari, activeHost: "www.github.com")
        #expect(wwwGitHub?.domain == "github.com")
        #expect(wwwGitHub?.keepsCodeTokens == true)

        // "notgithub.com" must NOT match "github.com"; falls back to browser-wide Safari profile.
        let lookalike = DictationBrowserDomain.matchingProfile(
            in: profiles, bundleIdentifier: safari, activeHost: "notgithub.com")
        #expect(lookalike?.domain == nil)
        #expect(lookalike?.mode == .clean)
        #expect(lookalike?.keepsCodeTokens == false)

        // Nil host (about:blank, non-web view) falls back only to browser-wide profile, never a domain rule.
        let blank = DictationBrowserDomain.matchingProfile(
            in: profiles, bundleIdentifier: safari, activeHost: nil)
        #expect(blank?.domain == nil)
        #expect(blank?.mode == .clean)

        // When only domain-scoped profiles exist (no browser-wide Safari profile), unmatched or nil hosts return nil.
        let domainOnly = profiles.filter { $0.domain != nil }
        #expect(DictationBrowserDomain.matchingProfile(
            in: domainOnly, bundleIdentifier: safari, activeHost: "example.org") == nil)
        #expect(DictationBrowserDomain.matchingProfile(
            in: domainOnly, bundleIdentifier: safari, activeHost: nil) == nil)
    }

    @Test
    func recognizesAllOrderedBrowsersWithoutDuplicates() {
        let ordered = DictationBrowserDomain.orderedBrowserBundleIdentifiers
        #expect(!ordered.isEmpty)
        #expect(Set(ordered).count == ordered.count)
        for bundleID in ordered {
            #expect(DictationBrowserDomain.isBrowser(bundleIdentifier: bundleID))
        }
        #expect(!DictationBrowserDomain.isBrowser(bundleIdentifier: "net.waterfox.waterfox"))
        #expect(!DictationBrowserDomain.isBrowser(bundleIdentifier: "com.apple.dt.Xcode"))
        #expect(!DictationBrowserDomain.isBrowser(bundleIdentifier: nil))
    }
}
