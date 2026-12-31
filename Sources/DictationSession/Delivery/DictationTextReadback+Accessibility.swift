import ApplicationServices
import Foundation

extension DictationTextReadback {
    static func accessibility(_ element: AXUIElement, processID: pid_t? = nil) -> Self? {
        // Timeout applies to this exact AX object, not equal instances or all
        // clients. Do not change the process-global system-wide timeout.
        guard AXUIElementSetMessagingTimeout(element, 0.1) == .success else { return nil }
        let read: (NSRange) -> String? = { span in
            guard case .value(let text) = copyString(span, from: element) else { return nil }
            return text
        }
        var readback = Self(position: {
            guard let rangeValue = attribute(kAXSelectedTextRangeAttribute, of: element),
                  let range = TextInserter.checkedCFValue(rangeValue, as: .accessibilityValue),
                  AXValueGetType(range) == .cfRange,
                  let countValue = attribute(kAXNumberOfCharactersAttribute, of: element),
                  let count = characterCount(countValue) else { return nil }
            var selection = CFRange()
            guard AXValueGetValue(range, .cfRange, &selection) else { return nil }
            return Position(selection: NSRange(location: selection.location, length: selection.length),
                            characterCount: count)
        }, string: read)
        readback.context = read

        var elementPID: pid_t = 0
        if AXUIElementGetPid(element, &elementPID) == .success,
           AXReadbackWorker.shouldRunOffMain(expectedPID: processID, elementPID: elementPID) {
            let worker = AXReadbackWorker()
            let box = DictationBrowserURLReader.AXElementBox(element: element)
            let readAsync: @MainActor (NSRange) async -> AXReadbackWorker.ReadOutcome<String> = { span in
                await worker.read { copyString(span, from: box.element) }
            }
            readback.readPosition = {
                await worker.read { copyPosition(from: box.element) }
            }
            readback.readString = readAsync
            readback.readContext = readAsync
        }
        return readback
    }

    nonisolated static func characterCount(_ value: CFTypeRef) -> Int? {
        guard let number = TextInserter.checkedCFValue(value, as: .number) else { return nil }
        // CFNumberGetValue's integer conversion and NSNumber equality can both
        // accept Double(2^63) as Int.max. Swift's exact floating conversion must
        // fence that boundary before any native-index conversion.
        if CFNumberIsFloatType(number) {
            var floating = 0.0
            guard CFNumberGetValue(number, .doubleType, &floating),
                  let count = Int(exactly: floating), count >= 0 else { return nil }
            return count
        }
        var count = 0
        guard CFNumberGetValue(number, .cfIndexType, &count), count >= 0 else { return nil }
        return count
    }

    nonisolated private static func copyPosition(
        from element: AXUIElement
    ) -> AXReadbackWorker.ReadOutcome<Position> {
        // One batched IPC keeps two slow replies from blowing the single-read budget.
        let attributes = [
            kAXSelectedTextRangeAttribute as CFString,
            kAXNumberOfCharactersAttribute as CFString
        ] as CFArray
        var values: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(
            element, attributes, AXCopyMultipleAttributeOptions(rawValue: 0), &values)
        if status == .cannotComplete { return .timedOut }
        guard status == .success, let values, CFArrayGetCount(values) == 2 else {
            return .empty
        }
        return withExtendedLifetime(values) {
            guard let rangePtr = CFArrayGetValueAtIndex(values, 0),
                  let countPtr = CFArrayGetValueAtIndex(values, 1) else {
                return .empty
            }
            let rangeRef = Unmanaged<CFTypeRef>.fromOpaque(rangePtr).takeUnretainedValue()
            let countRef = Unmanaged<CFTypeRef>.fromOpaque(countPtr).takeUnretainedValue()
            if isCannotCompleteError(rangeRef) || isCannotCompleteError(countRef) {
                return .timedOut
            }
            guard let range = TextInserter.checkedCFValue(rangeRef, as: .accessibilityValue),
                  AXValueGetType(range) == .cfRange,
                  let count = characterCount(countRef) else {
                return .empty
            }
            var selection = CFRange()
            guard AXValueGetValue(range, .cfRange, &selection) else { return .empty }
            return .value(Position(
                selection: NSRange(location: selection.location, length: selection.length),
                characterCount: count))
        }
    }

    nonisolated private static func copyString(
        _ span: NSRange, from element: AXUIElement
    ) -> AXReadbackWorker.ReadOutcome<String> {
        var range = CFRange(location: span.location, length: span.length)
        guard let parameter = AXValueCreate(.cfRange, &range) else { return .empty }
        var value: CFTypeRef?
        let status = AXUIElementCopyParameterizedAttributeValue(
            element, kAXStringForRangeParameterizedAttribute as CFString, parameter, &value)
        if status == .cannotComplete { return .timedOut }
        guard status == .success, let value, CFGetTypeID(value) == CFStringGetTypeID(),
              let text = value as? String else {
            return .empty
        }
        return .value(text)
    }

    nonisolated private static func isCannotCompleteError(_ value: CFTypeRef) -> Bool {
        guard let axValue = TextInserter.checkedCFValue(value, as: .accessibilityValue),
              AXValueGetType(axValue) == .axError else { return false }
        var error = AXError.success
        return AXValueGetValue(axValue, .axError, &error) && error == .cannotComplete
    }

    nonisolated private static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }
}
