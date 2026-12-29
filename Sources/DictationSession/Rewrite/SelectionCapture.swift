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
    @MainActor
    struct ClipboardSelectionProbe {
        var focusIsUnchanged: () -> Bool
        var fieldIsSecure: () -> Bool
        var waitForModifiers: () async -> Bool
        /// Sends ⌘C only if `mayCopy`, asked after its own waits, still allows it.
        var copySelection: @MainActor (
            _ mayCopy: () -> Bool, _ keptChanging: () -> Void
        ) async -> CopiedSelection?
        var isProcessLive: () -> Bool = { true }

        /// The copy must not reach a field that appeared while Secreteo waited.
        func failureBeforeCopy() -> SelectionRewriteFailure? {
            guard isProcessLive(), focusIsUnchanged() else { return .focusMoved }
            return fieldIsSecure() ? .secureField : nil
        }

        /// At Replace a rewrite exists, so the reason says what became of it.
        static func atReplace(_ failure: SelectionRewriteFailure) -> SelectionRewriteFailure {
            switch failure {
            case .focusMoved: .selectionChanged
            case .clipboardChanged: .notReplaced
            default: failure
            }
        }

        func copy() async -> (selection: CopiedSelection?, refusal: SelectionRewriteFailure?) {
            var refusal: SelectionRewriteFailure?
            let selection = await copySelection({
                refusal = failureBeforeCopy()
                return refusal == nil
            }, {
                refusal = .clipboardChanged
            })
            return (selection, refusal)
        }
    }

    @MainActor
    static func captureSelection(
        pasteboard: NSPasteboard = .general
    ) async -> Result<CapturedSelection, SelectionRewriteFailure> {
        guard canInsert(promptIfNeeded: true) else { return .failure(.accessibilityRequired) }
        guard let application = NSWorkspace.shared.frontmostApplication,
              application.processIdentifier > 0, !application.isTerminated else { return .failure(.unavailable) }
        let element = focusedApplicationElement(application.processIdentifier)
        let fieldIsSecure = {
            let security = element.map { pinned in settledSecurity { fieldSecurity(of: pinned) } }
                ?? sessionFocusedFieldSecurity(expectedProcessID: application.processIdentifier)
            return security == .secure
        }
        guard !fieldIsSecure() else { return .failure(.secureField) }
        let destination = captureDestination(pasteboard: pasteboard)
        let focusIsUnchanged = {
            guard let current = NSWorkspace.shared.frontmostApplication, application.isEqual(current) else {
                return false
            }
            guard let element else { return true }
            return focusStays(on: element) { focusedApplicationElement(current.processIdentifier) }
        }
        if let element, let selected = accessibleSelection(in: element) {
            let (range, text, readback) = selected
            guard text.count <= PolishDictation.maximumCharacters else { return .failure(.tooLong) }
            return .success(CapturedSelection(
                text: text, applicationName: application.localizedName,
                revalidate: {
                    guard focusIsUnchanged(), readback.position()?.selection == range,
                          readback.string(range) == text else { return .selectionChanged }
                    return nil
                },
                destination: destination))
        }
        let probe = ClipboardSelectionProbe(
            focusIsUnchanged: focusIsUnchanged,
            fieldIsSecure: fieldIsSecure,
            waitForModifiers: waitForModifierRelease,
            copySelection: { mayCopy, keptChanging in
                await DictationClipboard.shared.copySelection(
                    on: pasteboard, mayCopy: mayCopy, keptChanging: keptChanging
                ) {
                    postCommandC(to: application.processIdentifier)
                }
            },
            isProcessLive: { !application.isTerminated })
        return await captureClipboardSelection(
            applicationName: application.localizedName, destination: destination, probe: probe)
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
                if let failure = probe.failureBeforeCopy() { return ClipboardSelectionProbe.atReplace(failure) }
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

    /// A busy app can miss a read. A different element is final; a focus still unreadable refuses.
    @MainActor
    static func focusStays(on element: AXUIElement, read: () -> AXUIElement?) -> Bool {
        answered(read).map { CFEqual($0, element) } ?? false
    }

    /// The same patience for a field's security. One still unreadable does not count as secure.
    @MainActor
    static func settledSecurity(read: () -> FocusedFieldSecurity) -> FocusedFieldSecurity {
        answered {
            let security = read()
            return security == .unavailable ? nil : security
        } ?? .unavailable
    }

    @MainActor
    private static func answered<Value>(_ read: () -> Value?) -> Value? {
        for _ in 0..<3 {
            if let value = read() { return value }
        }
        return nil
    }

    /// The selected span and its text through Accessibility; nil when the field exposes neither.
    @MainActor
    private static func accessibleSelection(
        in element: AXUIElement
    ) -> (NSRange, String, DictationTextReadback)? {
        guard let readback = DictationTextReadback.accessibility(element),
              let position = readback.position(), position.isValid, position.selection.length > 0,
              position.selection.length <= DictationTextReadback.maximumUTF16Length,
              let text = readback.string(position.selection),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return (position.selection, text, readback)
    }
}
