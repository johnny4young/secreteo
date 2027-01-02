import ApplicationServices
import Foundation

extension DictationTextReadback {
    static func accessibility(_ element: AXUIElement) -> Self? {
        // Timeout applies to this exact AX object, not equal instances or all
        // clients. Do not change the process-global system-wide timeout.
        guard AXUIElementSetMessagingTimeout(element, 0.1) == .success else { return nil }
        let read: (NSRange) -> String? = { copyString($0, from: element) }
        var readback = Self(position: { copyPosition(from: element) }, string: read)
        readback.context = read
        // Asked about Secreteo itself, Accessibility runs our views' accessors on the calling thread.
        var elementPID: pid_t = 0
        if AXUIElementGetPid(element, &elementPID) == .success,
           elementPID != ProcessInfo.processInfo.processIdentifier {
            let box = DictationBrowserURLReader.AXElementBox(element: element)
            readback.readPosition = { await offMain { copyPosition(from: box.element) } }
            readback.readString = { span in await offMain { copyString(span, from: box.element) } }
        }
        return readback
    }

    /// Outlasts the two messaging timeouts of a position read, so it only cuts off a read that ignores them.
    static let readBudget: Duration = .milliseconds(250)

    /// Runs a blocking read off the main actor. Nil when it does not answer in time.
    static func offMain<Value: Sendable>(
        budget: Duration = readBudget, _ read: @escaping @Sendable () -> Value?
    ) async -> Value? {
        // Once abandoned, a read still waiting for its turn must not ask the app for text.
        let task = Task.detached(executorPreference: ReadExecutor.shared, priority: .userInitiated) {
            Task.isCancelled ? nil : read()
        }
        guard let answer = await DictationBoundedRace.awaitValue(task, budget: budget) else { return nil }
        return answer
    }

    /// Its own queue: a busy cooperative pool would use up a read's budget before it starts.
    private final class ReadExecutor: TaskExecutor {
        static let shared = ReadExecutor()
        private let queue = DispatchQueue(label: "com.johnny4young.secreteo.ax-readback", qos: .userInitiated)

        func enqueue(_ job: consuming ExecutorJob) {
            let job = UnownedJob(job)
            queue.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
        }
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

    /// Two requests, so each attribute has the whole messaging timeout to answer.
    nonisolated private static func copyPosition(from element: AXUIElement) -> Position? {
        guard let rangeValue = attribute(kAXSelectedTextRangeAttribute, of: element),
              let range = TextInserter.checkedCFValue(rangeValue, as: .accessibilityValue),
              AXValueGetType(range) == .cfRange,
              let countValue = attribute(kAXNumberOfCharactersAttribute, of: element),
              let count = characterCount(countValue) else { return nil }
        var selection = CFRange()
        guard AXValueGetValue(range, .cfRange, &selection) else { return nil }
        return Position(selection: NSRange(location: selection.location, length: selection.length),
                        characterCount: count)
    }

    nonisolated private static func copyString(_ span: NSRange, from element: AXUIElement) -> String? {
        var range = CFRange(location: span.location, length: span.length)
        guard let parameter = AXValueCreate(.cfRange, &range) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element, kAXStringForRangeParameterizedAttribute as CFString, parameter, &value) == .success,
            let value, CFGetTypeID(value) == CFStringGetTypeID() else { return nil }
        return value as? String
    }

    nonisolated private static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }
}
