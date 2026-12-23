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
    var requiresWholeLineConfirmation = false

    var allowsReplace: Bool { !requiresWholeLineConfirmation }
}

extension TextInserter {
    @MainActor
    struct ClipboardSelectionProbe {
        var hasPinnedElement: Bool
        var focusIsUnchanged: () -> Bool
        var focusedFieldSecurity: () -> FocusedFieldSecurity
        var waitForModifiers: () async -> Bool
        var copySelection: () async -> CopiedSelection?
    }

    /// True when a ⌘C copy looks like an editor's copy-current-line fallback:
    /// one non-empty line ending in a single line break (`\r\n`, `\n` or `\r`).
    static func looksLikeUnselectedWholeLine(_ text: String) -> Bool {
        var scalars = text.unicodeScalars[...]
        guard let last = scalars.last else { return false }
        if last == "\n" {
            scalars = scalars.dropLast()
            if scalars.last == "\r" { scalars = scalars.dropLast() }
        } else if last == "\r" {
            scalars = scalars.dropLast()
        } else {
            return false
        }
        guard !scalars.contains("\n"), !scalars.contains("\r") else { return false }
        return !String(scalars).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @MainActor
    static func captureSelection(
        pasteboard: NSPasteboard = .general
    ) async -> Result<CapturedSelection, SelectionRewriteFailure> {
        guard canInsert(promptIfNeeded: true) else { return .failure(.accessibilityRequired) }
        guard let application = NSWorkspace.shared.frontmostApplication,
              application.processIdentifier > 0, !application.isTerminated else { return .failure(.unavailable) }
        let element = focusedApplicationElement(application.processIdentifier)
        if let element {
            if fieldSecurity(of: element) == .secure { return .failure(.secureField) }
        } else if sessionFocusedFieldSecurity(expectedProcessID: application.processIdentifier) == .secure {
            return .failure(.secureField)
        }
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
            hasPinnedElement: element != nil,
            focusIsUnchanged: focusIsUnchanged,
            focusedFieldSecurity: {
                if let element { return fieldSecurity(of: element) }
                return sessionFocusedFieldSecurity(expectedProcessID: application.processIdentifier)
            },
            waitForModifiers: waitForModifierRelease,
            copySelection: {
                await DictationClipboard.shared.copySelectionMetadata(on: pasteboard) {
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
              !copied.isFromEmptySelection,
              !copied.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(.nothingSelected)
        }
        guard copied.text.count <= PolishDictation.maximumCharacters else { return .failure(.tooLong) }
        let text = copied.text
        return .success(CapturedSelection(
            text: text, applicationName: applicationName,
            revalidate: {
                guard probe.focusIsUnchanged() else { return .selectionChanged }
                switch probe.focusedFieldSecurity() {
                case .regular:
                    break
                case .secure:
                    return .secureField
                case .unavailable:
                    if probe.hasPinnedElement { return .selectionChanged }
                }
                guard await probe.waitForModifiers() else { return .selectionChanged }
                guard let current = await probe.copySelection(),
                      !current.isFromEmptySelection,
                      current.text == text,
                      probe.focusIsUnchanged() else {
                    return .selectionChanged
                }
                return nil
            },
            destination: destination,
            requiresWholeLineConfirmation: looksLikeUnselectedWholeLine(text)))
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
