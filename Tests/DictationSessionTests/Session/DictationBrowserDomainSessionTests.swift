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
        let browserWindow = DictationBrowserURLReader.SyntheticNode(role: "AXWindow")
        let outerTab = DictationBrowserURLReader.SyntheticNode(
            role: "AXWebArea", urlString: "https://github.com/org/repo?token=secret", parent: browserWindow)
        let crossOriginIframe = DictationBrowserURLReader.SyntheticNode(
            role: "AXWebArea", urlString: "https://embed.example.net/comment-widget", parent: outerTab)
        let input = DictationBrowserURLReader.SyntheticNode(
            role: "AXTextArea", parent: crossOriginIframe)
        #expect(DictationBrowserURLReader.activeHostFromFocused(input) == .host("github.com"))

        // Traversal reaching AXApplication also counts as complete, and a chrome field without an AXWebArea returns .noPage.
        let browserApp = DictationBrowserURLReader.SyntheticNode(role: "AXApplication")
        let appScopedTab = DictationBrowserURLReader.SyntheticNode(
            role: "AXWebArea", urlString: "https://linear.app/issues", parent: browserApp)
        let appScopedInput = DictationBrowserURLReader.SyntheticNode(role: "AXTextField", parent: appScopedTab)
        #expect(DictationBrowserURLReader.activeHostFromFocused(appScopedInput) == .host("linear.app"))
        let addressBar = DictationBrowserURLReader.SyntheticNode(role: "AXTextField", parent: browserWindow)
        #expect(DictationBrowserURLReader.activeHostFromFocused(addressBar) == .noPage)

        // Cyclic parent/child graphs terminate cleanly without hanging or returning a partial host.
        let cycleA = DictationBrowserURLReader.SyntheticNode(role: "AXGroup")
        let cycleB = DictationBrowserURLReader.SyntheticNode(role: "AXGroup", parent: cycleA)
        cycleA.parent = cycleB
        cycleA.children = [cycleB]
        cycleB.children = [cycleA]
        #expect(DictationBrowserURLReader.activeHostFromFocused(cycleA) == .incomplete)
        #expect(DictationBrowserURLReader.activeHostInWindow(cycleA) == nil)

        let cyclicWebA = DictationBrowserURLReader.SyntheticNode(
            role: "AXWebArea", urlString: "https://embed.example.net/cycle")
        let cyclicWebB = DictationBrowserURLReader.SyntheticNode(role: "AXGroup", parent: cyclicWebA)
        cyclicWebA.parent = cyclicWebB
        #expect(DictationBrowserURLReader.activeHostFromFocused(cyclicWebA) == .incomplete)

        // Wide browser container with >32 sibling tabs/controls still finds the active AXWebArea.
        let toolbarItems = (0..<40).map { _ in DictationBrowserURLReader.SyntheticNode(role: "AXButton") }
        let deepWeb = DictationBrowserURLReader.SyntheticNode(
            role: "AXWebArea", urlString: "https://linear.app/team/issue/123?view=board")
        let window = DictationBrowserURLReader.SyntheticNode(
            role: "AXWindow", children: toolbarItems + [deepWeb])
        #expect(DictationBrowserURLReader.activeHostInWindow(window) == "linear.app")

        // Refuses Secreteo's own PID even when Safari has a saved domain rule, and skips non-browsers.
        let suite = ScratchDefaults("browser-domain")
        defer { suite.remove() }
        let defaults = suite.defaults
        #expect(!DictationTextPreferences.hasDomainProfiles(in: defaults, for: "com.apple.Safari"))
        try DictationTextPreferences.storeProfiles([
            DictationApplicationTextProfile(bundleIdentifier: "com.apple.Safari", domain: "github.com", mode: .clean)
        ], in: defaults, temporary: false)
        #expect(DictationTextPreferences.hasDomainProfiles(in: defaults, for: "com.apple.Safari"))
        #expect(DictationBrowserURLReader.activeHost(
            processID: 42, bundleIdentifier: "com.apple.Safari", defaults: defaults, ownProcessID: 42) == nil)
        #expect(DictationBrowserURLReader.activeHost(
            processID: 99, bundleIdentifier: "com.apple.dt.Xcode", defaults: defaults, ownProcessID: 42) == nil)
    }

    @Test
    func webAreaReaderDiscardsIframeHostWhenAncestorWalkIsIncomplete() {
        let iframe = DictationBrowserURLReader.SyntheticNode(
            role: "AXWebArea", urlString: "https://embed.example.net/widget")
        let fieldInDetachedIframe = DictationBrowserURLReader.SyntheticNode(
            role: "AXTextArea", parent: iframe)
        let outerTab = DictationBrowserURLReader.SyntheticNode(
            role: "AXWebArea", urlString: "https://github.com/org/repo", children: [iframe])
        let window = DictationBrowserURLReader.SyntheticNode(
            role: "AXWindow", children: [outerTab])

        // Broken parent link stops before AXWindow, so the iframe host must be discarded
        // and the combined walk-then-tree entry point resolves the outer tab instead.
        let syntheticInspector = DictationBrowserURLReader.Inspector<DictationBrowserURLReader.SyntheticNode>(
            role: \.role, urlString: \.urlString, parent: \.parent, children: \.children)
        #expect(DictationBrowserURLReader.activeHostFromFocused(fieldInDetachedIframe) == .incomplete)
        #expect(DictationBrowserURLReader.activeHost(
            focused: fieldInDetachedIframe, window: { window }, inspector: syntheticInspector) == "github.com")

        // Depth truncation before reaching AXWindow discards the partial iframe host without extra parent reads.
        let deepWindow = DictationBrowserURLReader.SyntheticNode(role: "AXWindow")
        let deepTab = DictationBrowserURLReader.SyntheticNode(
            role: "AXWebArea", urlString: "https://github.com/org/repo", parent: deepWindow)
        let deepIframe = DictationBrowserURLReader.SyntheticNode(
            role: "AXWebArea", urlString: "https://embed.example.net/form", parent: deepTab)
        let deepField = DictationBrowserURLReader.SyntheticNode(
            role: "AXTextArea", parent: deepIframe)
        #expect(DictationBrowserURLReader.activeHostFromFocused(deepField, maximumDepth: 1) == .incomplete)
        #expect(DictationBrowserURLReader.activeHostFromFocused(deepField, maximumDepth: 2) == .incomplete)
        #expect(DictationBrowserURLReader.activeHostFromFocused(deepField, maximumDepth: 3) == .host("github.com"))

        // Mid-walk deadline expiry AFTER visiting the iframe discards its host and does not fall back when expired.
        let baseNow = ContinuousClock.now
        var currentNow = baseNow
        let deadline = baseNow + .milliseconds(35)
        let tickingInspector = DictationBrowserURLReader.Inspector<DictationBrowserURLReader.SyntheticNode>(
            role: \.role,
            urlString: \.urlString,
            parent: { node in
                if node === deepIframe { currentNow = deadline }
                return node.parent
            },
            children: \.children)
        #expect(DictationBrowserURLReader.activeHostInAncestors(
            from: deepField, inspector: tickingInspector, deadline: deadline, now: { currentNow }) == .incomplete)
        currentNow = baseNow
        #expect(DictationBrowserURLReader.activeHost(
            focused: deepField, window: { window }, inspector: tickingInspector,
            deadline: deadline, now: { currentNow }) == nil)

        // An outer AXWebArea without an HTTP(S) host (file:// or nil URL) clears any inner iframe host
        // and prevents the window-tree fallback from descending into child iframes.
        for outerURL in [nil, "file:///tmp/index.html"] {
            let localWindow = DictationBrowserURLReader.SyntheticNode(role: "AXWindow")
            let localPage = DictationBrowserURLReader.SyntheticNode(
                role: "AXWebArea", urlString: outerURL, parent: localWindow)
            let embeddedIframe = DictationBrowserURLReader.SyntheticNode(
                role: "AXWebArea", urlString: "https://embed.example.net/widget", parent: localPage)
            let embeddedField = DictationBrowserURLReader.SyntheticNode(
                role: "AXTextArea", parent: embeddedIframe)
            localPage.children = [embeddedIframe]
            localWindow.children = [localPage]
            #expect(DictationBrowserURLReader.activeHostFromFocused(embeddedField) == .unhostedPage)
            #expect(DictationBrowserURLReader.activeHost(
                focused: embeddedField, window: { localWindow }, inspector: syntheticInspector) == nil)
        }
    }

    @Test
    func anUnhostedFocusedPageDoesNotTakeTheOtherSplitPanesRule() {
        let syntheticInspector = DictationBrowserURLReader.Inspector<DictationBrowserURLReader.SyntheticNode>(
            role: \.role, urlString: \.urlString, parent: \.parent, children: \.children)
        let splitWindow = DictationBrowserURLReader.SyntheticNode(role: "AXWindow")
        let mailPane = DictationBrowserURLReader.SyntheticNode(
            role: "AXWebArea", urlString: "https://mail.google.com/", parent: splitWindow)
        let notesPane = DictationBrowserURLReader.SyntheticNode(
            role: "AXWebArea", urlString: "file:///notes.html", parent: splitWindow)
        let notesField = DictationBrowserURLReader.SyntheticNode(role: "AXTextArea", parent: notesPane)
        splitWindow.children = [mailPane, notesPane]
        #expect(DictationBrowserURLReader.activeHost(
            focused: notesField, window: { splitWindow }, inspector: syntheticInspector) == nil)
    }

    @Test
    func webAreaReaderSeesThroughABrowserInterfacePage() {
        let window = DictationBrowserURLReader.SyntheticNode(role: "AXWindow")
        let browserUI = DictationBrowserURLReader.SyntheticNode(
            role: "AXWebArea", urlString: "chrome-extension://mpognobbkildjkofajifpdfhcoklimli/browser.html",
            parent: window)
        let tab = DictationBrowserURLReader.SyntheticNode(
            role: "AXWebArea", urlString: "https://github.com/org/repo", parent: browserUI)
        let field = DictationBrowserURLReader.SyntheticNode(role: "AXTextArea", parent: tab)
        browserUI.children = [tab]
        window.children = [browserUI]
        #expect(DictationBrowserURLReader.activeHostFromFocused(field) == .host("github.com"))
        #expect(DictationBrowserURLReader.activeHostInWindow(window) == "github.com")

        let addressBar = DictationBrowserURLReader.SyntheticNode(role: "AXTextField", parent: browserUI)
        #expect(DictationBrowserURLReader.activeHostFromFocused(addressBar) == .noPage)
    }

    @Test
    func browserDomainProfilesPersistSortUniquelyAndApplyMatchingModeAndCodePreservation() async throws {
        let safari = "com.apple.Safari"
        let suite = ScratchDefaults("browser-settings")
        defer { suite.remove() }
        let defaults = suite.defaults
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

        // Session 1: github.com applies Clean + code preservation.
        let githubHarness = DictationControllerHarness(text: "um check the fetchData flag")
        defer { githubHarness.controller.cancel() }
        try DictationTextPreferences.storeProfiles(model.profiles, in: githubHarness.defaults, temporary: true)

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
        try DictationTextPreferences.storeProfiles(model.profiles, in: fallbackHarness.defaults, temporary: true)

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
