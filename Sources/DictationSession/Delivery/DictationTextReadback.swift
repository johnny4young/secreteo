import Foundation

/// Verification reads only the proposed insertion's span. The other reads are
/// at most `contextLength` units on each side of the selection, to space the
/// insertion; none is kept, except the short boundary anchors opted-in edit
/// learning holds until the next insertion. The whole external document is never needed.
@MainActor
struct DictationTextReadback {
    struct Position: Equatable, Sendable {
        let selection: NSRange
        let characterCount: Int

        var isValid: Bool {
            characterCount >= 0 && selection.location >= 0 && selection.location != NSNotFound
                && selection.length >= 0 && selection.location <= characterCount
                && selection.length <= characterCount - selection.location
        }
    }

    // A verification bound, not a dictation-length limit: longer output is
    // still sent in full, but is never materialized from an external AX server.
    static let maximumUTF16Length = 16_384
    static let observationWindow: Duration = .milliseconds(750)
    /// One character, or one surrogate pair or combining sequence.
    static let contextLength = 2

    let position: () -> Position?
    let string: (NSRange) -> String?
    var now: () -> ContinuousClock.Instant = { ContinuousClock.now }
    var pause: () async throws -> Void = { try await Task.sleep(for: .milliseconds(25)) }
    /// Nil means the editor's text around the selection is never requested.
    var context: ((NSRange) -> String?)?
    /// Opt-in: reads more of the text before the caret to match the first word's case.
    var caretCase: DictationCaretCase?
    var readPosition: (@MainActor () async -> AXReadbackWorker.ReadOutcome<Position>)?
    var readString: (@MainActor (NSRange) async -> AXReadbackWorker.ReadOutcome<String>)?
    var readContext: (@MainActor (NSRange) async -> AXReadbackWorker.ReadOutcome<String>)?

    func positionOutcome() async -> AXReadbackWorker.ReadOutcome<Position> {
        if let readPosition { return await readPosition() }
        return position().map(AXReadbackWorker.ReadOutcome.value) ?? .empty
    }

    func stringOutcome(_ range: NSRange) async -> AXReadbackWorker.ReadOutcome<String> {
        if let readString { return await readString(range) }
        return string(range).map(AXReadbackWorker.ReadOutcome.value) ?? .empty
    }

    func contextOutcome(_ range: NSRange) async -> AXReadbackWorker.ReadOutcome<String> {
        if let readContext { return await readContext(range) }
        return context?(range).map(AXReadbackWorker.ReadOutcome.value) ?? .empty
    }

    func baseline(for text: String) -> Position? {
        guard Self.admitsLength(of: text), let value = position() else { return nil }
        return baseline(for: text, at: value)
    }

    /// The exact output for this field and its baseline. `admits` revalidates
    /// the field (focus, secure input) immediately before any text is requested.
    /// A terminal redraws its grid at any time, so it gives caret context but no baseline to verify against.
    func prepare(
        _ text: String, inTerminal: Bool = false, admits: () -> Bool
    ) -> (text: String, baseline: Position?) {
        guard Self.admitsLength(of: text), let value = position(), value.isValid else { return (text, nil) }
        guard let context, admits() else {
            return (text, inTerminal ? nil : baseline(for: text, at: value))
        }
        let start = value.selection.location
        let end = start + value.selection.length
        let beforeLength = min(caretCase == nil ? Self.contextLength : DictationCaretCase.contextLength, start)
        let afterLength = min(Self.contextLength, value.characterCount - end)
        let before = beforeLength == 0 ? "" : context(NSRange(location: start - beforeLength, length: beforeLength))
        let after = afterLength == 0 ? "" : context(NSRange(location: end, length: afterLength))
        let cased = before.flatMap { preceding in
            caretCase?.adapt(text, after: preceding, atFieldStart: beforeLength == start)
        } ?? text
        let output = DictationCaretJoin.join(cased, after: before, before: after, inTerminal: inTerminal)
        return (output, inTerminal ? nil : baseline(for: output, at: value))
    }

