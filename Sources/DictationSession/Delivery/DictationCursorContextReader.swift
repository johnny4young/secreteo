import ApplicationServices
import DictationKit
import Foundation

/// Bounded off-main-thread Accessibility reader for spelling hints immediately before the caret.
/// Used only in Polish mode when opted in; never mutates the element's messaging timeout.
enum DictationCursorContextReader {
    static let defaultsKey = "dictationPolishCursorContext"
    static let maximumUTF16Length = 240
    static let maximumTerms = 20
    static let timeBudget: Duration = .milliseconds(75)
    static let deliveryAwaitBudget: Duration = .milliseconds(50)

    /// A window cut mid-field starts here, so a secret whose label was cut off is not read as a hint.
    static let leftMarginUTF16Length = 80

    /// Any of these anywhere in the window drops every hint: where a secret's value ends cannot be told.
    /// Matched against folded text. "Secreteo" and "secretary" are not labels.
    private static let secretPattern = #"passw|pwd|passphrase|passcode|passkey|secret(?!eo|ar)|token|bearer|"#
        + #"credential|authoriz|autoriza|contrasen|clave|credencial|(?:api|private|access)[\s_-]*key|"#
        + #"[:=]["'\s]*basic\b|"#
        + #"(?:pass|pw|pin|key|auth|sig|signature|code|cookie|llave|firma|codigo)["']?\s*(?:[:=]|(?:is|es)\b)"#

    static func isEnabled(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: defaultsKey)
    }

    static func shouldRead(in defaults: UserDefaults, mode: DictationTextMode) -> Bool {
        isEnabled(in: defaults) && mode == .polish
    }

    static func isPermittedProcess(
        elementPID: pid_t,
        ownProcessID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> Bool {
        elementPID > 0 && elementPID != ownProcessID
    }

    /// Runs the read off the main thread while forwarding caller cancellation.
    static func detached(_ work: @escaping @Sendable () -> [String]) async -> [String] {
        let task = Task.detached(priority: .utility, operation: work)
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    static func extractPrecedingRange(
        location: Int,
        characterCount: Int,
        maxLength: Int = maximumUTF16Length
    ) -> NSRange? {
        guard location > 0, characterCount > 0, location <= characterCount, maxLength > 0 else { return nil }
        let length = min(maxLength, location)
        return NSRange(location: location - length, length: length)
    }

    static func mentionsSecret(_ text: String) -> Bool {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .range(of: secretPattern, options: .regularExpression) != nil
    }

    /// The text after the left margin, from the next whole word on.
    static func droppingLeftMargin(_ raw: String) -> Substring {
        guard let margin = raw.utf16.index(raw.startIndex, offsetBy: leftMarginUTF16Length, limitedBy: raw.endIndex),
              let space = raw[margin...].firstIndex(where: \.isWhitespace) else { return "" }
        return raw[space...]
    }

    static func boundedString(
        _ value: String,
        requestedLength: Int,
        maximumLength: Int = maximumUTF16Length
    ) -> String? {
        let limit = min(requestedLength, maximumLength)
        guard limit > 0, value.utf16.count <= limit else { return nil }
        return value
    }

    static func surrogateSafeAdjustedSpan(_ span: NSRange, text: String) -> NSRange? {
        let trimLead = DictationInsertion.SpanAnchors.hasLeadingSplitSurrogate(text) ? 1 : 0
        let trimTrail = DictationInsertion.SpanAnchors.hasTrailingSplitSurrogate(text) ? 1 : 0
        guard trimLead > 0 || trimTrail > 0 else { return span }
        let adjustedLength = span.length - trimLead - trimTrail
        guard adjustedLength > 0 else { return nil }
        return NSRange(location: span.location + trimLead, length: adjustedLength)
    }

    static func extractTerms(
        from raw: String,
        startsMidField: Bool,
        maximumTerms limit: Int = maximumTerms,
        lexicon: DictationLexicon = .system
    ) -> [String] {
        guard !mentionsSecret(raw) else { return [] }
        let snippet = startsMidField ? String(droppingLeftMargin(raw)) : raw
        // A term with a digit never helps: the number check refuses "auth two" becoming `Auth2`.
        return Array(DictationScreenVocabulary.extractTerms(from: [snippet], maximumTerms: .max, lexicon: lexicon)
            .filter { !$0.contains(where: \.isNumber) }
            .prefix(limit))
    }

    static func readTerms(
        processID: pid_t,
        element: AXUIElement,
        ownProcessID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> [String] {
        let deadline = ContinuousClock.now + timeBudget
        guard isPermittedProcess(elementPID: processID, ownProcessID: ownProcessID),
              !Task.isCancelled,
              AXIsProcessTrusted() else { return [] }
        // WebKit hosts web text nodes in out-of-process helper PIDs, so reject only zero or own PID.
        var elementPID: pid_t = 0
        guard AXUIElementGetPid(element, &elementPID) == .success,
              isPermittedProcess(elementPID: elementPID, ownProcessID: ownProcessID) else { return [] }
        guard ContinuousClock.now < deadline, !Task.isCancelled,
              DictationScreenVocabularyReader.inspectedRegularRole(of: element) != nil else { return [] }
        guard ContinuousClock.now < deadline, !Task.isCancelled,
              let rangeValue = copyAttribute(kAXSelectedTextRangeAttribute, of: element),
              let axRange = TextInserter.checkedCFValue(rangeValue, as: .accessibilityValue),
              AXValueGetType(axRange) == .cfRange else { return [] }
        var selection = CFRange()
        guard AXValueGetValue(axRange, .cfRange, &selection),
              selection.location > 0, selection.length >= 0 else { return [] }
        guard ContinuousClock.now < deadline, !Task.isCancelled,
              let countValue = copyAttribute(kAXNumberOfCharactersAttribute, of: element),
              let count = DictationTextReadback.characterCount(countValue),
              let span = extractPrecedingRange(location: selection.location, characterCount: count) else {
            return []
        }
        guard ContinuousClock.now < deadline, !Task.isCancelled,
              let (activeSpan, raw) = readSurrogateSafeString(span, of: element, deadline: deadline) else {
            return []
        }
        guard ContinuousClock.now < deadline, !Task.isCancelled,
              DictationScreenVocabularyReader.inspectedRegularRole(of: element) != nil else { return [] }
        return extractTerms(from: raw, startsMidField: activeSpan.location > 0)
    }

    private static func readSurrogateSafeString(
        _ initialSpan: NSRange,
        of element: AXUIElement,
        deadline: ContinuousClock.Instant
    ) -> (NSRange, String)? {
        guard let raw = copyString(initialSpan, of: element),
              let adjustedSpan = surrogateSafeAdjustedSpan(initialSpan, text: raw) else { return nil }
        guard adjustedSpan != initialSpan else { return (initialSpan, raw) }
        guard ContinuousClock.now < deadline, !Task.isCancelled,
              let trimmed = copyString(adjustedSpan, of: element) else { return nil }
        return (adjustedSpan, trimmed)
    }

    private static func copyAttribute(_ attribute: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    private static func copyString(_ span: NSRange, of element: AXUIElement) -> String? {
        var range = CFRange(location: span.location, length: span.length)
        guard let parameter = AXValueCreate(.cfRange, &range) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element, kAXStringForRangeParameterizedAttribute as CFString, parameter, &value) == .success,
              let value, CFGetTypeID(value) == CFStringGetTypeID(),
              let text = value as? String else { return nil }
        return boundedString(text, requestedLength: span.length)
    }
}
