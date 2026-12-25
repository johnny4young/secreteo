import ApplicationServices
import DictationKit
import Foundation
import os

/// Bounded Accessibility reader that resolves only the active page's hostname
/// (`AXWebArea` -> `AXURL` -> `host`) without Apple Events / Automation permissions,
/// and only when the user has configured at least one domain rule for that application.
enum DictationBrowserURLReader {
    static let maximumNodes = 400
    static let maximumDepth = 40
    /// Climbing reads one parent per hop, so nested pages can go far deeper than the tree search.
    static let maximumAncestors = 200
    /// A climb past `maximumDepth` leaves this much of the budget to search the window instead.
    static let treeSearchReserve: Duration = .milliseconds(15)
    static let timeBudget: Duration = .milliseconds(300)
    /// Maximum wait on delivery if the off-main-thread host lookup is still running.
    static let deliveryAwaitBudget: Duration = .milliseconds(75)
    /// Outlasts the lookup, because recognition that starts in the wrong language cannot be repaired later.
    static let languageAwaitBudget: Duration = timeBudget + .milliseconds(50)

    /// `AXUIElement` is a thread-safe Core Foundation IPC handle; boxing it transfers a captured
    /// focused element to the detached reader task. The reader never mutates the passed-in
    /// focused element's messaging timeout so delivery-time AX calls keep their own timeout.
    struct AXElementBox: @unchecked Sendable {
        let element: AXUIElement
    }

    final class SyntheticNode: Hashable {
        let role: String?
        let urlString: String?
        var parent: SyntheticNode?
        var children: [SyntheticNode]

        init(
            role: String?, urlString: String? = nil,
            parent: SyntheticNode? = nil, children: [SyntheticNode] = []
        ) {
            self.role = role
            self.urlString = urlString
            self.parent = parent
            self.children = children
        }

        static func == (lhs: SyntheticNode, rhs: SyntheticNode) -> Bool { lhs === rhs }
        func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
    }

    enum AncestorWalk: Equatable, Sendable {
        case host(String)
        /// The focused page has no web host, so no other page's rule applies.
        case unhostedPage
        /// The field belongs to the browser's own interface.
        case noPage
        /// The page that holds the field stays unknown.
        case incomplete
    }

    enum WebAreaPage: Equatable, Sendable {
        case hosted(String)
        case unhosted
        /// A browser drawing its own interface as a page (Vivaldi) wraps its tabs in one; see through it.
        case browserInterface
    }

    static func page(urlString raw: String?) -> WebAreaPage {
        guard let raw else { return .unhosted }
        if let host = DictationBrowserDomain.extractHost(fromURLString: raw) { return .hosted(host) }
        return raw.lowercased().hasPrefix("chrome-extension://") ? .browserInterface : .unhosted
    }

    struct Inspector<Node: Hashable> {
        let role: (Node) -> String?
        let urlString: (Node) -> String?
        let parent: (Node) -> Node?
        /// Nil when they could not be read.
        let children: (Node) -> [Node]?
    }

