import AppKit
import ApplicationServices
import DictationKit

/// Why a selection cannot be rewritten, or its replacement was withheld.
enum SelectionRewriteFailure: Error, Equatable {
    case accessibilityRequired
    case secureField
    case nothingSelected
    case tooLong
    case unavailable
    /// The target moved or quit before anything was copied from it.
    case focusMoved
    case selectionChanged
    /// Something else kept publishing to the clipboard, so the copy was never sent.
    case clipboardChanged
    /// The clipboard could not be saved, so the copy was never sent.
    case clipboardUnsaved
    case notReplaced
}

/// The text selected when a rewrite started, and the one way to replace exactly it.
@MainActor
struct CapturedSelection {
    let text: String
    let applicationName: String?
    /// Nil while the same field still selects the same text.
    let revalidate: () async -> SelectionRewriteFailure?
    let destination: CapturedDictationDestination
    /// The text may be a line the editor copied because nothing was selected.
    var requiresWholeLineConfirmation = false
}

extension TextInserter {
    /// What a read of the captured focus says. No answer says nothing about where focus is;
    /// `absent` is an app reporting no element, which it may also do while its UI updates.
    enum FocusReading: Equatable {
        case held, moved, absent, unreadable
    }

    /// Why ⌘C may not be sent, and whether asking again could change the answer.
    struct CopyRefusal {
        let failure: SelectionRewriteFailure
        var isUnanswered = false
    }

    @MainActor
    struct ClipboardSelectionProbe {
        var focus: () -> FocusReading
        var fieldSecurity: () -> FocusedFieldSecurity
        var waitForModifiers: () async -> Bool
        /// Sends ⌘C only if `mayCopy` still allows it. `readField` runs before the last run loop turn.
        var copySelection: @MainActor (
            _ readField: () -> Void, _ mayCopy: () -> Bool, _ blocked: (DictationClipboard.CopyBlock) -> Void
        ) async -> CopiedSelection?
        var isProcessLive: () -> Bool = { true }
        /// False for an app that reports no focused element: there an unreadable security cannot refuse.
        var isPinned = true
        /// Replace is a new operation, so it reads again.
        var forgetHeldRead: () -> Void = {}
        var pause: @MainActor () async throws -> Void = TextInserter.pauseBetweenReads

        /// The copy must not reach a field that appeared while Secreteo waited. Before ⌘C `security`
        /// is read ahead, so that no blocking field read sits between the focus answer and the copy.
        func refusalNow(security: () -> FocusedFieldSecurity) -> CopyRefusal? {
            guard isProcessLive() else { return CopyRefusal(failure: .focusMoved) }
            switch focus() {
            case .held: break
            case .moved: return CopyRefusal(failure: .focusMoved)
            case .absent: return CopyRefusal(failure: .focusMoved, isUnanswered: true)
            case .unreadable: return CopyRefusal(failure: .unavailable, isUnanswered: true)
            }
            switch security() {
            case .secure: return CopyRefusal(failure: .secureField)
            case .unavailable where isPinned: return CopyRefusal(failure: .unavailable, isUnanswered: true)
            case .regular, .unavailable: return nil
            }
        }

        /// `refusalNow`, asked again while another answer could still come.
        func settledRefusal() async -> CopyRefusal? {
            await TextInserter.retryingUnanswered(pause: pause, { refusalNow(security: fieldSecurity) }, isUnanswered: {
                $0?.isUnanswered == true
            })
        }

        /// At Replace a rewrite exists, so the reason says what became of it.
        static func atReplace(_ failure: SelectionRewriteFailure) -> SelectionRewriteFailure {
            switch failure {
            case .focusMoved: .selectionChanged
            case .clipboardChanged, .clipboardUnsaved, .unavailable: .notReplaced
            default: failure
            }
        }

        /// Each try reads the clipboard afresh, so the last check still runs right before ⌘C.
        func copy() async -> (selection: CopiedSelection?, refusal: SelectionRewriteFailure?) {
            let attempt = await TextInserter.retryingUnanswered(pause: pause, {
                var refusal: CopyRefusal?
                var earlier = FocusedFieldSecurity.unavailable
                let selection = await copySelection({ earlier = fieldSecurity() }, {
                    // Read again after the turn: the field may have become a password field meanwhile.
                    let later = fieldSecurity()
                    refusal = refusalNow(security: { earlier == .secure ? .secure : later })
                    return refusal == nil
                }, { block in
                    refusal = CopyRefusal(failure: block == .unsaved ? .clipboardUnsaved : .clipboardChanged)
                })
                return (selection: selection, refusal: refusal)
            }, isUnanswered: { $0.refusal?.isUnanswered == true })
            return (attempt.selection, attempt.refusal?.failure)
        }
    }

