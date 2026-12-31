import AppKit
import ApplicationServices
import Carbon.HIToolbox
import DictationKit

extension TextInserter {
    enum TypingSegment: Equatable {
        case text(String)
        case lineBreak
    }

    static let maxTypedUTF16Units = 20
    @MainActor static let maxTypedCharactersUTF16 = DictationTextReadback.maximumUTF16Length
    /// Lets Secreteo's own trigger tap ignore typed text. Hold Space to Mute tags the user's events differently.
    static let typedEventTag: Int64 = 0x5345_4352_5459_5045

    /// Many times what a responsive app needs, so only an app that stopped keeping up runs out.
    static func typingBudget(forSegments count: Int) -> Duration {
        max(.seconds(10), .milliseconds(50) * count)
    }

    /// Editors store each typed line break as LF, which readback compares exactly.
    static func normalizingLineBreaks(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    /// Splits normalized text on line breaks and grapheme cluster boundaries, falling back to
    /// scalars only when a single cluster exceeds the chunk limit.
    static func typingSegments(for normalized: String) -> [TypingSegment] {
        let limit = maxTypedUTF16Units
        var segments: [TypingSegment] = []
        var chunk = ""
        var chunkUnits = 0

        func flush() {
            guard !chunk.isEmpty else { return }
            segments.append(.text(chunk))
            chunk = ""
            chunkUnits = 0
        }

        for character in normalized {
            if character == "\n" {
                flush()
                segments.append(.lineBreak)
                continue
            }
            let clusterUnits = character.utf16.count
            if clusterUnits <= limit {
                if chunkUnits > 0 && chunkUnits + clusterUnits > limit {
                    flush()
                }
                chunk.append(character)
                chunkUnits += clusterUnits
                continue
            }
            flush()
            for scalar in character.unicodeScalars {
                let scalarUnits = scalar.utf16.count
                if chunkUnits > 0 && chunkUnits + scalarUnits > limit {
                    flush()
                }
                chunk.unicodeScalars.append(scalar)
                chunkUnits += scalarUnits
            }
        }
        flush()
        return segments
    }

    static func postUnicodeChunk(_ chunk: String, to processID: pid_t, route: EventRoute) -> Bool {
        let utf16 = Array(chunk.utf16)
        guard !utf16.isEmpty,
              let source = CGEventSource(stateID: .privateState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
        else { return false }
        keyDown.flags = []
        keyUp.flags = []
        utf16.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress {
                keyDown.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: base)
            }
        }
        // Leave keyUp with an empty Unicode payload so targets never insert each chunk twice.
        var empty: UniChar = 0
        keyUp.keyboardSetUnicodeString(stringLength: 0, unicodeString: &empty)
        postEventPair(keyDown, keyUp, to: processID, route: route)
        return true
    }

