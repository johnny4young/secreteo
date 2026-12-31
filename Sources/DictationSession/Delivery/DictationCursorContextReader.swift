import ApplicationServices
import Carbon.HIToolbox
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

    private static let authSchemes: Set<String> = ["bearer", "basic"]
    private static let schemePunctuation = CharacterSet.punctuationCharacters.union(.symbols)
    private static let authHeaderRegex = try? NSRegularExpression(
        pattern: #"(?i)(?:^|[\s"'(\[:=])(?:bearer|basic)\s+[^\s]+"#)
    private static let secretLabelRegex = try? NSRegularExpression(
        pattern: #"(?i)\b(?:password|passwd|pwd|secret|token|api[-_]?key|x-api-key|authorization)\b"#
            + #"\s*[:=]\s*["']?(?:(?:bearer|basic|token)\s+)?[^\s"',;)]+"#)
    private static let bareSecretLabelRegex = try? NSRegularExpression(
        pattern: #"(?i)\b(?:password|passwd|pwd|api[-_]?key|x-api-key)\s+[^\s"',;)]+"#)
    private static let querySecretRegex = try? NSRegularExpression(
        pattern: #"(?i)[?&](?:token|access_token|id_token|refresh_token|api[-_]?key|apikey|key|secret|"#
            + #"client_secret|password|passwd|pwd|auth|signature|sig|code)=[^&\s#"')]+"#)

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

    /// Drops truncated left-edge fragments when reading mid-field so partial secrets,
    /// URLs, or `Bearer`/`Basic` auth arguments never enter extracted hints.
    static func trimEdgeFragment(_ raw: String, startsMidField: Bool) -> String? {
        guard startsMidField else { return raw.isEmpty ? nil : raw }
        guard let firstSpace = raw.firstIndex(where: isBoundaryWhitespace) else { return nil }
        var cursor = skipWhitespace(from: firstSpace, in: raw)
        guard cursor < raw.endIndex else { return nil }

        let firstTokenEnd = raw[cursor...].firstIndex(where: isBoundaryWhitespace) ?? raw.endIndex
        let firstToken = String(raw[cursor..<firstTokenEnd])
        cursor = skipWhitespace(from: firstTokenEnd, in: raw)

        if isAuthSchemeToken(firstToken), cursor < raw.endIndex {
            let argEnd = raw[cursor...].firstIndex(where: isBoundaryWhitespace) ?? raw.endIndex
            cursor = skipWhitespace(from: argEnd, in: raw)
        }
        guard cursor < raw.endIndex else { return nil }
        return String(raw[cursor...])
    }

    static func scrubSecrets(from text: String) -> String {
        var cleaned = text
        // Match labeled headers first so removing `bearer <tok>` never leaves `Authorization:` to swallow the next word.
        let ordered = [secretLabelRegex, authHeaderRegex, bareSecretLabelRegex, querySecretRegex]
        for regex in ordered.compactMap({ $0 }) {
            let range = NSRange(cleaned.startIndex..., in: cleaned)
            cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: " ")
        }
        return cleaned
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
        guard let trimmed = trimEdgeFragment(raw, startsMidField: startsMidField) else { return [] }
        let snippet = scrubSecrets(from: trimmed)
        return DictationScreenVocabulary.extractTerms(from: [snippet], maximumTerms: limit, lexicon: lexicon)
    }

    static func readTerms(
        processID: pid_t,
        element: AXUIElement,
        ownProcessID: pid_t = ProcessInfo.processInfo.processIdentifier,
        isSecureEventInputEnabled: () -> Bool = { IsSecureEventInputEnabled() }
    ) -> [String] {
        let deadline = ContinuousClock.now + timeBudget
        guard isPermittedProcess(elementPID: processID, ownProcessID: ownProcessID),
              !isSecureEventInputEnabled(),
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
        guard ContinuousClock.now < deadline, !isSecureEventInputEnabled(), !Task.isCancelled,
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

    private static func isAuthSchemeToken(_ token: String) -> Bool {
        let trimmed = token.trimmingCharacters(in: schemePunctuation).lowercased()
        if authSchemes.contains(trimmed) { return true }
        let parts = trimmed.split(whereSeparator: { $0 == ":" || $0 == "=" })
        guard let last = parts.last else { return false }
        return authSchemes.contains(String(last).trimmingCharacters(in: schemePunctuation))
    }

    private static func isBoundaryWhitespace(_ character: Character) -> Bool {
        character.isWhitespace || character.isNewline
    }

    private static func skipWhitespace(from index: String.Index, in text: String) -> String.Index {
        var cursor = index
        while cursor < text.endIndex, isBoundaryWhitespace(text[cursor]) {
            cursor = text.index(after: cursor)
        }
        return cursor
    }
}
