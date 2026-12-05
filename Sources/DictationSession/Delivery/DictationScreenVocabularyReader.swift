import ApplicationServices
import DictationKit
import Foundation

/// Bounded, off-main-thread Accessibility reader that extracts ephemeral vocabulary
/// from the captured target application's focused window without touching secure fields,
/// editable document bodies, or Secreteo's own windows.
enum DictationScreenVocabularyReader {
    static let defaultsKey = "dictationScreenVocabulary"
    static let maximumNodes = 100
    static let maximumDepth = 8
    static let maximumStaticTextCharacters = 160
    static let timeBudget: Duration = .milliseconds(35)
    static let deliveryAwaitBudget: Duration = .milliseconds(50)

    private static let editableContainerRoles: Set<String> = [
        "AXTextArea", "AXTextField", "AXComboBox", "AXSearchField", "AXWebArea"
    ]
    private static let valueBearingRoles: Set<String> = ["AXStaticText", "AXHeading"]
    private static let titleBearingRoles: Set<String> = [
        "AXWindow", "AXHeading", "AXStaticText", "AXRadioButton", "AXTab", "AXTabGroup", "AXLink", "AXButton"
    ]

    struct SyntheticNode: Sendable {
        var role: String?
        var subrole: String?
        var isEditable = false
        var title: String?
        var document: String?
        var value: String?
        var children: [Self] = []
    }

    struct Inspector<Node> {
        let role: (Node) -> String?
        let subrole: (Node) -> String?
        let isEditable: (Node) -> Bool
        let title: (Node) -> String?
        let document: (Node) -> String?
        let value: (Node) -> String?
        let children: (Node) -> [Node]
    }