    static func shouldResolve(
        processID: pid_t,
        bundleIdentifier: String?,
        hasDomainProfiles: @autoclosure () -> Bool,
        ownProcessID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> Bool {
        guard processID > 0, processID != ownProcessID,
              let bundleIdentifier, DictationTextPreferences.isValidBundleIdentifier(bundleIdentifier),
              hasDomainProfiles()
        else { return false }
        return true
    }

    @MainActor
    static func startResolution(
        processID: pid_t,
        bundleIdentifier: String?,
        focusedElement: AXUIElement? = nil,
        defaults: UserDefaults,
        ownProcessID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> Task<String?, Never>? {
        guard shouldResolve(
            processID: processID,
            bundleIdentifier: bundleIdentifier,
            hasDomainProfiles: DictationTextPreferences.hasDomainProfiles(in: defaults, for: bundleIdentifier),
            ownProcessID: ownProcessID
        ) else { return nil }
        let boxedFocus = focusedElement.map(AXElementBox.init(element:))
        return Task.detached(priority: .userInitiated) {
            activeHost(
                processID: processID,
                bundleIdentifier: bundleIdentifier,
                focusedElement: boxedFocus?.element,
                hasDomainProfiles: true,
                ownProcessID: ownProcessID)
        }
    }

    @MainActor
    static func activeHost(
        processID: pid_t,
        bundleIdentifier: String?,
        focusedElement: AXUIElement? = nil,
        defaults: UserDefaults,
        ownProcessID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> String? {
        guard shouldResolve(
            processID: processID,
            bundleIdentifier: bundleIdentifier,
            hasDomainProfiles: DictationTextPreferences.hasDomainProfiles(in: defaults, for: bundleIdentifier),
            ownProcessID: ownProcessID
        ) else { return nil }
        return activeHost(
            processID: processID,
            bundleIdentifier: bundleIdentifier,
            focusedElement: focusedElement,
            hasDomainProfiles: true,
            ownProcessID: ownProcessID)
    }

    static func activeHost(
        processID: pid_t,
        bundleIdentifier: String?,
        focusedElement: AXUIElement? = nil,
        hasDomainProfiles: Bool,
        ownProcessID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> String? {
        guard !Task.isCancelled,
              shouldResolve(
                  processID: processID,
                  bundleIdentifier: bundleIdentifier,
                  hasDomainProfiles: hasDomainProfiles,
                  ownProcessID: ownProcessID),
              AXIsProcessTrusted() else { return nil }

        let deadline = ContinuousClock.now + timeBudget
        // Safari/WebKit host AXWebArea nodes in out-of-process WebContent helpers, so once the
        // window or focused element is pinned to the browser, descendants only guard against ownProcessID.
        let inspector = Inspector<AXUIElement>(
            role: {
                stringAttribute(
                    kAXRoleAttribute, of: $0, deadline: deadline, updatesTimeout: $0 !== focusedElement)
            },
            urlString: { urlAttribute(of: $0, deadline: deadline, updatesTimeout: $0 !== focusedElement) },
            parent: {
                parentElement(
                    of: $0, ownProcessID: ownProcessID, deadline: deadline,
                    updatesTimeout: $0 !== focusedElement)
            },
            children: { childElements(of: $0, ownProcessID: ownProcessID, deadline: deadline) })

        let host = activeHost(
            focused: focusedElement,
            currentFocus: { currentFocus(in: processID, deadline: deadline) },
            window: {
                guard !Task.isCancelled, let timeout = remainingMessagingTimeout(until: deadline) else { return nil }
                let appElement = AXUIElementCreateApplication(processID)
                guard AXUIElementSetMessagingTimeout(appElement, timeout) == .success else { return nil }
                return focusedOrMainWindow(in: appElement, expectedPID: processID, deadline: deadline)
            },
            inspector: inspector,
            deadline: deadline)
        if host == nil, !Task.isCancelled, ContinuousClock.now >= deadline { logTimeout() }
        return host
    }

    static func activeHostFromFocused(
        _ focused: SyntheticNode,
        maximumDepth depthLimit: Int = maximumAncestors,
        deadline: ContinuousClock.Instant = .now + timeBudget,
        now: () -> ContinuousClock.Instant = { .now }
    ) -> AncestorWalk {
        activeHostInAncestors(
            from: focused, inspector: syntheticInspector,
            maximumDepth: depthLimit, deadline: deadline, now: now)
    }

    static func activeHostInWindow(_ window: SyntheticNode) -> String? {
        activeHostInTree(root: window, inspector: syntheticInspector)
    }

    /// A host needs proof that its page holds the field: the field's own ancestors or, when they cannot
    /// be read, a window with a single site while the field keeps the focus.
    static func activeHost<Node: Hashable>(
        focused captured: Node?,
        currentFocus: (() -> Node?)? = nil,
        window resolveWindow: () -> Node?,
        inspector: Inspector<Node>,
        maximumNodes nodeLimit: Int = maximumNodes,
        deadline: ContinuousClock.Instant = .now + timeBudget,
        now: () -> ContinuousClock.Instant = { .now }
    ) -> String? {
        let readFocus = currentFocus ?? { captured }
        var focus = readFocus()
        while true {
            let holdsFocus = captured == nil || focus == captured
            // The reference just read is preferred: the captured one keeps its short delivery timeout.
            if let field = holdsFocus ? focus : captured {
                switch activeHostInAncestors(
                    from: field, inspector: inspector, deadline: deadline, now: now
                ) {
                case let .host(host): return host
                case .unhostedPage, .noPage: return nil
                case .incomplete: break
                }
            }
            guard holdsFocus, now() < deadline else { return nil }
            let host = resolveWindow().flatMap {
                activeHostInTree(
                    root: $0, inspector: inspector,
                    maximumNodes: nodeLimit, deadline: deadline, now: now)
            }
            // The search is not tied to the field, so a tab switched meanwhile would lend its host.
            let next = readFocus()
            guard now() < deadline else { return nil }
            if next == focus { return host }
            // A field that only now became readable can name its own page.
            guard focus == nil else { return nil }
            focus = next
        }
    }

    private static var syntheticInspector: Inspector<SyntheticNode> {
        Inspector(role: \.role, urlString: \.urlString, parent: \.parent, children: \.children)
    }

    static func activeHostInAncestors<Node: Hashable>(
        from start: Node,
        inspector: Inspector<Node>,
        maximumDepth depthLimit: Int = maximumAncestors,
        deadline: ContinuousClock.Instant = .now + timeBudget,
        now: () -> ContinuousClock.Instant = { .now }
    ) -> AncestorWalk {
        var current: Node? = start
        var seen: Set<Node> = []
        var hops = 0
        var outermostPage: WebAreaPage?
        while let node = current, hops <= depthLimit, !Task.isCancelled, now() < deadline {
            guard seen.insert(node).inserted else { return .incomplete }
            // An unread node could be the outer page.
            guard let role = inspector.role(node) else { return .incomplete }
            if role == "AXWebArea" {
                // An unhosted outer page overwrites too, so an inner iframe host never leaks.
                let page = page(urlString: inspector.urlString(node))
                if page != .browserInterface { outermostPage = page }
            }
            if role == kAXWindowRole as String || role == kAXApplicationRole as String {
                // Focus on the window itself names no field.
                guard hops > 0 else { return .incomplete }
                switch outermostPage {
                case let .hosted(host): return .host(host)
                case .unhosted: return .unhostedPage
                case .browserInterface, nil: return .noPage
                }
            }
            guard hops < depthLimit,
                  hops < maximumDepth || now() < deadline - treeSearchReserve
            else { return .incomplete }
            current = inspector.parent(node)
            hops += 1
        }
        return .incomplete
    }

    /// The host shared by every page under `root`. Nil when any page could belong to another site,
    /// which includes a tree that was not read to the end.
    static func activeHostInTree<Node: Hashable>(
        root: Node,
        inspector: Inspector<Node>,
        maximumNodes nodeLimit: Int = maximumNodes,
        maximumDepth depthLimit: Int = maximumDepth,
        deadline: ContinuousClock.Instant = .now + timeBudget,
        now: () -> ContinuousClock.Instant = { .now }
    ) -> String? {
        var queue: [(node: Node, depth: Int, interface: Node?)] = [(root, 0, nil)]
        var seen: Set<Node> = [root]
        var head = 0
        var host: String?
        // An interface page that wraps no tab, such as an extension's side panel, can hold the field itself.
        var interfacesWithoutPage: Set<Node> = []

        while head < queue.count {
            guard !Task.isCancelled, now() < deadline else { return nil }
            var (current, depth, interface) = queue[head]
            head += 1

            guard let role = inspector.role(current) else { return nil }
            if role == "AXWebArea" {
                switch page(urlString: inspector.urlString(current)) {
                case let .hosted(found):
                    guard host == nil || host == found else { return nil }
                    host = found
                    if let interface { interfacesWithoutPage.remove(interface) }
                    continue
                case .unhosted: return nil
                case .browserInterface:
                    interfacesWithoutPage.insert(current)
                    interface = current
                }
            }
            guard depth < depthLimit, let children = inspector.children(current) else { return nil }
            for child in children where seen.insert(child).inserted {
                guard queue.count < nodeLimit else { return nil }
                queue.append((child, depth + 1, interface))
            }
        }
        return interfacesWithoutPage.isEmpty ? host : nil
    }

    /// All the time left plus a margin, with no cap: a timeout reads as a missing attribute, so a
    /// shorter one would give up on a page that can still answer in time.
    static func remainingMessagingTimeout(
        until deadline: ContinuousClock.Instant, now: ContinuousClock.Instant = .now
    ) -> Float? {
        guard !Task.isCancelled else { return nil }
        let remaining = now.duration(to: deadline)
        guard remaining > .zero else { return nil }
        let seconds = Double(remaining.components.seconds)
            + Double(remaining.components.attoseconds) / 1e18
        return Float(seconds + 0.005)
    }

    private static func currentFocus(in processID: pid_t, deadline: ContinuousClock.Instant) -> AXUIElement? {
        guard let timeout = remainingMessagingTimeout(until: deadline) else { return nil }
        let owner = AXUIElementCreateApplication(processID)
        _ = AXUIElementSetMessagingTimeout(owner, timeout)
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(owner, kAXFocusedUIElementAttribute as CFString, &value)
        guard status == .success, let value else { return nil }
        return TextInserter.checkedCFValue(value, as: .accessibilityElement)
    }

    private static func focusedOrMainWindow(
        in appElement: AXUIElement, expectedPID: pid_t, deadline: ContinuousClock.Instant
    ) -> AXUIElement? {
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            guard let timeout = remainingMessagingTimeout(until: deadline) else { return nil }
            _ = AXUIElementSetMessagingTimeout(appElement, timeout)
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(appElement, attribute as CFString, &value)
            guard status == .success, let value,
                  let window = TextInserter.checkedCFValue(value, as: .accessibilityElement) else { continue }
            var winPID: pid_t = 0
            guard AXUIElementGetPid(window, &winPID) == .success, winPID == expectedPID else { continue }
            if let windowTimeout = remainingMessagingTimeout(until: deadline) {
                _ = AXUIElementSetMessagingTimeout(window, windowTimeout)
            }
            return window
        }
        return nil
    }

    private static func parentElement(
        of element: AXUIElement,
        ownProcessID: pid_t,
        deadline: ContinuousClock.Instant,
        updatesTimeout: Bool
    ) -> AXUIElement? {
        guard let timeout = remainingMessagingTimeout(until: deadline) else { return nil }
        if updatesTimeout { _ = AXUIElementSetMessagingTimeout(element, timeout) }
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &value)
        guard status == .success, let value,
              let parent = TextInserter.checkedCFValue(value, as: .accessibilityElement) else { return nil }
        var parentPID: pid_t = 0
        guard AXUIElementGetPid(parent, &parentPID) == .success,
              parentPID > 0, parentPID != ownProcessID else { return nil }
        if let parentTimeout = remainingMessagingTimeout(until: deadline) {
            _ = AXUIElementSetMessagingTimeout(parent, parentTimeout)
        }
        return parent
    }

    private static func childElements(
        of element: AXUIElement,
        ownProcessID: pid_t,
        deadline: ContinuousClock.Instant
    ) -> [AXUIElement]? {
        var status = AXError.success
        for attribute in [kAXVisibleChildrenAttribute, kAXChildrenAttribute] {
            guard let timeout = remainingMessagingTimeout(until: deadline) else { return nil }
            _ = AXUIElementSetMessagingTimeout(element, timeout)
            var value: CFTypeRef?
            status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
            guard status == .success, let array = value as? [AnyObject], !array.isEmpty else { continue }
            var result: [AXUIElement] = []
            for item in array.prefix(maximumNodes) {
                guard let child = TextInserter.checkedCFValue(item as CFTypeRef, as: .accessibilityElement)
                else { continue }
                var childPID: pid_t = 0
                guard AXUIElementGetPid(child, &childPID) == .success,
                      childPID > 0, childPID != ownProcessID else { continue }
                if let childTimeout = remainingMessagingTimeout(until: deadline) {
                    _ = AXUIElementSetMessagingTimeout(child, childTimeout)
                }
                result.append(child)
            }
            if !result.isEmpty { return result }
        }
        return [.success, .noValue, .attributeUnsupported].contains(status) ? [] : nil
    }

    private static func stringAttribute(
        _ attribute: String,
        of element: AXUIElement,
        deadline: ContinuousClock.Instant,
        updatesTimeout: Bool
    ) -> String? {
        guard let timeout = remainingMessagingTimeout(until: deadline) else { return nil }
        if updatesTimeout { _ = AXUIElementSetMessagingTimeout(element, timeout) }
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard status == .success, let value,
              let cfString = TextInserter.checkedCFValue(value, as: .string) else { return nil }
        return cfString as String
    }

    private static func urlAttribute(
        of element: AXUIElement,
        deadline: ContinuousClock.Instant,
        updatesTimeout: Bool
    ) -> String? {
        guard let timeout = remainingMessagingTimeout(until: deadline) else { return nil }
        if updatesTimeout { _ = AXUIElementSetMessagingTimeout(element, timeout) }
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, kAXURLAttribute as CFString, &value)
        guard status == .success, let value else { return nil }
        if let cfURL = TextInserter.checkedCFValue(value, as: .url) {
            return (cfURL as URL).absoluteString
        }
        if let cfString = TextInserter.checkedCFValue(value, as: .string) {
            return cfString as String
        }
        return nil
    }
}

extension DictationBrowserURLReader {
    /// A wait that runs out cancels the lookup, which then cannot log the timeout itself.
    @MainActor
    static func awaitHost(
        _ lookup: Task<String?, Never>, budget: Duration, onTimeout: () -> Void = logTimeout
    ) async -> String? {
        if let answer = await DictationBoundedRace.awaitValue(lookup, budget: budget) { return answer }
        if !Task.isCancelled { onTimeout() }
        return nil
    }

    static func logTimeout() {
        Logger(subsystem: "com.johnny4young.secreteo", category: "dictation-website-rules")
            .notice("The browser did not answer in time, so no website rule was applied")
    }
}
