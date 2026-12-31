import AppKit
import ApplicationServices
import Carbon.HIToolbox
import DictationKit

/// Inserts dictated text into a captured destination: paste-and-restore
/// (the reliable industry pattern — synthetic per-character typing breaks
/// with non-ASCII and secure fields). The synthetic ⌘V needs macOS's
/// Accessibility permission; `canInsert` checks it and (optionally)
/// triggers the system prompt.
enum TextInserter {
    struct BorrowedCFPropertyType<Value: AnyObject> {
        fileprivate let typeID: CFTypeID

        fileprivate init(typeID: CFTypeID) {
            self.typeID = typeID
        }
    }

    enum FocusedFieldSecurity: Equatable {
        case regular
        case secure
        case unavailable
    }

    @MainActor
    static func canInsert(promptIfNeeded: Bool) -> Bool {
        if AXIsProcessTrusted() { return true }
        guard promptIfNeeded else { return false }
        // Literal instead of kAXTrustedCheckOptionPrompt: the C global is
        // not concurrency-safe under Swift 6; its value is this stable key.
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// Browsers and Electron apps service the synthesized ⌘V long after the
    /// event posts; restoring the clipboard earlier makes them paste the OLD
    /// contents instead of the dictation.
    static let restoreDelay: Duration = .milliseconds(1500)
    /// Once AX readback confirms the target received the paste, the board can return promptly.
    static let verifiedRestoreDelay: Duration = .milliseconds(50)

    /// Explicit recovery Copy is a user-initiated Copy command, not a paste:
    /// like any Copy it replaces whatever the clipboard held, including several
    /// items, without reading, snapshotting or restoring the previous contents.
    @MainActor
    static func copy(
        _ text: String, to pasteboard: NSPasteboard = .general,
        writeString: (NSPasteboard, String) -> Bool = { $0.setString($1, forType: .string) }
    ) -> Bool {
        guard !text.isEmpty else { return false }
        let generation = pasteboard.declareTypes([.string], owner: nil)
        guard writeString(pasteboard, text) else { return false }
        DictationClipboard.shared.keepUserCopy(PasteboardSnapshot(text: text, changeCount: generation), on: pasteboard)
        return true
    }

    /// The focused element an app reports. `unanswered` when it did not reply, which does not say
    /// that it has none.
    struct FocusReply {
        let element: AXUIElement?
        let unanswered: Bool

        init(status: AXError, element: AXUIElement? = nil) {
            self.element = element
            unanswered = status == .cannotComplete
        }
    }

    // Main actor: asked about Secreteo itself, Accessibility runs our views' accessors on the calling thread.
    @MainActor
    static func focusedElement(in owner: AXUIElement) -> AXUIElement? {
        focusReply(in: owner).element
    }

    @MainActor
    static func focusReply(in owner: AXUIElement) -> FocusReply {
        var focused: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(owner, kAXFocusedUIElementAttribute as CFString, &focused)
        guard status == .success, let focused,
              let element = checkedCFValue(focused, as: .accessibilityElement),
              AXUIElementSetMessagingTimeout(element, 0.1) == .success else { return FocusReply(status: status) }
        return FocusReply(status: status, element: element)
    }

    @MainActor
    static func fieldSecurity(of element: AXUIElement) -> FocusedFieldSecurity {
        var role: CFTypeRef?
        let roleStatus = AXUIElementCopyAttributeValue(
            element, kAXRoleAttribute as CFString, &role)
        guard roleStatus == .success, let role = role as? String else {
            return .unavailable
        }
        if isSecureField(role: role, subrole: nil) { return .secure }

        var subrole: CFTypeRef?
        let subroleStatus = AXUIElementCopyAttributeValue(
            element, kAXSubroleAttribute as CFString, &subrole)
        switch subroleStatus {
        case .success:
            guard let subrole = subrole as? String else { return .unavailable }
            return classifyFocusedField(role: role, subrole: subrole)
        case .noValue, .attributeUnsupported:
            // Ordinary text controls commonly have no subrole. That is an
            // inspected absence, unlike a transient AX failure.
            return .regular
        default:
            return .unavailable
        }
    }

    static func classifyFocusedField(
        role: String?, subrole: String?
    ) -> FocusedFieldSecurity {
        guard role != nil else { return .unavailable }
        return isSecureField(role: role, subrole: subrole) ? .secure : .regular
    }

    /// Pure decision, split out for tests: secure text fields report the
    /// `AXSecureTextField` subrole (some apps put it in the role instead).
    static func isSecureField(role: String?, subrole: String?) -> Bool {
        let secure = "AXSecureTextField"
        return role == secure || subrole == secure
    }

    /// Dispatches `text` only to the captured process. Event dispatch is not
    /// acknowledgement that an external editor applied the edit. Waits for the physical
    /// hotkey modifiers to be released first, so the synthesized ⌘V cannot
    /// combine with a still-held ⌥/⇧/⌃ into a different app shortcut.
    @MainActor
    static func insert(
        _ text: String, into target: Target, pasteboard: NSPasteboard = .general,
        effects: Effects = .live, clipboard: DictationClipboard = .shared,
        restoresClipboard: Bool = true,
        onVerified: ((_ span: NSRange, _ output: String) -> Void)? = nil
    ) async -> DictationDeliveryOutcome {
        let sanitized = target.isTerminal ? removingTrailingLineBreaks(text) : text
        guard !sanitized.isEmpty else { return .refused(.emptyText) }
        guard target.processID > 0, effects.isProcessLive(target.processID) else {
            return .refused(.eventUnavailable)
        }
        // Fall back to paste for multiline terminal text so bracketed paste handles inner line breaks.
        if target.insertMethod == .type,
           !(target.isTerminal && sanitized.contains(where: \.isNewline)) {
            return await insertByTyping(sanitized, into: target, effects: effects, onVerified: onVerified)
        }
        // A posted event may not have read the clipboard yet. Do not replace it
        // for this dictation until the earlier restoration window has ended.
        guard await clipboard.waitForRestoration(on: pasteboard) else { return .refused(.cancelled) }
        if let failure = await failureAfterModifiers(to: target, effects: effects) { return .refused(failure) }

        let prepared = await target.readback?.prepare(sanitized, inTerminal: target.isTerminal) {
            target.validate() == nil
        } ?? (text: sanitized, baseline: nil)
        let output = prepared.text
        let baseline = prepared.baseline
        guard !Task.isCancelled else { return .refused(.cancelled) }
        let context = DirectInsertContext(
            output: output, baseline: baseline, pasteboard: pasteboard,
            effects: effects, clipboard: clipboard, onVerified: onVerified)
        if !restoresClipboard {
            return await insertDirectWithoutRestoring(context, into: target)
        }
        // AX can service a new clipboard owner. Borrow after that inspection,
        // so refusing this attempt restores the latest owner. A clipboard that
        // cannot be captured completely is never replaced: the refusal keeps
        // the output in recovery and leaves the clipboard untouched.
        guard let loan = clipboard.borrow(output, on: pasteboard) else {
            return .refused(Task.isCancelled ? .cancelled : .clipboardUnavailable)
        }
        // Saving the clipboard can block, so the target is asked after a run loop turn.
        let failure: DictationDeliveryOutcome.Refusal? = await clipboard.holding(pasteboard) {
            guard await letRunLoopTurn() else { return .cancelled }
            return await failureBeforeBorrowedPost(loan: loan, to: target, context: context)
        }
        if let failure {
            clipboard.restore(loan, on: pasteboard)
            return .refused(failure)
        }
        return await post(on: loan, to: target, context: context)
    }

    /// AppKit refreshes which app is frontmost or gone only when the main run loop turns, and a
    /// blocking read holds it. False when cancelled.
    @MainActor
    static func letRunLoopTurn() async -> Bool {
        (try? await Task.sleep(for: .milliseconds(10))) != nil
    }

    /// Posts the paste while the loan owns the board, then schedules its restoration.
    @MainActor
    private static func post(
        on loan: DictationClipboard.Loan, to target: Target, context: DirectInsertContext
    ) async -> DictationDeliveryOutcome {
        let baselineKeyDowns = context.effects.userKeyDownCount()
        guard postPasteEvent(to: target, effects: context.effects) else {
            context.clipboard.restore(loan, on: context.pasteboard)
            return .refused(.eventUnavailable)
        }
        context.clipboard.restoreLater(loan, on: context.pasteboard, after: restoreDelay)
        let outcome = await verifyPosted(context, into: target, baselineKeyDowns: baselineKeyDowns)
        if outcome == .verified {
            context.clipboard.accelerateRestoration(loan, on: context.pasteboard, after: verifiedRestoreDelay)
        }
        return outcome
    }

    @MainActor
    private struct DirectInsertContext {
        let output: String
        let baseline: DictationTextReadback.Position?
        let pasteboard: NSPasteboard
        let effects: Effects
        let clipboard: DictationClipboard
        let onVerified: ((_ span: NSRange, _ output: String) -> Void)?
    }

    @MainActor
    private static func failureBeforeBorrowedPost(
        loan: DictationClipboard.Loan, to target: Target, context: DirectInsertContext
    ) async -> DictationDeliveryOutcome.Refusal? {
        if let failure = await failureBeforePosting(to: target, baseline: context.baseline) { return failure }
        // AX IPC can let another clipboard owner publish during validation.
        // Never send that owner's text as if it were this dictation; retiring
        // the loan never writes over that newer owner.
        guard context.clipboard.isCurrent(loan, on: context.pasteboard) else { return .clipboardUnavailable }
        guard context.effects.isProcessLive(target.processID) else { return .eventUnavailable }
        return nil
    }

    @MainActor
    private static func postPasteEvent(to target: Target, effects: Effects) -> Bool {
        target.route == .session ? effects.postToSession() : effects.post(target.processID)
    }

    @MainActor
    private static func verifyPosted(
        _ context: DirectInsertContext, into target: Target, baselineKeyDowns: UInt32
    ) async -> DictationDeliveryOutcome {
        await finalizeVerifiedOutcome(
            output: context.output,
            baseline: context.baseline,
            into: target,
            effects: context.effects,
            allowsIntermediateProgress: false,
            baselineKeyDowns: baselineKeyDowns,
            onVerified: context.onVerified)
    }

    /// Explicit recovery paste when the user accepts losing an uncapturable clipboard.
    /// Keeps every target, focus, secure-field, and process check, and clears the board afterwards.
    @MainActor
    private static func insertDirectWithoutRestoring(
        _ context: DirectInsertContext, into target: Target
    ) async -> DictationDeliveryOutcome {
        if let failure = await failureBeforePosting(to: target, baseline: context.baseline) {
            return .refused(failure)
        }
        guard context.effects.isProcessLive(target.processID) else {
            return .refused(.eventUnavailable)
        }
        guard let loan = context.clipboard.borrowClearing(context.output, on: context.pasteboard) else {
            return .refused(Task.isCancelled ? .cancelled : .clipboardUnavailable)
        }
        return await post(on: loan, to: target, context: context)
    }

    @MainActor
    static func failureAfterModifiers(
        to target: Target, effects: Effects
    ) async -> DictationDeliveryOutcome.Refusal? {
        guard await effects.waitForModifiers() else {
            return Task.isCancelled ? .cancelled : .modifiersStillPressed
        }
        guard !Task.isCancelled else { return .cancelled }
        guard effects.isProcessLive(target.processID) else { return .eventUnavailable }
        let failure = target.validate()
        return Task.isCancelled ? .cancelled : failure
    }

    @MainActor
    static func failureBeforePosting(
        to target: Target, baseline: DictationTextReadback.Position?
    ) async -> DictationDeliveryOutcome.Refusal? {
        let failure = target.validate()
        guard !Task.isCancelled else { return .cancelled }
        if let failure { return failure }
        if let baseline {
            let current = await target.readback?.currentPosition()
            guard !Task.isCancelled else { return .cancelled }
            guard let current, current.isValid else { return .focusUnavailable }
            guard current == baseline else { return .targetChanged }
            // Readback is another AX call that can service a focus transition.
            let finalFailure = target.validate()
            return Task.isCancelled ? .cancelled : finalFailure
        }
        return nil
    }

    @MainActor
    struct Effects {
        var waitForModifiers: () async -> Bool
        var post: (pid_t) -> Bool
        var isProcessLive: (pid_t) -> Bool = { _ in true }
        /// Session-stream paste for `EventRoute.session` targets only.
        var postToSession: () -> Bool = { false }
        var postUnicodeChunk: (String, pid_t, EventRoute) -> Bool = TextInserter.postUnicodeChunk
        var postReturn: (pid_t, EventRoute) -> Bool = TextInserter.postReturnKey
        var physicalModifiersHeld: () -> Bool = TextInserter.physicalModifiersHeld
        var userKeyDownCount: () -> UInt32 = TextInserter.userKeyDownCount
        var pauseBetweenChunks: () async throws -> Void = { try await Task.sleep(for: .milliseconds(5)) }
        var now: () -> ContinuousClock.Instant = { ContinuousClock.now }

        static var live: Self {
            Self(
                waitForModifiers: TextInserter.waitForModifierRelease,
                post: TextInserter.postCommandV,
                isProcessLive: { processID in
                    guard processID > 0,
                          let application = NSRunningApplication(processIdentifier: processID)
                    else { return false }
                    return !application.isTerminated
                },
                postToSession: TextInserter.postSessionCommandV,
                postUnicodeChunk: TextInserter.postUnicodeChunk,
                postReturn: TextInserter.postReturnKey,
                physicalModifiersHeld: TextInserter.physicalModifiersHeld,
                userKeyDownCount: TextInserter.userKeyDownCount,
                pauseBetweenChunks: { try await Task.sleep(for: .milliseconds(5)) })
        }
    }

    /// Bounded wait for every physical modifier to be released. The dictation
    /// hotkey is a modifier chord (⌃⌥⌘D by default); on the toggle path the
    /// paste can fire milliseconds after the keypress, while the chord is
    /// still down. The bound keeps a stuck key from blocking delivery.
    @MainActor
    static func waitForModifierRelease() async -> Bool {
        for _ in 0..<50 {
            guard !Task.isCancelled else { return false }
            let flags = CGEventSource.flagsState(.combinedSessionState)
            let held: CGEventFlags = [
                .maskCommand, .maskAlternate, .maskControl, .maskShift
            ]
            if flags.isDisjoint(with: held) { return true }
            do {
                try await Task.sleep(for: .milliseconds(20))
            } catch {
                return false
            }
        }
        return false
    }

    private static func postCommandV(to processID: pid_t) -> Bool {
        guard let (keyDown, keyUp) = commandVEvents() else { return false }
        keyDown.postToPid(processID)
        keyUp.postToPid(processID)
        return true
    }

    /// The session event stream, exactly as delivery worked before destination
    /// pinning. Used only for targets whose focused field could not be pinned.
    private static func postSessionCommandV() -> Bool {
        guard let (keyDown, keyUp) = commandVEvents() else { return false }
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        return true
    }

    /// Copies the target's selection; the caller owns the clipboard around it.
    @MainActor
    static func postCommandC(to processID: pid_t) -> Bool {
        let keyCode = commandKeyCode(for: "c", fallback: CGKeyCode(kVK_ANSI_C))
        guard let (keyDown, keyUp) = commandEvents(keyCode: keyCode) else { return false }
        keyDown.postToPid(processID)
        keyUp.postToPid(processID)
        return true
    }

    private static func commandVEvents() -> (CGEvent, CGEvent)? {
        commandEvents(keyCode: pasteKeyCode())
    }

    private static func commandEvents(keyCode: CGKeyCode) -> (CGEvent, CGEvent)? {
        let source = CGEventSource(stateID: .combinedSessionState)
        guard
            let keyDown = CGEvent(
                keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
            let keyUp = CGEvent(
                keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else { return nil }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        return (keyDown, keyUp)
    }

    /// Resolves the virtual keycode for `⌘V` from the current layout's Command
    /// modifier table so QWERTY, pure Dvorak, Dvorak-QWERTY ⌘, and custom
    /// Command-QWERTY layouts resolve from one source. Non-Latin layouts without
    /// a Latin Command layer fall back to the QWERTY position.
    private static func pasteKeyCode() -> CGKeyCode {
        commandKeyCode(for: "v", fallback: CGKeyCode(kVK_ANSI_V))
    }

    private static func commandKeyCode(
        for character: Character,
        fallback: CGKeyCode
    ) -> CGKeyCode {
        guard let layoutData = currentKeyboardLayoutData() else { return fallback }
        return commandKeyCode(for: character, in: layoutData) ?? fallback
    }

    static func commandKeyCode(
        for character: Character,
        in layoutData: CFData,
        keyboardType: UInt32 = UInt32(LMGetKbdType())
    ) -> CGKeyCode? {
        guard CFDataGetLength(layoutData) >= MemoryLayout<UCKeyboardLayout>.size,
              let bytes = CFDataGetBytePtr(layoutData),
              character.unicodeScalars.count == 1,
              let targetScalar = character.unicodeScalars.first
        else { return nil }
        let targetASCII = lowercaseASCII(targetScalar.value)
        let layout = UnsafeRawPointer(bytes)
            .assumingMemoryBound(to: UCKeyboardLayout.self)
        let commandModifierState = UInt32(cmdKey >> 8)
        return withExtendedLifetime(layoutData) {
            for candidate: UInt16 in 0..<128 {
                var deadKeyState: UInt32 = 0
                var chars = [UniChar](repeating: 0, count: 4)
                var length = 0
                let status = UCKeyTranslate(
                    layout, candidate, UInt16(kUCKeyActionDisplay), commandModifierState,
                    keyboardType, UInt32(kUCKeyTranslateNoDeadKeysMask),
                    &deadKeyState, chars.count, &length, &chars)
                guard status == noErr, length == 1,
                      let scalar = UnicodeScalar(chars[0])
                else { continue }
                if lowercaseASCII(scalar.value) == targetASCII {
                    return CGKeyCode(candidate)
                }
            }
            return nil
        }
    }

    private static func lowercaseASCII(_ value: UInt32) -> UInt32 {
        (0x41...0x5A).contains(value) ? value + 0x20 : value
    }

    /// TIS properties are borrowed, untyped C pointers. Promote the value to
    /// a strong Swift reference while the retained input source is alive, and
    /// reject a wrong-typed third-party property before any typed CF operation.
    private static func currentKeyboardLayoutData() -> CFData? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else {
            return nil
        }
        return withExtendedLifetime(source) {
            typedUnretainedCFProperty(
                TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData),
                as: .data)
        }
    }

    /// Accepts only CF object pointers supplied by APIs such as
    /// `TISGetInputSourceProperty`; the exact runtime type must still match.
    static func typedUnretainedCFProperty<Property: AnyObject>(
        _ pointer: UnsafeMutableRawPointer?,
        as propertyType: BorrowedCFPropertyType<Property>
    ) -> Property? {
        guard let pointer else { return nil }
        let value = Unmanaged<CFTypeRef>.fromOpaque(pointer).takeUnretainedValue()
        return checkedCFValue(value, as: propertyType)
    }

    static func checkedCFValue<Property: AnyObject>(
        _ value: CFTypeRef, as propertyType: BorrowedCFPropertyType<Property>
    ) -> Property? {
        guard CFGetTypeID(value) == propertyType.typeID else { return nil }
        return value as? Property
    }
}

extension TextInserter {
    /// Cuts at the first line break after the last word, keeping inner line breaks. Blank text becomes empty.
    static func removingTrailingLineBreaks(_ text: String) -> String {
        guard let lastWord = text.lastIndex(where: { !$0.isWhitespace }) else { return "" }
        return String(text[..<(text[lastWord...].firstIndex(where: \.isNewline) ?? text.endIndex)])
    }
}

extension TextInserter.BorrowedCFPropertyType where Value == CFString {
    static var string: Self { Self(typeID: CFStringGetTypeID()) }
}

extension TextInserter.BorrowedCFPropertyType where Value == CFData {
    static var data: Self { Self(typeID: CFDataGetTypeID()) }
}

extension TextInserter.BorrowedCFPropertyType where Value == CFNumber {
    static var number: Self { Self(typeID: CFNumberGetTypeID()) }
}

extension TextInserter.BorrowedCFPropertyType where Value == AXValue {
    static var accessibilityValue: Self { Self(typeID: AXValueGetTypeID()) }
}
extension TextInserter.BorrowedCFPropertyType where Value == AXUIElement {
    static var accessibilityElement: Self { Self(typeID: AXUIElementGetTypeID()) }
}

extension TextInserter.BorrowedCFPropertyType where Value == CFURL {
    static var url: Self { Self(typeID: CFURLGetTypeID()) }
}