    /// Async counterpart to `prepare`; revalidates `admits` after every suspension
    /// and never treats timeout or cancellation as empty field context.
    func prepareAsync(
        _ text: String, inTerminal: Bool = false, admits: () -> Bool
    ) async -> (text: String, baseline: Position?) {
        guard Self.admitsLength(of: text), !Task.isCancelled else { return (text, nil) }
        guard case .value(let value) = await positionOutcome(), !Task.isCancelled, value.isValid else {
            return (text, nil)
        }
        guard readContext != nil || context != nil else {
            return (text, inTerminal ? nil : baseline(for: text, at: value))
        }
        guard admits(), !Task.isCancelled else { return (text, nil) }
        let start = value.selection.location
        let end = start + value.selection.length
        let beforeLength = min(caretCase == nil ? Self.contextLength : DictationCaretCase.contextLength, start)
        let afterLength = min(Self.contextLength, value.characterCount - end)
        guard let before = await readContextChunk(
            location: start - beforeLength, length: beforeLength, admits: admits
        ) else { return (text, nil) }
        guard let after = await readContextChunk(
            location: end, length: afterLength, admits: admits
        ) else { return (text, nil) }
        let cased = before.flatMap { preceding in
            caretCase?.adapt(text, after: preceding, atFieldStart: beforeLength == start)
        } ?? text
        let output = DictationCaretJoin.join(cased, after: before, before: after, inTerminal: inTerminal)
        return (output, inTerminal ? nil : baseline(for: output, at: value))
    }

    /// Returns `nil` when the read timed out, was cancelled, or `admits()` failed.
    private func readContextChunk(
        location: Int, length: Int, admits: () -> Bool
    ) async -> String?? {
        guard length > 0 else { return .some("") }
        let chunk: String?
        switch await contextOutcome(NSRange(location: location, length: length)) {
        case .value(let text): chunk = text
        case .empty: chunk = nil
        case .timedOut, .cancelled: return nil
        }
        guard !Task.isCancelled, admits(), !Task.isCancelled else { return nil }
        return .some(chunk)
    }

    private static func admitsLength(of text: String) -> Bool {
        let length = text.utf16.count
        return length > 0 && length <= maximumUTF16Length
    }

    private func baseline(for text: String, at value: Position) -> Position? {
        let length = text.utf16.count
        guard Self.admitsLength(of: text), value.isValid,
              length <= Int.max - (value.characterCount - value.selection.length),
              length <= Int.max - value.selection.location else { return nil }
        return value
    }

    func verify(_ text: String, from baseline: Position, target: TextInserter.Target) async -> Bool {
        let length = text.utf16.count
        let expected = Position(selection: NSRange(location: baseline.selection.location + length, length: 0),
                                characterCount: baseline.characterCount - baseline.selection.length + length)
        let span = NSRange(location: baseline.selection.location, length: length)
        let deadline = now().advanced(by: Self.observationWindow)
        // Both the deadline and attempt count bound even an injected or stalled
        // clock. AX has its own per-message timeout, not a real-time guarantee.
        for _ in 0..<30 {
            guard !Task.isCancelled, now() < deadline, target.validate() == nil,
                  !Task.isCancelled, now() < deadline else { return false }
            let positionResult = await positionOutcome()
            guard !Task.isCancelled, now() < deadline else { return false }
            guard case .value(let current) = positionResult, current.isValid else { return false }
            if current == expected {
                // Metadata IPC may have serviced a secure-field/focus change.
                // Revalidate before asking the server for any actual text.
                guard target.validate() == nil, !Task.isCancelled, now() < deadline else { return false }
                let stringResult = await stringOutcome(span)
                guard !Task.isCancelled, now() < deadline,
                      target.validate() == nil, !Task.isCancelled, now() < deadline else { return false }
                guard case .value(let observed) = stringResult else { return false }
                guard await positionOutcome() == .value(expected),
                      !Task.isCancelled, now() < deadline,
                      target.validate() == nil, !Task.isCancelled, now() < deadline else { return false }
                // Exact code units: typographic substitutions and normalization
                // are not confirmation of the literal output we sent.
                return observed.utf16.elementsEqual(text.utf16)
            }
            // A still-unchanged editor may simply not have serviced Paste yet.
            // Any other shape is ambiguous; never read a different span.
            guard current == baseline else { return false }
            do { try await pause() } catch { return false }
        }
        return false
    }
}
