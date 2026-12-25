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
    /// A recognizer that binds one language outlasts the lookup: a wrong language cannot be repaired later.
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
        case noPage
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
        let children: (Node) -> [Node]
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
            role: { stringAttribute(kAXRoleAttribute, of: $0, deadline: deadline) },
            urlString: { urlAttribute(of: $0, deadline: deadline) },
            parent: { parentElement(of: $0, ownProcessID: ownProcessID, deadline: deadline) },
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
        if host == nil, !Task.isCancelled, ContinuousClock.now >= deadline {
            Logger(subsystem: "com.johnny4young.secreteo", category: "dictation-website-rules")
                .notice("The browser did not answer in time, so no website rule was applied")
        }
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

    /// With `currentFocus`, a captured field gives no host unless it reads as still focused.
    static func activeHost<Node: Hashable>(
        focused captured: Node?,
        currentFocus: (() -> Node?)? = nil,
        window resolveWindow: () -> Node?,
        inspector: Inspector<Node>,
        maximumNodes nodeLimit: Int = maximumNodes,
        deadline: ContinuousClock.Instant = .now + timeBudget,
        now: () -> ContinuousClock.Instant = { .now }
    ) -> String? {
        let focused = if let currentFocus { currentFocus() } else { captured }
        if let captured, focused != captured { return nil }
        if let focused {
            switch activeHostInAncestors(
                from: focused, inspector: inspector, deadline: deadline, now: now
            ) {
            case let .host(host): return host
            case .unhostedPage: return nil
            case .noPage, .incomplete: break
            }
        }
        guard now() < deadline, let window = resolveWindow() else { return nil }
        guard let host = activeHostInTree(
            root: window, inspector: inspector,
            maximumNodes: nodeLimit,
            deadline: deadline, now: now) else { return nil }
        // The search is not tied to the field, so a tab switched meanwhile would lend its host.
        if let currentFocus, currentFocus() != focused || now() >= deadline { return nil }
        return host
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
            let role = inspector.role(node)
            if role == "AXWebArea" {
                // An unhosted outer page overwrites too, so an inner iframe host never leaks.
                let page = page(urlString: inspector.urlString(node))
                if page != .browserInterface { outermostPage = page }
            }
            if role == kAXWindowRole as String || role == kAXApplicationRole as String {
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

    static func activeHostInTree<Node: Hashable>(
        root: Node,
        inspector: Inspector<Node>,
        maximumNodes nodeLimit: Int = maximumNodes,
        maximumDepth depthLimit: Int = maximumDepth,
        deadline: ContinuousClock.Instant = .now + timeBudget,
        now: () -> ContinuousClock.Instant = { .now }
    ) -> String? {
        var queue: [(node: Node, depth: Int)] = [(root, 0)]
        var seen: Set<Node> = [root]
        var head = 0
        var visited = 0

        while head < queue.count, visited < nodeLimit, !Task.isCancelled, now() < deadline {
            let (current, depth) = queue[head]
            head += 1
            visited += 1

            if inspector.role(current) == "AXWebArea" {
                switch page(urlString: inspector.urlString(current)) {
                case let .hosted(host): return host
                // Do not descend into child iframes of an unhosted outer page (e.g. file:// or about:blank).
                case .unhosted: continue
                case .browserInterface: break
                }
            }
            guard depth < depthLimit, !Task.isCancelled, now() < deadline else { continue }
            for child in inspector.children(current) where seen.insert(child).inserted {
                queue.append((child, depth + 1))
                if queue.count >= nodeLimit { break }
            }
        }
        return nil
    }

    /// All the time left plus a margin, with no cap: a timeout reads as a missing attribute, so with
    /// time to spare the lookup would go on and return another page's host.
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
        deadline: ContinuousClock.Instant
    ) -> AXUIElement? {
        guard let timeout = remainingMessagingTimeout(until: deadline) else { return nil }
        _ = AXUIElementSetMessagingTimeout(element, timeout)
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
    ) -> [AXUIElement] {
        for attribute in [kAXVisibleChildrenAttribute, kAXChildrenAttribute] {
            guard let timeout = remainingMessagingTimeout(until: deadline) else { return [] }
            _ = AXUIElementSetMessagingTimeout(element, timeout)
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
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
        return []
    }

    private static func stringAttribute(
        _ attribute: String,
        of element: AXUIElement,
        deadline: ContinuousClock.Instant
    ) -> String? {
        guard let timeout = remainingMessagingTimeout(until: deadline) else { return nil }
        _ = AXUIElementSetMessagingTimeout(element, timeout)
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard status == .success, let value,
              let cfString = TextInserter.checkedCFValue(value, as: .string) else { return nil }
        return cfString as String
    }

    private static func urlAttribute(
        of element: AXUIElement,
        deadline: ContinuousClock.Instant
    ) -> String? {
        guard let timeout = remainingMessagingTimeout(until: deadline) else { return nil }
        _ = AXUIElementSetMessagingTimeout(element, timeout)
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