    static func isEnabled(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: defaultsKey)
    }

    /// Only a session that can use the terms reads the window; a later mode change starts its own read.
    static func shouldRead(in defaults: UserDefaults, mode: DictationTextMode) -> Bool {
        isEnabled(in: defaults) && mode.appliesCleanRules
    }

    /// Runs the walk off the main thread; a detached task needs the caller's cancellation handed over.
    static func detached(_ walk: @escaping @Sendable () -> [String]) async -> [String] {
        let task = Task.detached(priority: .utility, operation: walk)
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    static func readTerms(
        processID: pid_t,
        ownProcessID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> [String] {
        let deadline = ContinuousClock.now + timeBudget
        guard processID > 0, processID != ownProcessID, !Task.isCancelled, AXIsProcessTrusted() else { return [] }
        let appElement = AXUIElementCreateApplication(processID)
        guard AXUIElementSetMessagingTimeout(appElement, 0.04) == .success else { return [] }
        guard ContinuousClock.now < deadline, !Task.isCancelled,
              !focusedElementMayBeSecure(in: appElement),
              ContinuousClock.now < deadline, !Task.isCancelled,
              let window = focusedOrMainWindow(in: appElement, expectedPID: processID) else { return [] }
        let remaining = max(.zero, deadline - ContinuousClock.now)
        let inspector = Inspector<AXUIElement>(
            role: { inspectedRegularRole(of: $0) },
            subrole: { _ in nil },
            isEditable: { isEditableValue(of: $0) },
            title: { stringAttribute(kAXTitleAttribute, of: $0) },
            document: { stringAttribute(kAXDocumentAttribute, of: $0) },
            value: { stringAttribute(kAXValueAttribute, of: $0) },
            children: { childElements(of: $0, expectedPID: processID, deadline: deadline) })
        let snippets = collectSnippets(root: window, inspector: inspector, budget: remaining)
        return DictationScreenVocabulary.extractTerms(from: snippets)
    }

    static func collectSnippets(from root: SyntheticNode) -> [String] {
        let inspector = Inspector<SyntheticNode>(
            role: \.role,
            subrole: \.subrole,
            isEditable: \.isEditable,
            title: \.title,
            document: \.document,
            value: \.value,
            children: \.children)
        return collectSnippets(root: root, inspector: inspector)
    }

    static func collectSnippets<Node>(
        root: Node,
        inspector: Inspector<Node>,
        maximumNodes nodeLimit: Int = maximumNodes,
        maximumDepth depthLimit: Int = maximumDepth,
        budget: Duration = timeBudget
    ) -> [String] {
        let deadline = ContinuousClock.now + budget
        var queue: [(node: Node, depth: Int)] = [(root, 0)]
        var head = 0
        var visited = 0
        var snippets: [String] = []

        while head < queue.count, visited < nodeLimit, ContinuousClock.now < deadline, !Task.isCancelled {
            let (current, depth) = queue[head]
            head += 1
            visited += 1

            let nodeRole = inspector.role(current)
            let nodeSubrole = inspector.subrole(current)
            guard let nodeRole,
                  !isSecure(role: nodeRole, subrole: nodeSubrole),
                  !editableContainerRoles.contains(nodeRole),
                  !inspector.isEditable(current) else {
                continue
            }

            if depth == 0, let doc = trimmedSnippet(inspector.document(current), limit: 256) {
                snippets.append(doc)
            }
            if titleBearingRoles.contains(nodeRole),
               let nodeTitle = trimmedSnippet(inspector.title(current), limit: maximumStaticTextCharacters) {
                snippets.append(nodeTitle)
            }
            if valueBearingRoles.contains(nodeRole),
               let nodeValue = trimmedSnippet(inspector.value(current), limit: maximumStaticTextCharacters) {
                snippets.append(nodeValue)
            }

            guard depth < depthLimit, ContinuousClock.now < deadline else { continue }
            let nextChildren = inspector.children(current)
            let remaining = max(0, nodeLimit - (queue.count - head) - visited)
            for child in nextChildren.prefix(max(16, remaining + 8)) {
                queue.append((child, depth + 1))
            }
        }
        return snippets
    }

    private static func isSecure(role: String?, subrole: String?) -> Bool {
        role == "AXSecureTextField" || subrole == "AXSecureTextField"
    }

    private static func isEditableValue(of element: AXUIElement) -> Bool {
        var settable = DarwinBoolean(false)
        let status = AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable)
        return status == .success && settable.boolValue
    }

    private static func trimmedSnippet(_ raw: String?, limit: Int) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= limit else { return nil }
        return trimmed
    }

    private static func focusedElementMayBeSecure(in appElement: AXUIElement) -> Bool {
        var focused: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focused)
        switch status {
        case .noValue, .attributeUnsupported:
            return false
        case .success:
            guard let focused,
                  let element = TextInserter.checkedCFValue(focused, as: .accessibilityElement) else { return true }
            _ = AXUIElementSetMessagingTimeout(element, 0.04)
            return inspectedRegularRole(of: element) == nil
        default:
            return true
        }
    }

    /// Returns the element's role only when both role and subrole inspection confirm it is not secure.
    private static func inspectedRegularRole(of element: AXUIElement) -> String? {
        guard let role = stringAttribute(kAXRoleAttribute, of: element),
              !isSecure(role: role, subrole: nil) else { return nil }
        var subroleValue: CFTypeRef?
        let subroleStatus = AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subroleValue)
        switch subroleStatus {
        case .success:
            guard let subroleValue,
                  let subrole = TextInserter.checkedCFValue(subroleValue, as: .string) as String?,
                  !isSecure(role: role, subrole: subrole) else { return nil }
            return role
        case .noValue, .attributeUnsupported:
            return role
        default:
            return nil
        }
    }

    private static func focusedOrMainWindow(in appElement: AXUIElement, expectedPID: pid_t) -> AXUIElement? {
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(appElement, attribute as CFString, &value)
            guard status == .success, let value,
                  let window = TextInserter.checkedCFValue(value, as: .accessibilityElement) else { continue }
            var winPID: pid_t = 0
            guard AXUIElementGetPid(window, &winPID) == .success, winPID == expectedPID else { continue }
            _ = AXUIElementSetMessagingTimeout(window, 0.04)
            return window
        }
        return nil
    }

    private static func stringAttribute(_ attribute: String, of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard status == .success, let value,
              let cfString = TextInserter.checkedCFValue(value, as: .string) else { return nil }
        return cfString as String
    }

    private static func childElements(
        of element: AXUIElement, expectedPID: pid_t, deadline: ContinuousClock.Instant
    ) -> [AXUIElement] {
        guard ContinuousClock.now < deadline, !Task.isCancelled else { return [] }
        for attribute in [kAXVisibleChildrenAttribute, kAXChildrenAttribute] {
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
            guard status == .success, let array = value as? [AnyObject], !array.isEmpty else { continue }
            var result: [AXUIElement] = []
            for item in array.prefix(32) {
                guard ContinuousClock.now < deadline,
                      let child = TextInserter.checkedCFValue(item as CFTypeRef, as: .accessibilityElement)
                else { break }
                var childPID: pid_t = 0
                guard AXUIElementGetPid(child, &childPID) == .success, childPID == expectedPID else { continue }
                _ = AXUIElementSetMessagingTimeout(child, 0.04)
                result.append(child)
            }
            if !result.isEmpty { return result }
        }
        return []
    }
}