    static func postReturnKey(to processID: pid_t, route: EventRoute) -> Bool {
        guard let source = CGEventSource(stateID: .privateState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Return), keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Return), keyDown: false)
        else { return false }
        keyDown.flags = []
        keyUp.flags = []
        postEventPair(keyDown, keyUp, to: processID, route: route)
        return true
    }

    private static func postEventPair(_ keyDown: CGEvent, _ keyUp: CGEvent, to processID: pid_t, route: EventRoute) {
        keyDown.setIntegerValueField(.eventSourceUserData, value: typedEventTag)
        keyUp.setIntegerValueField(.eventSourceUserData, value: typedEventTag)
        switch route {
        case .process:
            keyDown.postToPid(processID)
            keyUp.postToPid(processID)
        case .session:
            // Session tap avoids feeding synthetic keyDowns back into the HID counter.
            keyDown.post(tap: .cgSessionEventTap)
            keyUp.post(tap: .cgSessionEventTap)
        }
    }

    static func physicalModifiersHeld() -> Bool {
        // Between chunks we read .hidSystemState; waitForModifierRelease() keeps .combinedSessionState.
        let flags = CGEventSource.flagsState(.hidSystemState)
        let held: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
        return !flags.isDisjoint(with: held)
    }

    /// Physical key presses and clicks so far; either can move the caret away from the text being typed.
    static func userInputCount(
        of counter: (CGEventType) -> UInt32 = { CGEventSource.counterForEventType(.hidSystemState, eventType: $0) }
    ) -> UInt32 {
        [.keyDown, .leftMouseDown, .rightMouseDown].reduce(0) { $0 &+ counter($1) }
    }

    @MainActor
    static func insertByTyping(
        _ text: String,
        into target: Target,
        effects: Effects,
        onVerified: ((_ span: NSRange, _ output: String) -> Void)? = nil
    ) async -> DictationDeliveryOutcome {
        let normalized = normalizingLineBreaks(text)
        if let failure = await failureAfterModifiers(to: target, effects: effects) { return .refused(failure) }
        let prepared = await target.readback?.prepare(normalized, inTerminal: target.isTerminal) {
            target.validate() == nil
        } ?? (text: normalized, baseline: nil)
        let output = prepared.text
        let baseline = prepared.baseline
        guard output.utf16.count <= maxTypedCharactersUTF16 else { return .refused(.eventUnavailable) }
        guard !Task.isCancelled else { return .refused(.cancelled) }
        if let failure = await failureBeforePosting(to: target, baseline: baseline) { return .refused(failure) }
        guard effects.isProcessLive(target.processID) else { return .refused(.eventUnavailable) }

        let segments = typingSegments(for: output)
        guard !segments.isEmpty else { return .refused(.emptyText) }
        // Never post kVK_Return for embedded line breaks inside a terminal.
        if target.isTerminal && segments.contains(.lineBreak) { return .refused(.eventUnavailable) }
        guard !effects.physicalModifiersHeld() else { return .refused(.modifiersStillPressed) }

        let baselineInputs = effects.userInputCount()
        if let failure = await postSegments(
            segments, into: target, effects: effects, baselineInputs: baselineInputs
        ) {
            return .refused(failure)
        }

        return await finalizeVerifiedOutcome(
            output: output,
            baseline: baseline,
            into: target,
            effects: effects,
            baselineInputs: baselineInputs,
            onVerified: onVerified)
    }

    @MainActor
    private static func postSegments(
        _ segments: [TypingSegment],
        into target: Target,
        effects: Effects,
        baselineInputs: UInt32
    ) async -> DictationDeliveryOutcome.Refusal? {
        let deadline = effects.now().advanced(by: typingBudget(forSegments: segments.count))
        for (index, segment) in segments.enumerated() {
            if index > 0 {
                do { try await effects.pauseBetweenChunks() } catch { return .typingInterrupted }
                // One slow Accessibility answer must not strand a partial text.
                let failure = await retryingUnanswered(
                    pause: { try await effects.pauseBetweenChunks() }, { target.validate() },
                    isUnanswered: { $0 == .focusUnavailable })
                guard failure == nil,
                      !Task.isCancelled,
                      effects.now() < deadline,
                      effects.isProcessLive(target.processID),
                      effects.userInputCount() == baselineInputs,
                      !effects.physicalModifiersHeld()
                else { return .typingInterrupted }
            }
            let sent: Bool = switch segment {
            case .text(let chunk): effects.postUnicodeChunk(chunk, target.processID, target.route)
            case .lineBreak: effects.postReturn(target.processID, target.route)
            }
            guard sent else {
                return index == 0 ? .eventUnavailable : .typingInterrupted
            }
        }
        return nil
    }

    @MainActor
    static func finalizeVerifiedOutcome(
        output: String,
        baseline: DictationTextReadback.Position?,
        into target: Target,
        effects: Effects,
        baselineInputs: UInt32,
        onVerified: ((_ span: NSRange, _ output: String) -> Void)?
    ) async -> DictationDeliveryOutcome {
        // Beyond post, no observation failure can make retry safe.
        guard let baseline, let readback = target.readback else { return .dispatched }
        guard await readback.verify(output, from: baseline, target: target) else { return .dispatched }
        if target.pressReturnAfterInsert,
           !target.isTerminal,
           !Task.isCancelled,
           effects.isProcessLive(target.processID),
           target.validate() == nil,
           !effects.physicalModifiersHeld(),
           effects.userInputCount() == baselineInputs,
           effects.postReturn(target.processID, target.route) {
            // The submitted field no longer holds the text that edit learning would watch.
            return .verified
        }
        onVerified?(NSRange(location: baseline.selection.location, length: output.utf16.count), output)
        return .verified
    }
}
