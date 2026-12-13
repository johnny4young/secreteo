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
    /// Maximum wait on delivery if the off-main-thread host lookup is still running.
    static let deliveryAwaitBudget: Duration = .milliseconds(75)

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

    struct Inspector<Node: Hashable> {
        let role: (Node) -> String?
        let urlString: (Node) -> String?
        let parent: (Node) -> Node?
        let children: (Node) -> [Node]
    }

    /// Runs the Accessibility walk off the main actor while forwarding caller cancellation.
    static func detached(_ walk: @escaping @Sendable () -> String?) async -> String? {
        let task = Task.detached(priority: .userInitiated, operation: walk)
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    @MainActor
    static func startResolution(
        processID: pid_t,
        bundleIdentifier: String?,
        focusedElement: AXUIElement? = nil,
        defaults: UserDefaults,
        ownProcessID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> Task<String?, Never>? {
        guard processID > 0, processID != ownProcessID,
              DictationBrowserDomain.isBrowser(bundleIdentifier: bundleIdentifier),
              DictationTextPreferences.hasDomainProfiles(in: defaults, for: bundleIdentifier)
        else { return nil }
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
        let hasProfiles = DictationTextPreferences.hasDomainProfiles(in: defaults, for: bundleIdentifier)
        return activeHost(
            processID: processID,
            bundleIdentifier: bundleIdentifier,
            focusedElement: focusedElement,
            hasDomainProfiles: hasProfiles,
            ownProcessID: ownProcessID)
    }

    static func activeHost(
        processID: pid_t,
        bundleIdentifier: String?,
        focusedElement: AXUIElement? = nil,
        hasDomainProfiles: Bool,
        ownProcessID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> String? {
        guard processID > 0, processID != ownProcessID,
              !Task.isCancelled,
              hasDomainProfiles,
              DictationBrowserDomain.isBrowser(bundleIdentifier: bundleIdentifier),
              AXIsProcessTrusted() else { return nil }

        let deadline = ContinuousClock.now + timeBudget
        // Safari/WebKit host AXWebArea nodes in out-of-process WebContent helpers, so once the
        // window or focused element is pinned to the browser, descendants only guard against ownProcessID.
        let isSharedFocus: (AXUIElement) -> Bool = { element in
            guard let focusedElement else { return false }
            return CFEqual(element, focusedElement)
        }
        let inspector = Inspector<AXUIElement>(
            role: {
                stringAttribute(
                    kAXRoleAttribute, of: $0, deadline: deadline,
                    updatesTimeout: !isSharedFocus($0))
            },
            urlString: {
                urlAttribute(of: $0, deadline: deadline, updatesTimeout: !isSharedFocus($0))
            },
            parent: {
                parentElement(
                    of: $0, ownProcessID: ownProcessID, deadline: deadline,
                    updatesTimeout: !isSharedFocus($0))
            },
            children: {
                childElements(
                    of: $0, ownProcessID: ownProcessID, deadline: deadline,
                    updatesTimeout: !isSharedFocus($0))
            })

        if let focusedElement,
           let host = activeHostInAncestors(
               from: focusedElement, inspector: inspector, deadline: deadline
           ) {
            return host
        }
        guard !Task.isCancelled, let timeout = remainingMessagingTimeout(until: deadline) else { return nil }
        let appElement = AXUIElementCreateApplication(processID)
        guard AXUIElementSetMessagingTimeout(appElement, timeout) == .success,
              let window = focusedOrMainWindow(in: appElement, expectedPID: processID, deadline: deadline)
        else { return nil }
        return activeHostInTree(root: window, inspector: inspector, deadline: deadline)
    }

    static func activeHostFromFocused(_ focused: SyntheticNode) -> String? {
        activeHostInAncestors(from: focused, inspector: syntheticInspector)
    }

    static func activeHostInWindow(_ window: SyntheticNode) -> String? {
        activeHostInTree(root: window, inspector: syntheticInspector)
    }

    private static var syntheticInspector: Inspector<SyntheticNode> {
        Inspector(role: \.role, urlString: \.urlString, parent: \.parent, children: \.children)
    }

    static func activeHostInAncestors<Node: Hashable>(
        from start: Node,
        inspector: Inspector<Node>,
        maximumDepth depthLimit: Int = maximumDepth,
        deadline: ContinuousClock.Instant = .now + timeBudget
    ) -> String? {
        var current: Node? = start
        var seen: Set<Node> = []
        var hops = 0
        var outermostHost: String?
        while let node = current, hops <= depthLimit, !Task.isCancelled, ContinuousClock.now < deadline {
            guard seen.insert(node).inserted else { break }
            let role = inspector.role(node)
            if role == "AXWebArea",
               let rawURL = inspector.urlString(node),
               let host = DictationBrowserDomain.extractHost(fromURLString: rawURL) {
                outermostHost = host
            }
            if role == kAXWindowRole as String || role == kAXApplicationRole as String {
                break
            }
            current = inspector.parent(node)
            hops += 1
        }
        return outermostHost
    }

    static func activeHostInTree<Node: Hashable>(
        root: Node,
        inspector: Inspector<Node>,
        maximumNodes nodeLimit: Int = maximumNodes,
        maximumDepth depthLimit: Int = maximumDepth,
        deadline: ContinuousClock.Instant = .now + timeBudget
    ) -> String? {
        var queue: [(node: Node, depth: Int)] = [(root, 0)]
        var seen: Set<Node> = [root]
        var head = 0
        var visited = 0

        while head < queue.count, visited < nodeLimit, !Task.isCancelled, ContinuousClock.now < deadline {
            let (current, depth) = queue[head]
            head += 1
            visited += 1

            if inspector.role(current) == "AXWebArea",
               let rawURL = inspector.urlString(current),
               let host = DictationBrowserDomain.extractHost(fromURLString: rawURL) {
                return host
            }
            guard depth < depthLimit, !Task.isCancelled, ContinuousClock.now < deadline else { continue }
            for child in inspector.children(current) where seen.insert(child).inserted {
                queue.append((child, depth + 1))
                if queue.count >= nodeLimit { break }
            }
        }
        return nil
    }

    private static func remainingMessagingTimeout(until deadline: ContinuousClock.Instant) -> Float? {
        guard !Task.isCancelled else { return nil }
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .zero else { return nil }
        let seconds = Double(remaining.components.seconds)
            + Double(remaining.components.attoseconds) / 1e18
        return Float(max(0.005, min(0.05, seconds)))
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
        deadline: ContinuousClock.Instant,
        updatesTimeout: Bool
    ) -> [AXUIElement] {
        for attribute in [kAXVisibleChildrenAttribute, kAXChildrenAttribute] {
            guard let timeout = remainingMessagingTimeout(until: deadline) else { return [] }
            if updatesTimeout { _ = AXUIElementSetMessagingTimeout(element, timeout) }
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
