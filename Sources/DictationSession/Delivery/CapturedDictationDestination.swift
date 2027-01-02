import AppKit
import ApplicationServices
import Carbon.HIToolbox
import DictationKit

/// A session's destination and its delivery capability travel together. Names
/// are display-only; neither a name nor a bundle identifier authorizes a paste.
@MainActor
struct CapturedDictationDestination {
    let name: String?
    var processID: pid_t?
    var bundleIdentifier: String?
    var activeDomain: String?
    /// Off-main-thread browser host lookup started at capture so microphone open never waits on AX.
    var domainTask: Task<String?, Never>?
    /// Updates destination-side code-preservation rules if `activeDomain` settles after capture.
    var applyResolvedDomain: (String) -> Void = { _ in }
    let canRetry: Bool
    let insert: (String) async -> DictationDeliveryOutcome
    /// Explicit recovery paste for a clipboard that cannot be backed up; the board is cleared afterwards.
    var insertWithoutRestoringClipboard: ((String) async -> DictationDeliveryOutcome)?
    /// The latest verified insertion through this destination, for a spoken correction.
    var lastInsertion: () -> DictationInsertion? = { nil }
    /// Arms boundary capture for the next insertion; off unless that insertion can be learned from.
    var armEditAnchors: (Bool) -> Void = { _ in }
    /// Keeps the profile's Return off for this destination.
    var withholdReturn: () -> Void = {}
    /// Pinned non-secure target element with a bounded AX timeout, used only by opt-in Polish cursor context.
    var cursorContextElement: DictationBrowserURLReader.AXElementBox?
    /// True only while the pinned element still holds focus and remains non-secure.
    var matchesCapturedFocus: () -> Bool = { false }

    static func unavailable(
        name: String?, bundleIdentifier: String? = nil, result: DictationDeliveryOutcome.Refusal
    ) -> Self {
        Self(name: name, bundleIdentifier: bundleIdentifier, canRetry: false, insert: { _ in .refused(result) })
    }
}

extension TextInserter {
    /// How the paste shortcut reaches the destination.
    enum EventRoute: Equatable {
        /// Posted only to the captured process: the pinned focused field was verified.
        case process
        /// The pre-destination session stream, used only when the application
        /// exposes no focused element to pin (some Electron, Java and remote
        /// clients). It keeps the previous delivery and checks instead of refusing.
        case session
    }

    @MainActor
    struct Target {
        let processID: pid_t
        var readback: DictationTextReadback?
        /// Pastes without a trailing line break, which could submit a command, and without readback verification.
        var isTerminal = false
        /// Nil permits this exact attempt. Revalidation never activates an app.
        let validate: () -> DictationDeliveryOutcome.Refusal?
        var route: EventRoute = .process
        var insertMethod: DictationInsertMethod = .paste
        var pressReturnAfterInsert: Bool = false
        /// Outlasts the policy, which applies again once a browser site is known.
        var withholdsReturn = false

        mutating func apply(_ policy: (insertMethod: DictationInsertMethod, pressReturn: Bool)) {
            insertMethod = policy.insertMethod
            pressReturnAfterInsert = policy.pressReturn && !withholdsReturn
        }
    }

    /// Resolves how a profile delivers text from its bundle identifier and active browser domain.
    typealias DeliveryPolicy = @MainActor (String?, String?) -> (insertMethod: DictationInsertMethod, pressReturn: Bool)

    @MainActor
    static func captureDestination(
        pasteboard: NSPasteboard = .general, matching expectedApplication: NSRunningApplication? = nil,
        caretCase: DictationCaretCase? = nil, capturesEditAnchors: Bool = false,
        startDomainResolution: @MainActor (pid_t, String?, AXUIElement?) -> Task<String?, Never>? = { _, _, _ in nil },
        deliveryPolicy: @escaping DeliveryPolicy = { _, _ in (.paste, false) }
    ) -> CapturedDictationDestination {
        let application = NSWorkspace.shared.frontmostApplication
        guard canInsert(promptIfNeeded: false), let application,
              application.processIdentifier > 0, !application.isTerminated,
              expectedApplication.map({ application.isEqual($0) }) ?? true else {
            return .unavailable(name: application?.localizedName,
                                bundleIdentifier: application?.bundleIdentifier, result: .focusUnavailable)
        }
        guard let element = focusedApplicationElement(application.processIdentifier) else {
            // Nothing to pin. A fixture that names its receiver keeps waiting;
            // production never refuses where the previous delivery would work.
            guard expectedApplication == nil else {
                return .unavailable(name: application.localizedName,
                                    bundleIdentifier: application.bundleIdentifier, result: .focusUnavailable)
            }
            var destination = sessionDestination(
                for: application, pasteboard: pasteboard, deliveryPolicy: deliveryPolicy)
            destination.domainTask = startDomainResolution(
                application.processIdentifier, application.bundleIdentifier, nil)
            return destination
        }
        return pinnedDestination(
            for: application, element: element, security: fieldSecurity(of: element), pasteboard: pasteboard,
            caretCase: caretCase, capturesEditAnchors: capturesEditAnchors,
            startDomainResolution: startDomainResolution, deliveryPolicy: deliveryPolicy)
    }

