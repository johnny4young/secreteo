import AppKit
import ApplicationServices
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

    struct DeliveryPolicy: Equatable {
        let verifiesInsertion: Bool
        let suppressesShellLeadingJoin: Bool
        let restoreDelay: Duration
        let stripsTrailingNewlines: Bool
    }

    @MainActor
    struct Target {
        let processID: pid_t
        var readback: DictationTextReadback?
        /// Nil permits this exact attempt. Revalidation never activates an app.
        let validate: () -> DictationDeliveryOutcome.Refusal?
        var route: EventRoute = .process
        var restoreDelay: Duration = TextInserter.restoreDelay
        var stripsTrailingNewlines = false
    }

    static func deliveryPolicy(
        for bundleIdentifier: String?,
        fastRestoreBundleIdentifiers: Set<String> = TextInserter.fastRestoreTerminalBundleIdentifiers
    ) -> DeliveryPolicy {
        guard DictationProfilePreset.isTerminal(bundleIdentifier: bundleIdentifier) else {
            return DeliveryPolicy(
                verifiesInsertion: true,
                suppressesShellLeadingJoin: false,
                restoreDelay: restoreDelay,
                stripsTrailingNewlines: false)
        }
        let delay = bundleIdentifier.map(fastRestoreBundleIdentifiers.contains) == true
            ? terminalRestoreDelay : restoreDelay
        return DeliveryPolicy(
            verifiesInsertion: false,
            suppressesShellLeadingJoin: true,
            restoreDelay: delay,
            stripsTrailingNewlines: true)
    }

    @MainActor
    private static func configuredReadback(
        for bundleIdentifier: String?, element: AXUIElement,
        caretCase: DictationCaretCase?, policy: DeliveryPolicy
    ) -> DictationTextReadback? {
        var readback = DictationTextReadback.accessibility(element)
        let preservesCode = caretCase?.preservesCodeTokens(
            bundleIdentifier: bundleIdentifier, activeDomain: nil) ?? false
        readback?.verifiesInsertion = policy.verifiesInsertion
        readback?.suppressesShellLeadingJoin = policy.suppressesShellLeadingJoin
        readback?.caretCase = preservesCode ? nil : caretCase
        return readback
    }

    @MainActor
    static func captureDestination(
        pasteboard: NSPasteboard = .general, matching expectedApplication: NSRunningApplication? = nil,
        caretCase: DictationCaretCase? = nil, capturesEditAnchors: Bool = false,
        startDomainResolution: @MainActor (pid_t, String?, AXUIElement?) -> Task<String?, Never>? = { _, _, _ in nil }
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
            var destination = sessionDestination(for: application, pasteboard: pasteboard)
            destination.domainTask = startDomainResolution(
                application.processIdentifier, application.bundleIdentifier, nil)
            return destination
        }
        let initialSecurity = fieldSecurity(of: element)
        guard initialSecurity == .regular else {
            return .unavailable(name: application.localizedName,
                                bundleIdentifier: application.bundleIdentifier,
                                result: initialSecurity == .secure ? .secureField : .focusUnavailable)
        }
        let policy = deliveryPolicy(for: application.bundleIdentifier)
        let readback = configuredReadback(
            for: application.bundleIdentifier, element: element, caretCase: caretCase, policy: policy)
        let targetBox = PinnedTargetBox(
            pinnedTarget(for: application, element: element, readback: readback, policy: policy))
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
        }
        destination.insertWithoutRestoringClipboard = { text in
            await insert(
                text, into: targetBox.value, pasteboard: pasteboard,
                restoresClipboard: false, onVerified: recordInsertion)
        }
        destination.lastInsertion = { recorded.value }
        destination.armEditAnchors = { recorded.capturesEditAnchors = $0 }
        return destination
    }

    @MainActor
    private final class PinnedTargetBox {
        var value: Target
        init(_ value: Target) { self.value = value }
    }

    @MainActor
    private static func pinnedTarget(
        for application: NSRunningApplication, element: AXUIElement,
        readback: DictationTextReadback?, policy: DeliveryPolicy
    ) -> Target {
        Target(
            processID: application.processIdentifier,
            readback: readback,
            validate: {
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
            },
            restoreDelay: policy.restoreDelay,
            stripsTrailingNewlines: policy.stripsTrailingNewlines)
    }

    @MainActor
    static func focusedApplicationElement(_ processID: pid_t) -> AXUIElement? {
        let owner = AXUIElementCreateApplication(processID)
        guard AXUIElementSetMessagingTimeout(owner, 0.1) == .success else { return nil }
        return focusedElement(in: owner)
    }

    /// The previous delivery contract for an application without an inspectable
    /// focused element at capture: same application still frontmost, then the
    /// system-wide focused field must be inspectable and not secure at delivery.
    @MainActor
    static func sessionDestination(
        for application: NSRunningApplication, activeDomain: String? = nil, pasteboard: NSPasteboard
    ) -> CapturedDictationDestination {
        let policy = deliveryPolicy(for: application.bundleIdentifier)
        let target = Target(
            processID: application.processIdentifier,
            validate: {
                guard canInsert(promptIfNeeded: false) else { return .focusUnavailable }
                guard !application.isTerminated,
                      let current = NSWorkspace.shared.frontmostApplication,
                      application.isEqual(current), !current.isTerminated else { return .targetChanged }
                // Clicking Reinsert makes the non-activating panel key without
                // activating Secreteo; the session stream would paste there.
                let app = NSApplication.shared
                guard sessionStreamReachesFrontmostApplication(
                    appIsActive: app.isActive, appHasKeyWindow: app.keyWindow != nil
                ) else { return .focusUnavailable }
                switch sessionFocusedFieldSecurity(expectedProcessID: application.processIdentifier) {
                case .regular: return nil
                case .secure: return .secureField
                case .unavailable: return .focusUnavailable
                }
            },
            route: .session,
            restoreDelay: policy.restoreDelay,
            stripsTrailingNewlines: policy.stripsTrailingNewlines)
        // A Reinsert click keys the panel, which this route then always refuses.
        return CapturedDictationDestination(
            name: application.localizedName, processID: application.processIdentifier,
            bundleIdentifier: application.bundleIdentifier, activeDomain: activeDomain, canRetry: false) { text in
            await insert(text, into: target, pasteboard: pasteboard)
        }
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
