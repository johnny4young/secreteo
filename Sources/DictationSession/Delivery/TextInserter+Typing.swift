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
    static let maxTypingDuration: Duration = .seconds(10)

    /// Converts CRLF and bare CR to LF so each line break matches a single Return key event.
    static func normalizingLineBreaks(_ text: String) -> String {
        guard text.utf8.contains(0x0D) else { return text }
        var result = ""
        result.reserveCapacity(text.utf8.count)
        var previousWasCR = false
        for scalar in text.unicodeScalars {
            if scalar == "\r" {
                result.append("\n")
                previousWasCR = true
            } else if scalar == "\n" && previousWasCR {
                previousWasCR = false
            } else {
                result.unicodeScalars.append(scalar)
                previousWasCR = false
            }
        }
        return result
    }

    /// Splits normalized text on line breaks and grapheme cluster boundaries without exceeding
    /// `maxUTF16Units` (falling back to scalar splitting only when a single cluster exceeds the limit).
    static func typingSegments(for text: String, maxUTF16Units: Int = maxTypedUTF16Units) -> [TypingSegment] {
        normalizedTypingSegments(for: normalizingLineBreaks(text), maxUTF16Units: maxUTF16Units)
    }

    static func normalizedTypingSegments(
        for normalized: String, maxUTF16Units: Int = maxTypedUTF16Units
    ) -> [TypingSegment] {
        let limit = max(1, maxUTF16Units)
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
        // Stamp synthetic typing so Secreteo's own session taps ignore these keystrokes.
        keyDown.setIntegerValueField(.eventSourceUserData, value: SpaceMuteSetting.syntheticEventTag)
        keyUp.setIntegerValueField(.eventSourceUserData, value: SpaceMuteSetting.syntheticEventTag)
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

    static func userKeyDownCount() -> UInt32 {
        CGEventSource.counterForEventType(.hidSystemState, eventType: .keyDown)
    }

    static func shouldPressReturn(
        requested: Bool, isTerminal: Bool, outcome: DictationDeliveryOutcome
    ) -> Bool {
        requested && !isTerminal && outcome == .verified
    }

    @MainActor
    static func insertByTyping(
        _ text: String,
        into target: Target,
        effects: Effects,
        onVerified: ((_ span: NSRange, _ output: String) -> Void)? = nil
    ) async -> DictationDeliveryOutcome {
        let normalized = normalizingLineBreaks(text)
        guard normalized.utf16.count <= maxTypedCharactersUTF16 else { return .refused(.eventUnavailable) }
        if let failure = await failureAfterModifiers(to: target, effects: effects) { return .refused(failure) }
        let prepared = target.readback?.prepare(normalized, inTerminal: target.isTerminal) { target.validate() == nil }
            ?? (text: normalized, baseline: nil)
        let output = prepared.text == normalized ? normalized : normalizingLineBreaks(prepared.text)
        let baseline = prepared.baseline
        guard output.utf16.count <= maxTypedCharactersUTF16 else { return .refused(.eventUnavailable) }
        guard !Task.isCancelled else { return .refused(.cancelled) }
        if let failure = failureBeforePosting(to: target, baseline: baseline) { return .refused(failure) }
        guard effects.isProcessLive(target.processID) else { return .refused(.eventUnavailable) }

        let segments = normalizedTypingSegments(for: output)
        guard !segments.isEmpty else { return .refused(.emptyText) }
        // Never post kVK_Return for embedded line breaks inside a terminal.
        if target.isTerminal && segments.contains(.lineBreak) { return .refused(.eventUnavailable) }
        guard !effects.physicalModifiersHeld() else { return .refused(.modifiersStillPressed) }

        let baselineKeyDowns = effects.userKeyDownCount()
        if let failure = await postSegments(
            segments, into: target, effects: effects, baselineKeyDowns: baselineKeyDowns
        ) {
            return .refused(failure)
        }

        return await finalizeVerifiedOutcome(
            output: output,
            baseline: baseline,
            into: target,
            effects: effects,
            allowsIntermediateProgress: true,
            baselineKeyDowns: baselineKeyDowns,
            onVerified: onVerified)
    }

    @MainActor
    private static func postSegments(
        _ segments: [TypingSegment],
        into target: Target,
        effects: Effects,
        baselineKeyDowns: UInt32
    ) async -> DictationDeliveryOutcome.Refusal? {
        let deadline = effects.now().advanced(by: maxTypingDuration)
        for (index, segment) in segments.enumerated() {
            if index > 0 {
                do { try await effects.pauseBetweenChunks() } catch { return .typingInterrupted }
                guard !Task.isCancelled,
                      effects.now() < deadline,
                      effects.isProcessLive(target.processID),
                      target.validate() == nil,
                      effects.userKeyDownCount() == baselineKeyDowns,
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
        allowsIntermediateProgress: Bool,
        baselineKeyDowns: UInt32? = nil,
        onVerified: ((_ span: NSRange, _ output: String) -> Void)?
    ) async -> DictationDeliveryOutcome {
        // Beyond post, no observation failure can make retry safe.
        guard let baseline, let readback = target.readback else { return .dispatched }
        guard await readback.verify(
            output, from: baseline, target: target,
            allowsIntermediateProgress: allowsIntermediateProgress
        ) else { return .dispatched }
        let outcome: DictationDeliveryOutcome = .verified
        let noUserTyping = baselineKeyDowns.map { effects.userKeyDownCount() == $0 } ?? true
        if shouldPressReturn(
            requested: target.pressReturnAfterInsert, isTerminal: target.isTerminal, outcome: outcome),
           !Task.isCancelled,
           effects.isProcessLive(target.processID),
           target.validate() == nil,
           !effects.physicalModifiersHeld(),
           noUserTyping,
           effects.postReturn(target.processID, target.route) {
            return outcome
        }
        onVerified?(NSRange(location: baseline.selection.location, length: output.utf16.count), output)
        return outcome
    }
}
