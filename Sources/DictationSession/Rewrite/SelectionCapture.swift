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
    case selectionChanged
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
        var copySelection: () async -> CopiedSelection?
    }

    /// One line ending in a line break is what many editors copy when nothing is selected.
    static func looksLikeUnselectedWholeLine(_ text: String) -> Bool {
        text.last?.isNewline == true && !text.dropLast().contains(where: \.isNewline)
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
            let security = element.map(fieldSecurity(of:))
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
            return focusedApplicationElement(current.processIdentifier).map { CFEqual($0, element) } ?? false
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
            copySelection: {
                await DictationClipboard.shared.copySelection(on: pasteboard) {
                    postCommandC(to: application.processIdentifier)
                }
            })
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
        guard let copied = await probe.copySelection(),
              copied.isFromEmptySelection != true,
              !copied.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(.nothingSelected)
        }
        guard copied.text.count <= PolishDictation.maximumCharacters else { return .failure(.tooLong) }
        let text = copied.text
        return .success(CapturedSelection(
            text: text, applicationName: applicationName,
            revalidate: {
                guard probe.focusIsUnchanged() else { return .selectionChanged }
                guard !probe.fieldIsSecure() else { return .secureField }
                guard await probe.waitForModifiers(), let current = await probe.copySelection(),
                      current.isFromEmptySelection != true, current.text == text else { return .selectionChanged }
                return nil
            },
            destination: destination,
            requiresWholeLineConfirmation: copied.isFromEmptySelection == nil && looksLikeUnselectedWholeLine(text)))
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