    static func shouldAttachCursorContext(
        security: FocusedFieldSecurity,
        hasReadback: Bool,
        processID: pid_t,
        bundleIdentifier: String? = nil,
        ownProcessID: pid_t = ProcessInfo.processInfo.processIdentifier,
        isSecureEventInputEnabled: () -> Bool = { IsSecureEventInputEnabled() }
    ) -> Bool {
        security == .regular
            && hasReadback
            && !isSecureEventInputEnabled()
            && !DictationProfilePreset.isTerminal(bundleIdentifier: bundleIdentifier)
            && DictationCursorContextReader.isPermittedProcess(
                elementPID: processID, ownProcessID: ownProcessID)
    }

    /// The destination for a field already read: only a regular one takes text.
    @MainActor
    static func pinnedDestination(
        for application: NSRunningApplication, element: AXUIElement, security: FocusedFieldSecurity,
        pasteboard: NSPasteboard, caretCase: DictationCaretCase? = nil, capturesEditAnchors: Bool = false,
        startDomainResolution: @MainActor (pid_t, String?, AXUIElement?) -> Task<String?, Never>? = { _, _, _ in nil },
        deliveryPolicy: @escaping DeliveryPolicy = { _, _ in (.paste, false) }
    ) -> CapturedDictationDestination {
        guard security == .regular else {
            return .unavailable(name: application.localizedName,
                                bundleIdentifier: application.bundleIdentifier,
                                result: security == .secure ? .secureField : .focusUnavailable)
        }
        var readback = DictationTextReadback.accessibility(element)
        let preservesCode = caretCase?.preservesCodeTokens(
            bundleIdentifier: application.bundleIdentifier, activeDomain: nil) ?? false
        readback?.caretCase = preservesCode ? nil : caretCase
        let targetBox = PinnedTargetBox(pinnedTarget(for: application, element: element, readback: readback))
        targetBox.value.apply(deliveryPolicy(application.bundleIdentifier, nil))
        let recorded = DictationInsertionRecord()
        let recordInsertion: @MainActor (NSRange, String) -> Void = { span, output in
            guard let readback = targetBox.value.readback else { return }
            recorded.value = DictationInsertion.accessibility(
                element: element, readback: readback, validate: targetBox.value.validate,
                range: span, text: output,
                capturesEditAnchors: capturesEditAnchors && recorded.capturesEditAnchors)
        }
        var destination = CapturedDictationDestination(
            name: application.localizedName, processID: application.processIdentifier,
            bundleIdentifier: application.bundleIdentifier, activeDomain: nil, canRetry: true) { text in
            await insert(text, into: targetBox.value, pasteboard: pasteboard, onVerified: recordInsertion)
        }
        destination.domainTask = startDomainResolution(
            application.processIdentifier, application.bundleIdentifier, element)
        destination.applyResolvedDomain = { host in
            let sitePreservesCode = caretCase?.preservesCodeTokens(
                bundleIdentifier: application.bundleIdentifier, activeDomain: host) ?? false
            targetBox.value.readback?.caretCase = sitePreservesCode ? nil : caretCase
            targetBox.value.apply(deliveryPolicy(application.bundleIdentifier, host))
        }
        destination.insertWithoutRestoringClipboard = { text in
            await insert(
                text, into: targetBox.value, pasteboard: pasteboard,
                restoresClipboard: false, onVerified: recordInsertion)
        }
        destination.withholdReturn = {
            targetBox.value.withholdsReturn = true
            targetBox.value.pressReturnAfterInsert = false
        }
        destination.lastInsertion = { recorded.value }
        destination.armEditAnchors = { recorded.capturesEditAnchors = $0 }
        if shouldAttachCursorContext(
            security: security,
            hasReadback: readback != nil,
            processID: application.processIdentifier,
            bundleIdentifier: application.bundleIdentifier) {
            destination.cursorContextElement = DictationBrowserURLReader.AXElementBox(element: element)
        }
        destination.matchesCapturedFocus = { targetBox.value.validate() == nil }
        return destination
    }

    @MainActor
    private final class PinnedTargetBox {
        var value: Target
        init(_ value: Target) { self.value = value }
    }

    @MainActor
    private static func pinnedTarget(
        for application: NSRunningApplication, element: AXUIElement, readback: DictationTextReadback?
    ) -> Target {
        let isTerminal = DictationProfilePreset.isTerminal(bundleIdentifier: application.bundleIdentifier)
        return Target(processID: application.processIdentifier, readback: readback, isTerminal: isTerminal) {
            guard canInsert(promptIfNeeded: false) else { return .focusUnavailable }
            // Apple specifies NSRunningApplication equality for process identity,
            // not PID equality. launchDate is absent for non-LaunchServices apps.
            guard !application.isTerminated,
                  let current = NSWorkspace.shared.frontmostApplication,
                  application.isEqual(current), !current.isTerminated else { return .targetChanged }
            guard let focused = focusedApplicationElement(current.processIdentifier) else {
                return .focusUnavailable
            }
            guard CFEqual(element, focused) else { return .targetChanged }
            switch fieldSecurity(of: focused) {
            case .regular: return nil
            case .secure: return .secureField
            case .unavailable: return .focusUnavailable
            }
        }
    }

