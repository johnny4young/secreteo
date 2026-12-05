import DictationKit
import Foundation
import Testing

@testable import DictationSession

@Suite(.serialized, .exclusiveArgumentDomain, .timeLimit(.minutes(1)))
@MainActor
struct DictationBrowserDomainSessionTests {
    private func dictate(
        _ harness: DictationControllerHarness, _ dependencies: DictationSessionDependencies
    ) async throws {
        harness.controller.toggle(using: dependencies)
        try await eventually { harness.controller.partialText == harness.text }
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: dependencies)
    }

    @Test
    func webAreaReaderPrefersOutermostTabHostHandlesWideContainersCyclesAndSelfPid() throws {
        let outerTab = DictationBrowserURLReader.SyntheticNode(
            role: "AXWebArea", urlString: "https://github.com/org/repo?token=secret")
        let crossOriginIframe = DictationBrowserURLReader.SyntheticNode(
            role: "AXWebArea", urlString: "https://embed.example.net/comment-widget", parent: outerTab)
        let input = DictationBrowserURLReader.SyntheticNode(
            role: "AXTextArea", parent: crossOriginIframe)
        #expect(DictationBrowserURLReader.activeHostFromFocused(input) == "github.com")

        // Cyclic parent/child graphs terminate cleanly without hanging.
        let cycleA = DictationBrowserURLReader.SyntheticNode(role: "AXGroup")
        let cycleB = DictationBrowserURLReader.SyntheticNode(role: "AXGroup", parent: cycleA)
        cycleA.parent = cycleB
        cycleA.children = [cycleB]
        cycleB.children = [cycleA]
        #expect(DictationBrowserURLReader.activeHostFromFocused(cycleA) == nil)
        #expect(DictationBrowserURLReader.activeHostInWindow(cycleA) == nil)

        // Wide browser container with >32 sibling tabs/controls still finds the active AXWebArea.
        let toolbarItems = (0..<40).map { _ in DictationBrowserURLReader.SyntheticNode(role: "AXButton") }
        let deepWeb = DictationBrowserURLReader.SyntheticNode(
            role: "AXWebArea", urlString: "https://linear.app/team/issue/123?view=board")
        let window = DictationBrowserURLReader.SyntheticNode(
            role: "AXWindow", children: toolbarItems + [deepWeb])
        #expect(DictationBrowserURLReader.activeHostInWindow(window) == "linear.app")

        // Refuses Secreteo's own PID even when Safari has a saved domain rule, and skips non-browsers.
        let suiteName = "browser-domain-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        #expect(!DictationTextPreferences.hasDomainProfiles(in: defaults, for: "com.apple.Safari"))
        let encoded = try DictationTextPreferences.encodeProfiles([
            DictationApplicationTextProfile(bundleIdentifier: "com.apple.Safari", domain: "github.com", mode: .clean)
        ])
        defaults.set(encoded, forKey: DictationTextPreferences.profilesKey)
        #expect(DictationTextPreferences.hasDomainProfiles(in: defaults, for: "com.apple.Safari"))
        #expect(DictationBrowserURLReader.activeHost(
            processID: 42, bundleIdentifier: "com.apple.Safari", defaults: defaults, ownProcessID: 42) == nil)
        #expect(DictationBrowserURLReader.activeHost(
            processID: 99, bundleIdentifier: "com.apple.dt.Xcode", defaults: defaults, ownProcessID: 42) == nil)
    }

    @Test
    func browserDomainProfilesPersistSortUniquelyAndApplyMatchingModeAndCodePreservation() async throws {
        let safari = "com.apple.Safari"
        let suiteName = "browser-settings-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let model = DictationTextSettingsModel(defaults: defaults, temporary: true)

        model.setProfile(bundleIdentifier: safari, mode: .literal)
        #expect(model.addDomainProfile(bundleIdentifier: safari, rawDomain: "https://www.GitHub.com/org/repo"))
        #expect(model.addDomainProfile(bundleIdentifier: safari, rawDomain: "mail.google.com"))
        #expect(!model.addDomainProfile(bundleIdentifier: safari, rawDomain: "not a domain"))
        #expect(!model.addDomainProfile(bundleIdentifier: "com.apple.dt.Xcode", rawDomain: "github.com"))

        // Sorted deterministically: browser-wide fallback first, then domains alphabetically.
        #expect(model.profiles.map(\.id) == [
            "com.apple.Safari",
            "com.apple.Safari#github.com",
            "com.apple.Safari#mail.google.com"
        ])
        let githubProfile = try #require(model.profiles.first { $0.domain == "github.com" })
        #expect(githubProfile.mode == .clean)
        #expect(githubProfile.keepsCodeTokens == true)

        let gmailProfile = try #require(model.profiles.first { $0.domain == "mail.google.com" })
        #expect(gmailProfile.mode == .polish)
        #expect(gmailProfile.polishRecipeID == "builtin.formal")

        let encoded = try DictationTextPreferences.encodeProfiles(model.profiles)

        // Session 1: github.com applies Clean + code preservation.
        let githubHarness = DictationControllerHarness(text: "um check the fetchData flag")
        defer { githubHarness.controller.cancel() }
        githubHarness.set(encoded, forKey: DictationTextPreferences.profilesKey)

        var githubDeps = githubHarness.dependencies
        githubDeps.captureDestination = { [weak githubHarness] in
            CapturedDictationDestination(
                name: "Safari", bundleIdentifier: safari, activeDomain: "github.com", canRetry: true
            ) { text in
                githubHarness?.insertions.append(text)
                return .verified
            }
        }
        try await dictate(githubHarness, githubDeps)
        try await eventually { githubHarness.insertions.count == 1 }
        #expect(githubHarness.insertions == ["check the fetchData flag"])

        // Session 2 (independent harness): unmatched domain falls back to Safari's browser-wide Literal profile.
        let fallbackHarness = DictationControllerHarness(text: "um keep literal words here")
        defer { fallbackHarness.controller.cancel() }
        fallbackHarness.set(encoded, forKey: DictationTextPreferences.profilesKey)

        var fallbackDeps = fallbackHarness.dependencies
        fallbackDeps.captureDestination = { [weak fallbackHarness] in
            CapturedDictationDestination(
                name: "Safari", bundleIdentifier: safari, activeDomain: "example.org", canRetry: true
            ) { text in
                fallbackHarness?.insertions.append(text)
                return .verified
            }
        }
        try await dictate(fallbackHarness, fallbackDeps)
        try await eventually { fallbackHarness.insertions.count == 1 }
        #expect(fallbackHarness.insertions == ["um keep literal words here"])
    }

    private func eventually(_ condition: @MainActor () -> Bool) async throws {
        _ = await TestPolling.until(condition)
        try #require(condition(), "The real controller must reach the asserted lifecycle boundary")
    }
}
