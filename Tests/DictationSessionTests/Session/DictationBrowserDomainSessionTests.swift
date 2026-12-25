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

        // Refuses Secreteo's own PID even when Safari has a saved domain rule, and skips apps without website rules.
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
    func aDeeplyNestedFieldKeepsItsOwnPagesRuleInSplitView() {
        typealias Node = DictationBrowserURLReader.SyntheticNode
        let window = Node(role: "AXWindow")
        let left = Node(role: "AXWebArea", urlString: "https://example.org", parent: window)
        let right = Node(role: "AXWebArea", urlString: "https://github.com/org/repo", parent: window)
        window.children = [left, right]
        let field = (0..<120).reduce(right) { parent, _ in Node(role: "AXGroup", parent: parent) }
        let inspector = DictationBrowserURLReader.Inspector<Node>(
            role: \.role, urlString: \.urlString, parent: \.parent, children: \.children)
        #expect(DictationBrowserURLReader.activeHost(
            focused: field, window: { window }, inspector: inspector) == "github.com")
    }

    /// The climb takes 40.8 ms: 102 roles, 101 parents and one URL at 0.2 ms each.
    @Test(arguments: [(left: 41, host: "github.com"), (left: 40, host: nil)])
    func aSlowDeepClimbUsesAllTheTimeLeft(left: Int, host expected: String?) {
        typealias Node = DictationBrowserURLReader.SyntheticNode
        let window = Node(role: "AXWindow")
        let page = Node(role: "AXWebArea", urlString: "https://github.com/org/repo", parent: window)
        window.children = (0..<60).map { _ in Node(role: "AXButton") } + [page]
        let field = (0..<100).reduce(page) { parent, _ in Node(role: "AXGroup", parent: parent) }
        let start = ContinuousClock.now
        let deadline = start + .milliseconds(left)
        var now = start
        func slow<Value>(_ read: @escaping (Node) -> Value) -> (Node) -> Value {
            { node in
                now += .microseconds(200)
                return read(node)
            }
        }
        let inspector = DictationBrowserURLReader.Inspector<Node>(
            role: slow(\.role), urlString: slow(\.urlString), parent: slow(\.parent), children: slow(\.children))
        var searched = false
        let host = DictationBrowserURLReader.activeHost(
            focused: field, window: { searched = true; return window }, inspector: inspector,
            deadline: deadline, now: { now })
        #expect(host == expected)
        #expect(!searched)
    }

    enum SlowRead: CaseIterable { case role, url, parent }

    @Test(arguments: SlowRead.allCases)
    func oneSlowReadStillFindsTheHost(_ slow: SlowRead) {
        typealias Node = DictationBrowserURLReader.SyntheticNode
        let window = Node(role: "AXWindow")
        let page = Node(role: "AXWebArea", urlString: "https://github.com/org/repo", parent: window)
        let field = Node(role: "AXTextArea", parent: page)
        let start = ContinuousClock.now
        var now = start
        func read<Value>(_ kind: SlowRead, _ value: @escaping (Node) -> Value) -> (Node) -> Value {
            { node in
                if kind == slow, node === page { now += .milliseconds(100) }
                return value(node)
            }
        }
        let inspector = DictationBrowserURLReader.Inspector<Node>(
            role: read(.role, \.role), urlString: read(.url, \.urlString),
            parent: read(.parent, \.parent), children: \.children)
        #expect(DictationBrowserURLReader.activeHost(
            focused: field, window: { nil }, inspector: inspector,
            deadline: start + DictationBrowserURLReader.timeBudget, now: { now }) == "github.com")
        #expect(now == start + .milliseconds(100))
    }

    @Test(arguments: [300, 60, 6])
    func aReadThatTimesOutOutlastsTheDeadline(milliseconds: Int) throws {
        let now = ContinuousClock.now
        let timeout = try #require(DictationBrowserURLReader.remainingMessagingTimeout(
            until: now + .milliseconds(milliseconds), now: now))
        #expect(Double(timeout) > Double(milliseconds) / 1_000)
        #expect(DictationBrowserURLReader.remainingMessagingTimeout(until: now, now: now) == nil)
    }

    /// Two panes side by side; the right one holds a field and an iframe with another.
    private struct SplitView {
        typealias Node = DictationBrowserURLReader.SyntheticNode
        let window = Node(role: "AXWindow")
        let left: Node
        let right: Node
        let addressBar: Node
        let field: Node
        let embeddedField: Node

        init() {
            left = Node(role: "AXWebArea", urlString: "https://left.example", parent: window)
            right = Node(role: "AXWebArea", urlString: "https://right.example", parent: window)
            addressBar = Node(role: "AXTextField", parent: window)
            field = Node(role: "AXTextArea", parent: right)
            let iframe = Node(role: "AXWebArea", urlString: "https://embed.example", parent: right)
            embeddedField = Node(role: "AXTextArea", parent: iframe)
            window.children = [left, right]
        }

        let inspector = DictationBrowserURLReader.Inspector<Node>(
            role: \.role, urlString: \.urlString, parent: \.parent, children: \.children)
    }

    enum TimedOutRead: CaseIterable { case outerPageRole, splitPaneRole, otherPaneURL }

    @Test(arguments: TimedOutRead.allCases)
    func aReadThatTimesOutNeverGivesAnotherPagesHost(_ timedOut: TimedOutRead) {
        let view = SplitView()
        let start = ContinuousClock.now
        let deadline = start + DictationBrowserURLReader.timeBudget
        var now = start
        func timeOut() -> String? {
            let timeout = DictationBrowserURLReader.remainingMessagingTimeout(until: deadline, now: now) ?? 0
            now += .seconds(Double(timeout))
            return nil
        }
        let focus = switch timedOut {
        case .outerPageRole: view.embeddedField
        case .splitPaneRole: view.field
        case .otherPaneURL: nil as SplitView.Node?
        }
        let inspector = DictationBrowserURLReader.Inspector<SplitView.Node>(
            role: { timedOut != .otherPaneURL && $0 === view.right ? timeOut() : $0.role },
            urlString: { timedOut == .otherPaneURL && $0 === view.left ? timeOut() : $0.urlString },
            parent: \.parent, children: \.children)
        #expect(DictationBrowserURLReader.activeHost(
            focused: focus, currentFocus: { focus }, window: { view.window }, inspector: inspector,
            deadline: deadline, now: { now }) == nil)
        #expect(now > start)
    }

    /// A window with one page, and a field whose link to that page cannot be read.
    private struct SinglePage {
        typealias Node = DictationBrowserURLReader.SyntheticNode
        let window = Node(role: "AXWindow")
        let page: Node
        let field = Node(role: "AXTextArea")

        init() {
            page = Node(role: "AXWebArea", urlString: "https://github.com/org/repo", parent: window)
            window.children = [Node(role: "AXToolbar"), page]
        }
    }

    @Test
    func aCapturedFieldNamesItsOwnPageWhereverTheFocusIs() {
        let view = SplitView()
        var searched = false
        func host(field: SplitView.Node, focus: SplitView.Node?) -> String? {
            DictationBrowserURLReader.activeHost(
                focused: field, currentFocus: { focus }, window: { searched = true; return SinglePage().window },
                inspector: view.inspector)
        }
        for focus in [view.left, view.addressBar, nil] {
            let own = host(field: view.field, focus: focus)
            let embedded = host(field: view.embeddedField, focus: focus)
            // The only page of the window may be the tab the user moved to.
            let unknown = host(field: SplitView.Node(role: "AXTextArea"), focus: focus)
            #expect(own == "right.example")
            #expect(embedded == "right.example")
            #expect(unknown == nil)
        }
        #expect(!searched)
    }

    @Test
    func aFocusThatMovesDuringTheWindowSearchGivesNoHost() {
        let view = SplitView()
        let single = SinglePage()
        func host(movingTo next: SplitView.Node) -> String? {
            var focus = single.field
            return DictationBrowserURLReader.activeHost(
                focused: single.field, currentFocus: { focus },
                window: { focus = next; return single.window }, inspector: view.inspector)
        }
        let unmoved = host(movingTo: single.field)
        let moved = host(movingTo: view.field)
        #expect(unmoved == "github.com")
        #expect(moved == nil)

        // A second read that times out proves nothing, even when no field was focused before either.
        let deadline = ContinuousClock.now + DictationBrowserURLReader.timeBudget
        var now = ContinuousClock.now
        var reads = 0
        let unproven = DictationBrowserURLReader.activeHost(
            focused: nil,
            currentFocus: {
                reads += 1
                if reads == 2 { now = deadline }
                return nil
            },
            window: { single.window }, inspector: view.inspector, deadline: deadline, now: { now })
        #expect(unproven == nil)
        #expect(reads == 2)
    }

    @Test
    func withoutACapturedFieldTheFocusedPaneGivesTheHost() {
        let view = SplitView()
        func host(first: SplitView.Node?, then second: SplitView.Node?, window: SplitView.Node?) -> String? {
            var reads = [first, second]
            return DictationBrowserURLReader.activeHost(
                focused: nil, currentFocus: { reads.count > 1 ? reads.removeFirst() : reads[0] },
                window: { window }, inspector: view.inspector)
        }
        let focused = host(first: view.field, then: view.field, window: view.window)
        #expect(focused == "right.example")
        // The browser starts to report the field while the window is searched.
        for window in [view.window, SinglePage().window, nil] {
            let late = host(first: nil, then: view.field, window: window)
            #expect(late == "right.example")
        }
        let moved = host(first: SplitView.Node(role: "AXTextArea"), then: view.field, window: SinglePage().window)
        #expect(moved == nil)
        let unknownInSplitView = host(first: nil, then: nil, window: view.window)
        let unknownInSinglePage = host(first: nil, then: nil, window: SinglePage().window)
        #expect(unknownInSplitView == nil)
        #expect(unknownInSinglePage == "github.com")
    }

    @Test
    func aFieldOutsideEveryPageGivesNoHost() {
        let view = SplitView()
        let single = SinglePage()
        func host(focus: SplitView.Node) -> String? {
            DictationBrowserURLReader.activeHost(
                focused: focus, currentFocus: { focus }, window: { single.window }, inspector: view.inspector)
        }
        let addressBar = host(focus: SplitView.Node(role: "AXTextField", parent: single.window))
        // Focus on the window itself does not say where the field is.
        let window = host(focus: single.window)
        #expect(addressBar == nil)
        #expect(window == "github.com")
    }

    enum BrokenClimb: CaseIterable { case stalled, parent, outerPageRole }

    @Test(arguments: BrokenClimb.allCases)
    func aClimbThatBreaksNeverGivesAnotherPagesHost(_ broken: BrokenClimb) {
        let view = SplitView()
        let deepField = (0..<100).reduce(view.right) { parent, _ in SplitView.Node(role: "AXGroup", parent: parent) }
        let field = broken == .stalled ? deepField : view.embeddedField
        var hosts: Set<String?> = []
        var searches = 0
        for stall in broken == .stalled ? Array(200...300) : [0] {
            let start = ContinuousClock.now
            var now = start + .milliseconds(stall)
            func slow<Value>(_ read: @escaping (SplitView.Node) -> Value) -> (SplitView.Node) -> Value {
                { node in
                    now += .microseconds(200)
                    return read(node)
                }
            }
            let inspector = DictationBrowserURLReader.Inspector<SplitView.Node>(
                role: slow { broken == .outerPageRole && $0 === view.right ? nil : $0.role },
                urlString: slow(\.urlString),
                parent: slow { broken == .parent && $0 === view.right ? nil : $0.parent },
                children: slow(\.children))
            hosts.insert(DictationBrowserURLReader.activeHost(
                focused: field, currentFocus: { field }, window: { searches += 1; return view.window },
                inspector: inspector, deadline: start + DictationBrowserURLReader.timeBudget, now: { now }))
        }
        #expect(hosts == (broken == .stalled ? ["right.example", nil] : [nil]))
        // A climb that runs out of time leaves none to search with.
        #expect((searches == 0) == (broken == .stalled))
    }

    @Test
    func aWindowGivesAHostOnlyWhenEveryPageAgrees() {
        typealias Node = DictationBrowserURLReader.SyntheticNode
        func page(_ url: String?, _ children: [Node] = []) -> Node {
            Node(role: "AXWebArea", urlString: url, children: children)
        }
        func host(_ children: [Node]) -> String? {
            DictationBrowserURLReader.activeHostInWindow(Node(role: "AXWindow", children: children))
        }
        let github = page("https://github.com/a", [page("https://embed.example")])
        #expect(host([github]) == "github.com")
        #expect(host([github, page("https://github.com/b")]) == "github.com")
        #expect(host([github, page("https://example.org")]) == nil)
        #expect(host([github, page("file:///notes.html")]) == nil)
        #expect(host([github, page(nil)]) == nil)
        #expect(host([github, page("chrome-extension://panel/index.html")]) == nil)
        // The field may be in the extension's own page, and the site only a frame inside it.
        #expect(host([page("chrome-extension://options/index.html", [github])]) == nil)
        // What was not read could be another page.
        #expect(host([github, Node(role: nil)]) == nil)
        #expect(host([github] + (0..<DictationBrowserURLReader.maximumNodes).map { _ in Node(role: "AXButton") }) == nil)
        let deep = (0...DictationBrowserURLReader.maximumDepth).reduce(Node(role: "AXButton")) { child, _ in
            Node(role: "AXGroup", children: [child])
        }
        #expect(host([github, deep]) == nil)
        let window = Node(role: "AXWindow", children: [github, Node(role: "AXGroup")])
        let unread = DictationBrowserURLReader.Inspector<Node>(
            role: \.role, urlString: \.urlString, parent: \.parent,
            children: { $0.role == "AXGroup" ? nil : $0.children })
        #expect(DictationBrowserURLReader.activeHostInTree(root: window, inspector: unread) == nil)
    }

    @Test
    func aWaitThatRunsOutReportsTheTimeout() async {
        var timeouts = 0
        let unhosted = Task<String?, Never> { nil }
        let none = await DictationBrowserURLReader.awaitHost(unhosted, budget: .seconds(30)) { timeouts += 1 }
        #expect(none == nil)
        #expect(timeouts == 0)

        let gate = PreparationGate()
        let stalled = Task<String?, Never> {
            await gate.wait()
            return "github.com"
        }
        let late = await DictationBrowserURLReader.awaitHost(stalled, budget: .milliseconds(1)) { timeouts += 1 }
        gate.release()
        #expect(late == nil)
        #expect(stalled.isCancelled)
        #expect(timeouts == 1)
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
        let nestedUI = DictationBrowserURLReader.SyntheticNode(
            role: "AXWebArea", urlString: "chrome-extension://nested/panel.html", parent: browserUI)
        tab.parent = nestedUI
        #expect(DictationBrowserURLReader.activeHostFromFocused(field) == .host("github.com"))
        // Only the field's own ancestors tell a tab from a frame inside an extension's page.
        #expect(DictationBrowserURLReader.activeHostInWindow(window) == nil)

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

    @Test
    func asyncBrowserDomainStartsMicrophoneImmediatelyAppliesBeforeStopAndFallsBackOnDeadline() async throws {
        let safari = "com.apple.Safari"
        let profiles = [
            DictationApplicationTextProfile(bundleIdentifier: safari, mode: .literal),
            DictationApplicationTextProfile(
                bundleIdentifier: safari, domain: "github.com", mode: .clean, preservesCodeTokens: true)
        ]

        // Case 1: domain resolves after capture starts (120 ms) — beginCapture runs BEFORE the domain resolves,
        // and the website rule still applies before delivery once the host arrives.
        let slowHarness = DictationControllerHarness(text: "um check the fetchData flag")
        defer { slowHarness.controller.cancel() }
        try DictationTextPreferences.storeProfiles(profiles, in: slowHarness.defaults, temporary: true)

        var captureStartedBeforeDomain = false
        var domainResolved = false
        var appliedResolvedDomain: String?
        let domainTask = Task<String?, Never> {
            try? await Task.sleep(for: .milliseconds(120))
            return "github.com"
        }
        var slowDeps = slowHarness.dependencies
        let baseBeginCapture = slowDeps.beginCapture
        slowDeps.beginCapture = {
            captureStartedBeforeDomain = !domainResolved
            return baseBeginCapture()
        }
        slowDeps.captureDestination = { [weak slowHarness] in
            var dest = CapturedDictationDestination(
                name: "Safari", bundleIdentifier: safari, activeDomain: nil, canRetry: true
            ) { text in
                slowHarness?.insertions.append(text)
                return .verified
            }
            dest.domainTask = Task {
                let host = await domainTask.value
                await MainActor.run { domainResolved = true }
                return host
            }
            dest.applyResolvedDomain = { appliedResolvedDomain = $0 }
            return dest
        }

        slowHarness.controller.toggle(using: slowDeps)
        #expect(captureStartedBeforeDomain)
        try await eventually { slowHarness.controller.partialText == slowHarness.text }
        try await eventually { domainResolved }
        slowHarness.now = slowHarness.now.addingTimeInterval(1)
        slowHarness.controller.toggle(using: slowDeps)
        try await eventually { slowHarness.insertions.count == 1 }
        #expect(appliedResolvedDomain == "github.com")
        #expect(slowHarness.insertions == ["check the fetchData flag"])

        // Case 2: domain never arrives within the delivery budget — browser fallback (Literal) applies
        // and the pending domain lookup task is cancelled.
        let timeoutHarness = DictationControllerHarness(text: "um keep browser fallback")
        defer { timeoutHarness.controller.cancel() }
        timeoutHarness.controller.browserDomainAwaitBudget = .milliseconds(40)
        try DictationTextPreferences.storeProfiles(profiles, in: timeoutHarness.defaults, temporary: true)

        let stalledDomain = Task<String?, Never> {
            try? await Task.sleep(for: .seconds(5))
            return "github.com"
        }
        defer { stalledDomain.cancel() }
        var timeoutDeps = timeoutHarness.dependencies
        timeoutDeps.captureDestination = { [weak timeoutHarness] in
            var dest = CapturedDictationDestination(
                name: "Safari", bundleIdentifier: safari, activeDomain: nil, canRetry: true
            ) { text in
                timeoutHarness?.insertions.append(text)
                return .verified
            }
            dest.domainTask = stalledDomain
            return dest
        }

        try await dictate(timeoutHarness, timeoutDeps)
        try await eventually { timeoutHarness.insertions.count == 1 }
        #expect(stalledDomain.isCancelled)
        #expect(timeoutHarness.insertions == ["um keep browser fallback"])

        // Case 3: domain resolves AFTER stop is triggered, within deliveryAwaitBudget —
        // settleBrowserDomain still applies the website rule before the policy is sealed.
        let lateGate = PreparationGate()
        let lateHarness = DictationControllerHarness(text: "um check the fetchData flag")
        defer { lateHarness.controller.cancel() }
        lateHarness.controller.browserDomainAwaitBudget = .seconds(1)
        try DictationTextPreferences.storeProfiles(profiles, in: lateHarness.defaults, temporary: true)

        var lateDeps = lateHarness.dependencies
        let baseWait = lateDeps.waitForStopTail
        lateDeps.waitForStopTail = { duration in
            try await baseWait(duration)
            // Release the domain task right after stop completes so it settles inside settleBrowserDomain.
            Task {
                try? await Task.sleep(for: .milliseconds(25))
                lateGate.release()
            }
        }
        lateDeps.captureDestination = { [weak lateHarness] in
            var dest = CapturedDictationDestination(
                name: "Safari", bundleIdentifier: safari, activeDomain: nil, canRetry: true
            ) { text in
                lateHarness?.insertions.append(text)
                return .verified
            }
            dest.domainTask = Task {
                await lateGate.wait()
                return "github.com"
            }
            return dest
        }

        try await dictate(lateHarness, lateDeps)
        try await eventually { lateHarness.insertions.count == 1 }
        #expect(lateHarness.insertions == ["check the fetchData flag"])

        // Case 4: user manually switches mode before host arrives — manual mode stays,
        // while site-level code preservation still applies once the host resolves.
        let manualGate = PreparationGate()
        let manualHarness = DictationControllerHarness(text: "um check the fetchData flag")
        defer { manualHarness.controller.cancel() }
        let polishProfiles = [
            DictationApplicationTextProfile(bundleIdentifier: safari, mode: .literal),
            DictationApplicationTextProfile(
                bundleIdentifier: safari, domain: "github.com", mode: .polish, preservesCodeTokens: true)
        ]
        try DictationTextPreferences.storeProfiles(polishProfiles, in: manualHarness.defaults, temporary: true)

        var manualDeps = manualHarness.dependencies
        manualDeps.captureDestination = { [weak manualHarness] in
            var dest = CapturedDictationDestination(
                name: "Safari", bundleIdentifier: safari, activeDomain: nil, canRetry: true
            ) { text in
                manualHarness?.insertions.append(text)
                return .verified
            }
            dest.domainTask = Task {
                await manualGate.wait()
                return "github.com"
            }
            return dest
        }

        manualHarness.controller.toggle(using: manualDeps)
        try await eventually { manualHarness.controller.partialText == manualHarness.text }
        manualHarness.controller.selectTextMode(.clean)
        manualGate.release()
        try await eventually { manualHarness.controller.textPolicy.preservesCodeTokens }
        #expect(manualHarness.controller.textMode == .clean)
        manualHarness.now = manualHarness.now.addingTimeInterval(1)
        manualHarness.controller.toggle(using: manualDeps)
        try await eventually { manualHarness.insertions.count == 1 }
        #expect(manualHarness.insertions == ["check the fetchData flag"])
    }

    @Test
    func aWebsiteRulesLanguageReachesTheRecognizerWithoutHoldingTheMicrophone() async throws {
        let harness = DictationControllerHarness(text: "check the build")
        defer { harness.controller.cancel() }
        try DictationTextPreferences.storeProfiles([
            DictationApplicationTextProfile(bundleIdentifier: "com.apple.Safari", mode: .literal, language: .spanish),
            DictationApplicationTextProfile(
                bundleIdentifier: "com.apple.Safari", domain: "github.com", mode: .literal, language: .english)
        ], in: harness.defaults, temporary: true)
        let gate = PreparationGate()
        var acquired: [String?] = []
        var deps = harness.dependencies
        let acquire = deps.acquireRuntime
        deps.acquireRuntimeForLanguage = { language in
            acquired.append(language)
            return try await acquire()
        }
        deps.captureDestination = { [weak harness] in
            Self.safari(harness, domain: Task {
                await gate.wait()
                return "github.com"
            })
        }

        harness.controller.toggle(using: deps)
        try await eventually { harness.controller.microphone != nil }
        try await eventually { gate.started }
        #expect(acquired.isEmpty)
        gate.release()
        try await eventually { harness.controller.partialText == harness.text }
        #expect(harness.controller.textPolicy.languageOverride == .english)
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: deps)
        try await eventually { harness.insertions.count == 1 }
        #expect(acquired == ["en"])
    }

    @Test
    func theRecognizerWaitsForAWebsiteLanguageLongerThanDeliveryDoes() async throws {
        let harness = DictationControllerHarness(text: "um check the build")
        defer { harness.controller.cancel() }
        harness.controller.browserDomainAwaitBudget = .milliseconds(1)
        try Self.storeLanguageRules(in: harness)
        var acquired: [String?] = []
        var deps = harness.dependencies
        let acquire = deps.acquireRuntime
        deps.acquireRuntimeForLanguage = { language in
            acquired.append(language)
            return try await acquire()
        }
        deps.captureDestination = { [weak harness] in
            Self.safari(harness, domain: Task {
                try? await Task.sleep(for: .milliseconds(20))
                return "github.com"
            })
        }

        try await dictate(harness, deps)
        try await eventually { harness.insertions.count == 1 }
        #expect(acquired == ["en"])
        #expect(harness.insertions == ["check the build"])
    }

    @Test
    func aDictationStoppedDuringTheLanguageWaitIsDeliveredWithoutTheSite() async throws {
        let harness = DictationControllerHarness(text: "check the build")
        defer { harness.controller.cancel() }
        try Self.storeLanguageRules(in: harness)
        let gate = PreparationGate()
        defer { gate.release() }
        let lookup = Task<String?, Never> {
            await gate.wait()
            return "github.com"
        }
        var acquired: [String?] = []
        var deps = harness.dependencies
        let acquire = deps.acquireRuntime
        deps.acquireRuntimeForLanguage = { language in
            acquired.append(language)
            return try await acquire()
        }
        deps.captureDestination = { [weak harness] in Self.safari(harness, domain: lookup) }

        harness.controller.toggle(using: deps)
        try await eventually { harness.controller.phase == .listening && gate.started }
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: deps)
        try await eventually { harness.insertions.count == 1 }
        #expect(lookup.isCancelled)
        #expect(acquired == ["es"])
        #expect(harness.insertions == ["check the build"])
    }

    @Test
    func cancellingDuringTheLanguageWaitFreesTheNextDictation() async throws {
        let harness = DictationControllerHarness(text: "check the build")
        defer { harness.controller.cancel() }
        // The wait must end because of the cancellation, never because it ran out.
        harness.controller.browserDomainAwaitBudget = .seconds(60)
        try Self.storeLanguageRules(in: harness)
        let gate = PreparationGate()
        let lookup = Task<String?, Never> {
            await gate.wait()
            return "github.com"
        }
        var lookups = [lookup, Task { "example.org" }]
        var acquired: [String?] = []
        var deps = harness.dependencies
        let acquire = deps.acquireRuntime
        deps.acquireRuntimeForLanguage = { language in
            acquired.append(language)
            return try await acquire()
        }
        deps.captureDestination = { [weak harness] in Self.safari(harness, domain: lookups.removeFirst()) }

        harness.controller.toggle(using: deps)
        try await eventually { harness.controller.phase == .listening && gate.started }
        harness.controller.cancel()
        #expect(lookup.isCancelled)
        #expect(harness.controller.phase == .idle)

        harness.controller.toggle(using: deps)
        try await eventually { harness.controller.partialText == harness.text }
        // The abandoned lookup answers late, while the next dictation runs.
        gate.release()
        #expect(await lookup.value == "github.com")
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: deps)
        try await eventually { harness.insertions.count == 1 }
        #expect(harness.controller.destination?.activeDomain != "github.com")
        #expect(acquired == ["es"])
    }

    @Test
    func aMultilingualEngineLoadsWhileTheWebsitesLanguageIsPending() async throws {
        let harness = DictationControllerHarness(text: "check the build")
        defer { harness.controller.cancel() }
        harness.controller.browserDomainAwaitBudget = .seconds(60)
        try DictationTextPreferences.storeProfiles([
            DictationApplicationTextProfile(
                bundleIdentifier: "com.apple.Safari", domain: "github.com", mode: .literal, language: .english)
        ], in: harness.defaults, temporary: true)
        let gate = PreparationGate()
        var loads = 0
        var deps = harness.dependencies
        let acquire = deps.acquireRuntime
        deps.acquireRuntime = {
            loads += 1
            return try await acquire()
        }
        deps.captureDestination = { [weak harness] in
            Self.safari(harness, domain: Task {
                await gate.wait()
                return "github.com"
            })
        }

        harness.controller.toggle(using: deps)
        try await eventually { loads == 1 }
        #expect(harness.controller.textPolicy.languageOverride == nil)
        gate.release()
        try await eventually { harness.controller.partialText == harness.text }
        #expect(harness.controller.textPolicy.languageOverride == .english)
    }

    @Test
    func choosingOnlyATranslationTargetStillTakesTheWebsitesMode() async throws {
        let harness = DictationControllerHarness(text: "um check the build")
        defer { harness.controller.cancel() }
        try DictationTextPreferences.storeProfiles([
            DictationApplicationTextProfile(bundleIdentifier: "com.apple.Safari", mode: .literal),
            DictationApplicationTextProfile(bundleIdentifier: "com.apple.Safari", domain: "github.com", mode: .clean)
        ], in: harness.defaults, temporary: true)
        let gate = PreparationGate()
        var deps = harness.dependencies
        deps.captureDestination = { [weak harness] in
            Self.safari(harness, domain: Task {
                await gate.wait()
                return "github.com"
            })
        }

        harness.controller.toggle(using: deps)
        try await eventually { harness.controller.partialText == harness.text }
        harness.controller.selectTranslationTarget(.english)
        try await eventually { gate.started }
        gate.release()
        try await eventually { harness.controller.destination?.activeDomain == "github.com" }
        #expect(harness.controller.textMode == .clean)
        #expect(harness.controller.translationTarget == .english)
    }

    @Test
    func pasteLastAppliesTheWebsiteRuleBeforeInserting() async throws {
        let harness = DictationControllerHarness(text: "check the build")
        defer { harness.controller.cancel() }
        try await dictate(harness, harness.dependencies)
        try await eventually { harness.insertions.count == 1 && !harness.controller.isActive }

        var events: [String] = []
        var deps = harness.dependencies
        deps.captureDestination = {
            var destination = CapturedDictationDestination(
                name: "Safari", bundleIdentifier: "com.apple.Safari", canRetry: true
            ) { text in
                events.append("insert \(text)")
                return .verified
            }
            destination.domainTask = Task {
                try? await Task.sleep(for: .milliseconds(10))
                return "github.com"
            }
            destination.applyResolvedDomain = { events.append("domain \($0)") }
            return destination
        }

        #expect(harness.controller.pasteLastDictation(using: deps))
        try await eventually { events.count == 2 }
        #expect(events == ["domain github.com", "insert check the build"])
    }

    @Test
    func aHostThatArrivesAtDeliveryStartsNoScreenRead() async throws {
        let harness = DictationControllerHarness(text: "um check the build")
        defer { harness.controller.cancel() }
        harness.controller.browserDomainAwaitBudget = .seconds(1)
        harness.set(true, forKey: DictationScreenVocabularyReader.defaultsKey)
        try DictationTextPreferences.storeProfiles([
            DictationApplicationTextProfile(bundleIdentifier: "com.apple.Safari", mode: .literal),
            DictationApplicationTextProfile(bundleIdentifier: "com.apple.Safari", domain: "github.com", mode: .clean)
        ], in: harness.defaults, temporary: true)
        let gate = PreparationGate()
        var reads = 0
        var deps = harness.dependencies
        deps.readScreenVocabulary = { _ in
            await MainActor.run { reads += 1 }
            return []
        }
        deps.captureDestination = { [weak harness] in
            Self.safari(harness, domain: Task {
                await gate.wait()
                return "github.com"
            })
        }

        try await dictate(harness, deps)
        // The delivery wait retires the watcher, so from here only it can apply the host.
        try await eventually { gate.started && harness.controller.browserDomainWatcher == nil }
        gate.release()
        try await eventually { harness.insertions.count == 1 }
        #expect(harness.insertions == ["check the build"])
        #expect(reads == 0)
    }

    private static func storeLanguageRules(in harness: DictationControllerHarness) throws {
        try DictationTextPreferences.storeProfiles([
            DictationApplicationTextProfile(bundleIdentifier: "com.apple.Safari", mode: .literal, language: .spanish),
            DictationApplicationTextProfile(
                bundleIdentifier: "com.apple.Safari", domain: "github.com", mode: .clean, language: .english)
        ], in: harness.defaults, temporary: true)
    }

    private static func safari(
        _ harness: DictationControllerHarness?, domain: Task<String?, Never>
    ) -> CapturedDictationDestination {
        var destination = CapturedDictationDestination(
            name: "Safari", processID: 4242, bundleIdentifier: "com.apple.Safari", canRetry: true
        ) { text in
            harness?.insertions.append(text)
            return .verified
        }
        destination.domainTask = domain
        return destination
    }

    @Test
    func startResolutionReturnsNilWithoutDomainProfilesOrForOwnProcess() {
        let suite = ScratchDefaults("browser-start-resolution")
        defer { suite.remove() }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        #expect(DictationBrowserURLReader.startResolution(
            processID: ownPID, bundleIdentifier: "com.apple.Safari", defaults: suite.defaults) == nil)
        #expect(DictationBrowserURLReader.startResolution(
            processID: ownPID + 1, bundleIdentifier: "com.apple.Safari", defaults: suite.defaults) == nil)
        #expect(DictationBrowserURLReader.startResolution(
            processID: ownPID + 1, bundleIdentifier: "com.apple.dt.Xcode", defaults: suite.defaults) == nil)
    }

    @Test
    func shouldResolveAllowsAnyValidAppWithSavedWebsiteRulesAndSkipsAppsWithoutRules() async throws {
        #expect(DictationBrowserURLReader.shouldResolve(
            processID: 99, bundleIdentifier: "net.waterfox.waterfox", hasDomainProfiles: true, ownProcessID: 42))
        #expect(!DictationBrowserURLReader.shouldResolve(
            processID: 99, bundleIdentifier: "com.apple.dt.Xcode", hasDomainProfiles: false, ownProcessID: 42))
        #expect(!DictationBrowserURLReader.shouldResolve(
            processID: 0, bundleIdentifier: "net.waterfox.waterfox", hasDomainProfiles: true, ownProcessID: 42))
        #expect(!DictationBrowserURLReader.shouldResolve(
            processID: -1, bundleIdentifier: "net.waterfox.waterfox", hasDomainProfiles: true, ownProcessID: 42))
        var evaluatedHasProfiles = false
        let resolvedSelf = DictationBrowserURLReader.shouldResolve(
            processID: 42,
            bundleIdentifier: "net.waterfox.waterfox",
            hasDomainProfiles: { evaluatedHasProfiles = true; return true }(),
            ownProcessID: 42)
        #expect(!resolvedSelf)
        #expect(!evaluatedHasProfiles, "Self PID short-circuits before reading UserDefaults")
        #expect(!DictationBrowserURLReader.shouldResolve(
            processID: 99, bundleIdentifier: "invalid bundle id", hasDomainProfiles: true, ownProcessID: 42))
        #expect(!DictationBrowserURLReader.shouldResolve(
            processID: 99, bundleIdentifier: nil, hasDomainProfiles: true, ownProcessID: 42))

        let waterfox = "net.waterfox.waterfox"
        let harness = DictationControllerHarness(text: "um keep fetchData clean")
        defer { harness.controller.cancel() }
        try DictationTextPreferences.storeProfiles([
            DictationApplicationTextProfile(
                bundleIdentifier: waterfox, domain: "github.com", mode: .clean, preservesCodeTokens: true)
        ], in: harness.defaults, temporary: true)

        var deps = harness.dependencies
        deps.captureDestination = { [weak harness] in
            CapturedDictationDestination(
                name: "Waterfox", bundleIdentifier: waterfox, activeDomain: "github.com", canRetry: true
            ) { text in
                harness?.insertions.append(text)
                return .verified
            }
        }
        try await dictate(harness, deps)
        try await eventually { harness.insertions.count == 1 }
        #expect(harness.insertions == ["keep fetchData clean"])
    }

    private func eventually(_ condition: @MainActor () -> Bool) async throws {
        _ = await TestPolling.until(condition)
        try #require(condition(), "The real controller must reach the asserted lifecycle boundary")
    }
}