    @MainActor
    static func focusedApplicationElement(_ processID: pid_t) -> AXUIElement? {
        applicationFocusReply(processID).element
    }

    @MainActor
    static func applicationFocusReply(_ processID: pid_t) -> FocusReply {
        let owner = AXUIElementCreateApplication(processID)
        let status = AXUIElementSetMessagingTimeout(owner, 0.1)
        guard status == .success else { return FocusReply(status: status) }
        return focusReply(in: owner)
    }

    /// The previous delivery contract for an application without an inspectable
    /// focused element at capture: same application still frontmost, then the
    /// system-wide focused field must be inspectable and not secure at delivery.
    @MainActor
    static func sessionDestination(
        for application: NSRunningApplication, activeDomain: String? = nil, pasteboard: NSPasteboard,
        deliveryPolicy: @escaping DeliveryPolicy = { _, _ in (.paste, false) }
    ) -> CapturedDictationDestination {
        let targetBox = PinnedTargetBox(sessionTarget(for: application))
        targetBox.value.apply(deliveryPolicy(application.bundleIdentifier, activeDomain))
        // A Reinsert click keys the panel, which this route then always refuses.
        var destination = CapturedDictationDestination(
            name: application.localizedName, processID: application.processIdentifier,
            bundleIdentifier: application.bundleIdentifier, activeDomain: activeDomain, canRetry: false) { text in
            await insert(text, into: targetBox.value, pasteboard: pasteboard)
        }
        destination.applyResolvedDomain = { host in
            targetBox.value.apply(deliveryPolicy(application.bundleIdentifier, host))
        }
        return destination
    }

    /// The route with no pinned element. The field read stays last: another app's panel or a password
    /// field can take focus while the frontmost app stays the same.
    @MainActor
    static func sessionTarget(
        for application: NSRunningApplication,
        isTrusted: @escaping @MainActor () -> Bool = { canInsert(promptIfNeeded: false) },
        frontmost: @escaping @MainActor () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication },
        security: @escaping @MainActor (pid_t) -> FocusedFieldSecurity = {
            sessionFocusedFieldSecurity(expectedProcessID: $0)
        }
    ) -> Target {
        let isTerminal = DictationProfilePreset.isTerminal(bundleIdentifier: application.bundleIdentifier)
        return Target(processID: application.processIdentifier, isTerminal: isTerminal, validate: {
            guard isTrusted() else { return .focusUnavailable }
            guard !application.isTerminated, let current = frontmost(),
                  application.isEqual(current), !current.isTerminated else { return .targetChanged }
            // Clicking Reinsert makes the non-activating panel key without
            // activating Secreteo; the session stream would paste there.
            let app = NSApplication.shared
            guard sessionStreamReachesFrontmostApplication(
                appIsActive: app.isActive, appHasKeyWindow: app.keyWindow != nil
            ) else { return .focusUnavailable }
            switch security(application.processIdentifier) {
            case .regular: return nil
            case .secure: return .secureField
            case .unavailable: return .focusUnavailable
            }
        }, route: .session)
    }

    /// Pure decision, split out for tests: an inactive Secreteo holds a key
    /// window only through its non-activating panel, which then receives the
    /// session keyboard stream instead of the frontmost application.
    static func sessionStreamReachesFrontmostApplication(
        appIsActive: Bool, appHasKeyWindow: Bool
    ) -> Bool {
        appIsActive || !appHasKeyWindow
    }

    /// Pure decision, split out for tests: a system-wide focused element must
    /// belong to the captured frontmost application, not another app's panel.
    static func sessionFocusedElementBelongsToApplication(
        focusedPID: pid_t?, expectedPID: pid_t
    ) -> Bool {
        guard expectedPID > 0, let focusedPID else { return false }
        return focusedPID == expectedPID
    }

    /// Classification of whatever field currently owns system-wide keyboard
    /// focus; any failed or malformed inspection is unavailable, never regular.
    /// Stays on the main actor: the focused field can be Secreteo's own.
    @MainActor
    static func sessionFocusedFieldSecurity(expectedProcessID: pid_t) -> FocusedFieldSecurity {
        guard AXIsProcessTrusted(), let element = focusedElement(in: AXUIElementCreateSystemWide()) else {
            return .unavailable
        }
        var focusedPID: pid_t = 0
        let status = AXUIElementGetPid(element, &focusedPID)
        guard sessionFocusedElementBelongsToApplication(
            focusedPID: status == .success ? focusedPID : nil, expectedPID: expectedProcessID
        ) else {
            return .unavailable
        }
        return fieldSecurity(of: element)
    }
}
