import ApplicationServices
import DictationKit
import Foundation

/// Bounded Accessibility reader that resolves only the active browser page's hostname
/// (`AXWebArea` -> `AXURL` -> `host`) without Apple Events / Automation permissions,
/// and only when the user has configured at least one domain rule for that application.
enum DictationBrowserURLReader {
    static let maximumNodes = 400
    static let maximumDepth = 40
    static let timeBudget: Duration = .milliseconds(35)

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
        case complete(String?)
        case incomplete
    }

    struct Inspector<Node: Hashable> {
        let role: (Node) -> String?
        let urlString: (Node) -> String?
        let parent: (Node) -> Node?
        let children: (Node) -> [Node]
    }

    @MainActor
    static func activeHost(
        processID: pid_t,
        bundleIdentifier: String?,
        focusedElement: AXUIElement? = nil,
        defaults: UserDefaults,
        ownProcessID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> String? {
        guard processID > 0, processID != ownProcessID,
              DictationBrowserDomain.isBrowser(bundleIdentifier: bundleIdentifier),
              DictationTextPreferences.hasDomainProfiles(in: defaults, for: bundleIdentifier),
              AXIsProcessTrusted() else { return nil }

        let deadline = ContinuousClock.now + timeBudget
        // Safari/WebKit host AXWebArea nodes in out-of-process WebContent helpers, so once the
        // window or focused element is pinned to the browser, descendants only guard against ownProcessID.
        let inspector = Inspector<AXUIElement>(
            role: { stringAttribute(kAXRoleAttribute, of: $0) },
            urlString: { urlAttribute(of: $0) },
            parent: { parentElement(of: $0, ownProcessID: ownProcessID) },
            children: { childElements(of: $0, ownProcessID: ownProcessID) })

        if let focusedElement {
            _ = AXUIElementSetMessagingTimeout(focusedElement, 0.05)
        }
        return activeHost(
            focused: focusedElement,
            window: {
                let appElement = AXUIElementCreateApplication(processID)
                guard AXUIElementSetMessagingTimeout(appElement, 0.05) == .success else { return nil }
                return focusedOrMainWindow(in: appElement, expectedPID: processID, deadline: deadline)
            },
            inspector: inspector,
            deadline: deadline)
    }

    static func activeHostFromFocused(
        _ focused: SyntheticNode,
        maximumDepth depthLimit: Int = maximumDepth,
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

    static func activeHost<Node: Hashable>(
        focused: Node?,
        window resolveWindow: () -> Node?,
        inspector: Inspector<Node>,
        maximumNodes nodeLimit: Int = maximumNodes,
        maximumDepth depthLimit: Int = maximumDepth,
        deadline: ContinuousClock.Instant = .now + timeBudget,
        now: () -> ContinuousClock.Instant = { .now }
    ) -> String? {
        if let focused {
            if case let .complete(host?) = activeHostInAncestors(
                from: focused, inspector: inspector,
                maximumDepth: depthLimit, deadline: deadline, now: now
            ) {
                return host
            }
        }
        guard now() < deadline, let window = resolveWindow() else { return nil }
        return activeHostInTree(
            root: window, inspector: inspector,
            maximumNodes: nodeLimit, maximumDepth: depthLimit,
            deadline: deadline, now: now)
    }

    private static var syntheticInspector: Inspector<SyntheticNode> {
        Inspector(role: \.role, urlString: \.urlString, parent: \.parent, children: \.children)
    }

    static func activeHostInAncestors<Node: Hashable>(
        from start: Node,
        inspector: Inspector<Node>,
        maximumDepth depthLimit: Int = maximumDepth,
        deadline: ContinuousClock.Instant = .now + timeBudget,
        now: () -> ContinuousClock.Instant = { .now }
    ) -> AncestorWalk {
        var current: Node? = start
        var seen: Set<Node> = []
        var hops = 0
        var outermostHost: String?
        while let node = current, hops <= depthLimit, now() < deadline {
            guard seen.insert(node).inserted else { return .incomplete }
            let role = inspector.role(node)
            if role == "AXWebArea" {
                // Overwrite even when the outer page has no HTTP(S) URL so an inner iframe host never leaks.
                outermostHost = inspector.urlString(node)
                    .flatMap(DictationBrowserDomain.extractHost(fromURLString:))
            }
            if role == kAXWindowRole as String || role == kAXApplicationRole as String {
                return .complete(outermostHost)
            }
            guard hops < depthLimit else { return .incomplete }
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

        while head < queue.count, visited < nodeLimit, now() < deadline {
            let (current, depth) = queue[head]
            head += 1
            visited += 1

            if inspector.role(current) == "AXWebArea" {
                if let rawURL = inspector.urlString(current),
                   let host = DictationBrowserDomain.extractHost(fromURLString: rawURL) {
                    return host
                }
                // Do not descend into child iframes of an un-hosted outer page (e.g. file:// or about:blank).
                continue
            }
            guard depth < depthLimit, now() < deadline else { continue }
            for child in inspector.children(current) where seen.insert(child).inserted {
                queue.append((child, depth + 1))
                if queue.count >= nodeLimit { break }
            }
        }
        return nil
    }

    private static func focusedOrMainWindow(
        in appElement: AXUIElement, expectedPID: pid_t, deadline: ContinuousClock.Instant
    ) -> AXUIElement? {
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            guard ContinuousClock.now < deadline else { return nil }
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(appElement, attribute as CFString, &value)
            guard status == .success, let value,
                  let window = TextInserter.checkedCFValue(value, as: .accessibilityElement) else { continue }
            var winPID: pid_t = 0
            guard AXUIElementGetPid(window, &winPID) == .success, winPID == expectedPID else { continue }
            _ = AXUIElementSetMessagingTimeout(window, 0.05)
            return window
        }
        return nil
    }

    private static func parentElement(of element: AXUIElement, ownProcessID: pid_t) -> AXUIElement? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &value)
        guard status == .success, let value,
              let parent = TextInserter.checkedCFValue(value, as: .accessibilityElement) else { return nil }
        var parentPID: pid_t = 0
        guard AXUIElementGetPid(parent, &parentPID) == .success,
              parentPID > 0, parentPID != ownProcessID else { return nil }
        _ = AXUIElementSetMessagingTimeout(parent, 0.05)
        return parent
    }

    private static func childElements(of element: AXUIElement, ownProcessID: pid_t) -> [AXUIElement] {
        for attribute in [kAXVisibleChildrenAttribute, kAXChildrenAttribute] {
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
                _ = AXUIElementSetMessagingTimeout(child, 0.05)
                result.append(child)
            }
            if !result.isEmpty { return result }
        }
        return []
    }

    private static func stringAttribute(_ attribute: String, of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard status == .success, let value,
              let cfString = TextInserter.checkedCFValue(value, as: .string) else { return nil }
        return cfString as String
    }

    private static func urlAttribute(of element: AXUIElement) -> String? {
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