    /// The system-wide field read can hold the main thread for seconds. A slow answer therefore stands
    /// for the rest of the operation; quick ones are read afresh.
    @MainActor
    final class HeldSlowRead {
        static let slow: Duration = .milliseconds(100)
        private var held: FocusedFieldSecurity?
        private let now: () -> ContinuousClock.Instant
        private let read: () -> FocusedFieldSecurity

        init(now: @escaping () -> ContinuousClock.Instant, read: @escaping () -> FocusedFieldSecurity) {
            (self.now, self.read) = (now, read)
        }

        func answer() -> FocusedFieldSecurity {
            if let held { return held }
            let start = now()
            let answer = read()
            if start.duration(to: now()) >= Self.slow { held = answer }
            return answer
        }

        func forget() { held = nil }
    }

    /// What a capture reads from and sends to the system, so that tests run its wiring.
    @MainActor
    struct CaptureSystem {
        var canInsert: () -> Bool = { TextInserter.canInsert(promptIfNeeded: true) }
        var frontmostApplication: () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication }
        var focus: (pid_t) -> FocusReply = { TextInserter.applicationFocusReply($0) }
        var fieldSecurity: (AXUIElement) -> FocusedFieldSecurity = { TextInserter.fieldSecurity(of: $0) }
        var sessionSecurity: (pid_t) -> FocusedFieldSecurity = {
            TextInserter.sessionFocusedFieldSecurity(expectedProcessID: $0)
        }
        var readback: (AXUIElement) -> DictationTextReadback? = { DictationTextReadback.accessibility($0) }
        var waitForModifiers: () async -> Bool = { await TextInserter.waitForModifierRelease() }
        var postCopy: (pid_t) -> Bool = { TextInserter.postCommandC(to: $0) }
        var clipboard: DictationClipboard = .shared
        var now: () -> ContinuousClock.Instant = { .now }
    }

    @MainActor
    static func captureSelection(
        pasteboard: NSPasteboard = .general, system: CaptureSystem = CaptureSystem()
    ) async -> Result<CapturedSelection, SelectionRewriteFailure> {
        guard system.canInsert() else { return .failure(.accessibilityRequired) }
        guard let application = system.frontmostApplication(),
              application.processIdentifier > 0, !application.isTerminated else { return .failure(.unavailable) }
        let session = HeldSlowRead(now: system.now) { system.sessionSecurity(application.processIdentifier) }
        let readSecurity = { (element: AXUIElement?) in element.map(system.fieldSecurity) ?? session.answer() }
        let start = await startingTarget(
            focus: { system.focus(application.processIdentifier) },
            security: { readSecurity($0) },
            destination: { element, security in
                startingDestination(for: application, element: element, security: security, pasteboard: pasteboard)
            })
        let (element, destination) = (start.element, start.destination)
        guard start.security != .secure else { return .failure(.secureField) }
        // The destination for an unreadable field can never take the text back, so say so before the wait.
        guard element == nil || start.security == .regular else { return .failure(.unavailable) }
        let focus = { () -> FocusReading in
            guard let current = system.frontmostApplication(), application.isEqual(current) else {
                return .moved
            }
            guard let element else { return .held }
            return focusReading(of: system.focus(current.processIdentifier), captured: element)
        }
        let probe = ClipboardSelectionProbe(
            focus: focus,
            fieldSecurity: { readSecurity(element) },
            waitForModifiers: system.waitForModifiers,
            copySelection: { readField, mayCopy, blocked in
                await system.clipboard.copySelection(
                    on: pasteboard, readField: readField, mayCopy: mayCopy, blocked: blocked
                ) {
                    system.postCopy(application.processIdentifier)
                }
            },
            isProcessLive: { !application.isTerminated },
            isPinned: element != nil,
            forgetHeldRead: session.forget)
        if let element, let selected = accessibleSelection(in: system.readback(element)) {
            let (range, text, readback) = selected
            guard text.count <= PolishDictation.maximumCharacters else { return .failure(.tooLong) }
            return .success(CapturedSelection(
                text: text, applicationName: application.localizedName,
                revalidate: {
                    if let refusal = await probe.settledRefusal() {
                        return ClipboardSelectionProbe.atReplace(refusal.failure)
                    }
                    guard readback.position()?.selection == range,
                          readback.string(range) == text else { return .selectionChanged }
                    return nil
                },
                destination: destination))
        }
        return await captureClipboardSelection(
            applicationName: application.localizedName, destination: destination, probe: probe)
    }

    /// Built for the app the copy is tied to, never for whichever is frontmost by now.
    @MainActor
    static func startingDestination(
        for application: NSRunningApplication, element: AXUIElement?, security: FocusedFieldSecurity,
        pasteboard: NSPasteboard
    ) -> CapturedDictationDestination {
        guard let element else { return sessionDestination(for: application, pasteboard: pasteboard) }
        return pinnedDestination(for: application, element: element, security: security, pasteboard: pasteboard)
    }

    struct StartingTarget {
        let element: AXUIElement?
        let security: FocusedFieldSecurity
        let destination: CapturedDictationDestination
    }

    /// The field focused when the rewrite starts: which element it is, then whether it is secure,
    /// each asked again while unanswered. The destination is built from what answered.
    @MainActor
    static func startingTarget(
        pause: @MainActor () async throws -> Void = pauseBetweenReads,
        focus: @MainActor () -> FocusReply,
        security: @MainActor (AXUIElement?) -> FocusedFieldSecurity,
        destination: @MainActor (AXUIElement?, FocusedFieldSecurity) -> CapturedDictationDestination
    ) async -> StartingTarget {
        var element = await retryingUnanswered(pause: pause, { focus() }, isUnanswered: \.unanswered).element
        var answer = await retryingUnanswered(pause: pause, { security(element) }, isUnanswered: {
            element != nil && $0 == .unavailable
        })
        // An app can report none while its interface updates, so it is asked once more after that read.
        if element == nil, answer != .secure, let late = focus().element {
            element = late
            answer = await retryingUnanswered(pause: pause, { security(late) }, isUnanswered: { $0 == .unavailable })
        }
        return StartingTarget(element: element, security: answer, destination: destination(element, answer))
    }

    @MainActor
    static func captureClipboardSelection(
        applicationName: String?,
        destination: CapturedDictationDestination,
        probe: ClipboardSelectionProbe
    ) async -> Result<CapturedSelection, SelectionRewriteFailure> {
        // The shortcut's own modifiers would turn the copy into another command.
        guard await probe.waitForModifiers() else { return .failure(.unavailable) }
        let attempt = await probe.copy()
        if let refusal = attempt.refusal { return .failure(refusal) }
        guard let copied = attempt.selection,
              copied.isFromEmptySelection != true,
              !copied.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(.nothingSelected)
        }
        guard copied.text.count <= PolishDictation.maximumCharacters else { return .failure(.tooLong) }
        let text = copied.text
        return .success(CapturedSelection(
            text: text, applicationName: applicationName,
            revalidate: {
                probe.forgetHeldRead()
                if let refusal = await probe.settledRefusal() {
                    return ClipboardSelectionProbe.atReplace(refusal.failure)
                }
                guard await probe.waitForModifiers() else { return .selectionChanged }
                let attempt = await probe.copy()
                if let refusal = attempt.refusal { return ClipboardSelectionProbe.atReplace(refusal) }
                guard let current = attempt.selection,
                      current.isFromEmptySelection != true, current.text == text else { return .selectionChanged }
                return nil
            },
            destination: destination,
            requiresWholeLineConfirmation: copied.mayBeUnselectedLines))
    }

    static func focusReading(of reply: FocusReply, captured: AXUIElement) -> FocusReading {
        guard let current = reply.element else { return reply.unanswered ? .unreadable : .absent }
        return CFEqual(current, captured) ? .held : .moved
    }

    @MainActor
    static func pauseBetweenReads() async throws {
        try await Task.sleep(for: .milliseconds(100))
    }

    /// Up to three tries, pausing between them, while the app gives no answer. A cancelled pause ends them.
    @MainActor
    static func retryingUnanswered<Value>(
        pause: @MainActor () async throws -> Void = pauseBetweenReads,
        _ attempt: @MainActor () async -> Value, isUnanswered: (Value) -> Bool
    ) async -> Value {
        var value = await attempt()
        for _ in 0..<2 {
            guard isUnanswered(value), (try? await pause()) != nil else { break }
            value = await attempt()
        }
        return value
    }

    /// The selected span and its text through Accessibility; nil when the field exposes neither.
    @MainActor
    private static func accessibleSelection(
        in readback: DictationTextReadback?
    ) -> (NSRange, String, DictationTextReadback)? {
        guard let readback,
              let position = readback.position(), position.isValid, position.selection.length > 0,
              position.selection.length <= DictationTextReadback.maximumUTF16Length,
              let text = readback.string(position.selection),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return (position.selection, text, readback)
    }
}
