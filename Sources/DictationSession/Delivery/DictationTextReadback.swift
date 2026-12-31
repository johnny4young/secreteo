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
    /// Off-main counterparts for another app's field. Nil, as in the reads above, means unknown, never empty.
    var readPosition: (@MainActor () async -> Position?)?
    var readString: (@MainActor (NSRange) async -> String?)?

    func currentPosition() async -> Position? {
        if let readPosition { return await readPosition() }
        return position()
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
    ) async -> (text: String, baseline: Position?) {
        guard Self.admitsLength(of: text), let value = await currentPosition(), value.isValid
        else { return (text, nil) }
        guard context != nil else {
            return (text, inTerminal ? nil : baseline(for: text, at: value))
        }
        let start = value.selection.location
        let end = start + value.selection.length
        let beforeLength = min(caretCase == nil ? Self.contextLength : DictationCaretCase.contextLength, start)
        let afterLength = min(Self.contextLength, value.characterCount - end)
        let before = await contextText(
            NSRange(location: start - beforeLength, length: beforeLength), admits: admits)
        let after = await contextText(NSRange(location: end, length: afterLength), admits: admits)
        let cased = before.flatMap { preceding in
            caretCase?.adapt(text, after: preceding, atFieldStart: beforeLength == start)
        } ?? text
        let output = DictationCaretJoin.join(cased, after: before, before: after, inTerminal: inTerminal)
        return (output, inTerminal ? nil : baseline(for: output, at: value))
    }

    /// Empty at the field's edge; nil when the field was not admitted or did not answer.
    private func contextText(_ span: NSRange, admits: () -> Bool) async -> String? {
        guard span.length > 0 else { return "" }
        guard !Task.isCancelled, admits() else { return nil }
        if let readString { return await readString(span) }
        return context?(span)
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
        let baseCount = baseline.characterCount - baseline.selection.length
        var previousDelta = 0
        let deadline = now().advanced(by: Self.observationWindow)
        // Both the deadline and attempt count bound even an injected or stalled
        // clock. AX has its own per-message timeout, not a real-time guarantee.
        for _ in 0..<30 {
            guard !Task.isCancelled, now() < deadline, target.validate() == nil,
                  !Task.isCancelled, now() < deadline else { return false }
            guard let current = await currentPosition(), current.isValid,
                  !Task.isCancelled, now() < deadline else { return false }
            if current == expected {
                // Metadata IPC may have serviced a secure-field/focus change.
                // Revalidate before asking the server for any actual text.
                guard target.validate() == nil, !Task.isCancelled, now() < deadline else { return false }
                let observed = if let readString { await readString(span) } else { string(span) }
                guard !Task.isCancelled, now() < deadline,
                      target.validate() == nil, !Task.isCancelled, now() < deadline,
                      await currentPosition() == expected, !Task.isCancelled, now() < deadline,
                      target.validate() == nil, !Task.isCancelled, now() < deadline else { return false }
                // Exact code units: typographic substitutions and normalization
                // are not confirmation of the literal output we sent.
                return observed.map { $0.utf16.elementsEqual(text.utf16) } ?? false
            }
            // Keep polling unchanged editors (also covers replacing a selection longer than the output).
            // Once progress has advanced, regressing back to baseline fails immediately.
            if current != baseline || previousDelta > 0 {
                // A paste lands whole; only typing passes through partial states.
                guard target.insertMethod == .type,
                      current.selection.length == 0,
                      current.selection.location >= baseline.selection.location
                else { return false }
                let delta = current.selection.location - baseline.selection.location
                guard delta >= previousDelta, delta <= length,
                      current.characterCount >= baseCount,
                      current.characterCount - baseCount == delta
                else { return false }
                previousDelta = delta
            }
            do { try await pause() } catch { return false }
        }
        return false
    }
}
