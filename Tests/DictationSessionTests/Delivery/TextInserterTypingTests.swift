import AppKit
import DictationKit
import Foundation
import XCTest

@testable import DictationSession

@MainActor
final class TextInserterTypingTests: XCTestCase {
    func testTypingSegmentsSplitAt20UTF16UnitsWithoutSplittingSurrogates() {
        let ascii = String(repeating: "a", count: 45)
        let asciiSegments = TextInserter.typingSegments(for: ascii)
        XCTAssertEqual(asciiSegments.count, 3)
        XCTAssertEqual(asciiSegments.map(chunkLength), [20, 20, 5])

        let emojis = String(repeating: "😀", count: 11)
        let emojiSegments = TextInserter.typingSegments(for: emojis)
        XCTAssertEqual(emojiSegments.count, 2)
        XCTAssertEqual(emojiSegments.map(chunkLength), [20, 2])
        XCTAssertEqual(reconstruct(emojiSegments), emojis)
    }

    func testTypingSegmentsHandleZWJEmojiAndAccents() {
        let nfd = "e\u{0301}spañol"
        let zwj = "👩‍💻👨‍👩‍👧‍👦 café"
        for sample in [nfd, zwj, String(repeating: "👩‍💻", count: 6)] {
            let segments = TextInserter.typingSegments(for: sample)
            for segment in segments {
                if case .text(let chunk) = segment {
                    XCTAssertLessThanOrEqual(chunk.utf16.count, 20)
                }
            }
            XCTAssertEqual(reconstruct(segments), sample)
        }
    }

    func testTypingSegmentsNormalizeAndSplitLineBreaks() {
        let input = "\r\nuno\r\ndos\rtres\n\n"
        XCTAssertEqual(
            TextInserter.typingSegments(for: input),
            [.lineBreak, .text("uno"), .lineBreak, .text("dos"), .lineBreak, .text("tres"), .lineBreak, .lineBreak])
        XCTAssertEqual(TextInserter.normalizingLineBreaks("a\r\nb\rc\nd"), "a\nb\nc\nd")
    }

    func testTypingSegmentsTerminalStripsTrailingLineBreaks() {
        let single = TextInserter.removingTrailingLineBreaks("git status\n")
        XCTAssertEqual(TextInserter.typingSegments(for: single), [.text("git status")])

        let inner = TextInserter.removingTrailingLineBreaks("line 1\nline 2\n")
        XCTAssertEqual(TextInserter.typingSegments(for: inner), [.text("line 1"), .lineBreak, .text("line 2")])
    }

    func testTypedDeliveryViaInsertNeverTouchesClipboardOrWaitsForRestoration() async {
        let board = makeBoard()
        defer { board.releaseGlobally() }
        let clipboard = DictationClipboard()
        // Occupy a long restoration window; typed delivery must bypass waitForRestoration completely.
        guard let loan = clipboard.borrow("stale", on: board) else {
            return XCTFail("Expected clipboard loan")
        }
        clipboard.restoreLater(loan, on: board, after: .seconds(5))
        defer { clipboard.restore(loan, on: board) }
        let occupiedCount = board.changeCount

        var events: [String] = []
        let target = TextInserter.Target(
            processID: 101,
            validate: { nil },
            insertMethod: .type)
        let started = ContinuousClock.now
        let text = String(repeating: "x", count: 25) + "\r\n" + "y"
        let outcome = await TextInserter.insert(
            text, into: target, pasteboard: board,
            effects: .init(
                waitForModifiers: { true },
                post: { _ in XCTFail("Typed delivery must never post Command-V"); return true },
                postUnicodeChunk: { chunk, pid, route in
                    XCTAssertEqual(pid, 101)
                    XCTAssertEqual(route, .process)
                    events.append("text:\(chunk.utf16.count)")
                    return true
                },
                postReturn: { pid, route in
                    XCTAssertEqual(pid, 101)
                    XCTAssertEqual(route, .process)
                    events.append("return")
                    return true
                },
                physicalModifiersHeld: { false },
                userKeyDownCount: { 7 },
                pauseBetweenChunks: {}),
            clipboard: clipboard)
        let elapsed = started.duration(to: .now)
        XCTAssertEqual(outcome, .dispatched)
        XCTAssertLessThan(elapsed, .seconds(1), "Typed delivery must not wait for clipboard restoration")
        XCTAssertEqual(board.changeCount, occupiedCount, "Typed delivery must not touch pasteboard")
        XCTAssertEqual(events, ["text:20", "text:5", "return", "text:1"])
    }

    func testTypedDeliveryVerifiesCRLFAndMultiChunkProgress() async {
        let output = String(repeating: "a", count: 22) + "\n" + "ok"
        let expectedLen = output.utf16.count
        var polls = 0
        let positions: [DictationTextReadback.Position] = [
            // Called by prepare() and failureBeforePosting(), then intermediate verify polls and expected.
            .init(selection: NSRange(location: 0, length: 0), characterCount: 0),
            .init(selection: NSRange(location: 0, length: 0), characterCount: 0),
            .init(selection: NSRange(location: 20, length: 0), characterCount: 20),
            .init(selection: NSRange(location: 23, length: 0), characterCount: 23),
            .init(selection: NSRange(location: expectedLen, length: 0), characterCount: expectedLen),
            .init(selection: NSRange(location: expectedLen, length: 0), characterCount: expectedLen)
        ]
        var readback = DictationTextReadback(
            position: {
                defer { polls += 1 }
                return positions[min(polls, positions.count - 1)]
            },
            string: { _ in output })
        readback.pause = {}
        var returns = 0
        let target = TextInserter.Target(
            processID: 101, readback: readback, validate: { nil },
            insertMethod: .type, pressReturnAfterInsert: true)
        var events: [String] = []
        let outcome = await TextInserter.insert(
            String(repeating: "a", count: 22) + "\r\n" + "ok", into: target,
            effects: .init(
                waitForModifiers: { true },
                post: { _ in false },
                postUnicodeChunk: { chunk, _, _ in events.append("t:\(chunk.utf16.count)"); return true },
                postReturn: { _, _ in
                    events.append("ret")
                    returns += 1
                    return true
                },
                physicalModifiersHeld: { false },
                userKeyDownCount: { 1 },
                pauseBetweenChunks: {}))
        XCTAssertEqual(outcome, .verified)
        XCTAssertEqual(returns, 2, "One embedded line break plus one trailing Return after verify")
        XCTAssertEqual(events, ["t:20", "t:2", "ret", "t:2", "ret"])
    }

    func testTypedDeliveryVerifiesShorterReplacementOverLongSelection() async {
        let replacement = "ok"
        var polls = 0
        // Baseline has 10 selected chars; replacing them with 2 chars shrinks characterCount from 15 to 7.
        let positions: [DictationTextReadback.Position] = [
            .init(selection: NSRange(location: 2, length: 10), characterCount: 15),
            .init(selection: NSRange(location: 2, length: 10), characterCount: 15),
            .init(selection: NSRange(location: 2, length: 10), characterCount: 15),
            .init(selection: NSRange(location: 3, length: 0), characterCount: 6),
            .init(selection: NSRange(location: 4, length: 0), characterCount: 7),
            .init(selection: NSRange(location: 4, length: 0), characterCount: 7)
        ]
        var readback = DictationTextReadback(
            position: {
                defer { polls += 1 }
                return positions[min(polls, positions.count - 1)]
            },
            string: { _ in replacement })
        readback.pause = {}
        let target = TextInserter.Target(
            processID: 101, readback: readback, validate: { nil }, insertMethod: .type)
        let outcome = await TextInserter.insert(
            replacement, into: target,
            effects: .init(
                waitForModifiers: { true },
                post: { _ in false },
                postUnicodeChunk: { _, _, _ in true },
                postReturn: { _, _ in true },
                physicalModifiersHeld: { false },
                userKeyDownCount: { 0 },
                pauseBetweenChunks: {}))
        XCTAssertEqual(outcome, .verified)
    }

    func testTypedDeliveryRejectsBackwardsIntermediateReadback() async {
        var polls = 0
        let positions: [DictationTextReadback.Position] = [
            .init(selection: NSRange(location: 0, length: 0), characterCount: 0),
            .init(selection: NSRange(location: 3, length: 0), characterCount: 3),
            .init(selection: NSRange(location: 2, length: 0), characterCount: 2)
        ]
        var readback = DictationTextReadback(
            position: {
                defer { polls += 1 }
                return positions[min(polls, positions.count - 1)]
            },
            string: { _ in "abcde" })
        readback.pause = {}
        let target = TextInserter.Target(
            processID: 101, readback: readback, validate: { nil }, insertMethod: .type)
        let verified = await readback.verify(
            "abcde", from: positions[0], target: target, allowsIntermediateProgress: true)
        XCTAssertFalse(verified)
    }

    func testTypedDeliveryInterruptsMidStreamOnFocusChange() async {
        var validations = 0
        var chunks = 0
        var returns = 0
        let target = TextInserter.Target(
            processID: 101,
            validate: {
                validations += 1
                return validations >= 3 ? .targetChanged : nil
            },
            insertMethod: .type,
            pressReturnAfterInsert: true)
        let outcome = await TextInserter.insert(
            String(repeating: "a", count: 25), into: target,
            effects: .init(
                waitForModifiers: { true },
                post: { _ in false },
                postUnicodeChunk: { _, _, _ in chunks += 1; return true },
                postReturn: { _, _ in returns += 1; return true },
                physicalModifiersHeld: { false },
                userKeyDownCount: { 0 },
                pauseBetweenChunks: {}))
        XCTAssertEqual(outcome, .refused(.typingInterrupted))
        XCTAssertEqual(chunks, 1)
        XCTAssertEqual(returns, 0)
    }

    func testTypedDeliveryInterruptsMidStreamOnSecureField() async {
        var validations = 0
        var chunks = 0
        let target = TextInserter.Target(
            processID: 101,
            validate: {
                validations += 1
                return validations >= 3 ? .secureField : nil
            },
            insertMethod: .type)
        let outcome = await TextInserter.insert(
            String(repeating: "b", count: 25), into: target,
            effects: .init(
                waitForModifiers: { true },
                post: { _ in false },
                postUnicodeChunk: { _, _, _ in chunks += 1; return true },
                postReturn: { _, _ in true },
                physicalModifiersHeld: { false },
                userKeyDownCount: { 0 },
                pauseBetweenChunks: {}))
        XCTAssertEqual(outcome, .refused(.typingInterrupted))
        XCTAssertEqual(chunks, 1)
    }

    func testTypedDeliveryInterruptsMidStreamOnPhysicalKeyPress() async {
        var chunks = 0
        var keyDowns: UInt32 = 10
        let target = TextInserter.Target(processID: 101, validate: { nil }, insertMethod: .type)
        let outcome = await TextInserter.insert(
            String(repeating: "c", count: 25), into: target,
            effects: .init(
                waitForModifiers: { true },
                post: { _ in false },
                postUnicodeChunk: { _, _, _ in
                    chunks += 1
                    keyDowns = 11
                    return true
                },
                postReturn: { _, _ in true },
                physicalModifiersHeld: { false },
                userKeyDownCount: { keyDowns },
                pauseBetweenChunks: {}))
        XCTAssertEqual(outcome, .refused(.typingInterrupted))
        XCTAssertEqual(chunks, 1)
    }

    func testTypedDeliveryInterruptsMidStreamOnHeldModifier() async {
        var chunks = 0
        var held = false
        let target = TextInserter.Target(processID: 101, validate: { nil }, insertMethod: .type)
        let outcome = await TextInserter.insert(
            String(repeating: "d", count: 25), into: target,
            effects: .init(
                waitForModifiers: { true },
                post: { _ in false },
                postUnicodeChunk: { _, _, _ in
                    chunks += 1
                    held = true
                    return true
                },
                postReturn: { _, _ in true },
                physicalModifiersHeld: { held },
                userKeyDownCount: { 0 },
                pauseBetweenChunks: {}))
        XCTAssertEqual(outcome, .refused(.typingInterrupted))
        XCTAssertEqual(chunks, 1)
    }

    func testPreChunkZeroFailureReturnsOriginalRefusal() async {
        var chunks = 0
        let target = TextInserter.Target(processID: 101, validate: { .secureField }, insertMethod: .type)
        let outcome = await TextInserter.insert(
            "hello", into: target,
            effects: .init(
                waitForModifiers: { true },
                post: { _ in false },
                postUnicodeChunk: { _, _, _ in chunks += 1; return true },
                postReturn: { _, _ in true },
                physicalModifiersHeld: { false },
                userKeyDownCount: { 0 },
                pauseBetweenChunks: {}))
        XCTAssertEqual(outcome, .refused(.secureField))
        XCTAssertEqual(chunks, 0)
    }

    func testTypingInterruptedDisablesRetryAndBlocksProgrammaticReinsert() async {
        let harness = DictationControllerHarness(text: "Hola mundo")
        defer { harness.controller.cancel() }
        var attempts = 0
        var savedRecord: DictationRecord?
        var deps = harness.dependencies
        deps.captureDestination = {
            CapturedDictationDestination(name: "Remote", canRetry: true) { _ in
                attempts += 1
                return .refused(.typingInterrupted)
            }
        }
        deps.beginHistory = {
            { record in
                savedRecord = record
                return true
            }
        }
        harness.controller.toggle(using: deps)
        let partial = await eventually { harness.controller.partialText == "Hola mundo" }
        XCTAssertTrue(partial)
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: deps)
        let recovered = await eventually { harness.controller.phase == .recovery(.typingInterrupted) }
        XCTAssertTrue(recovered)
        XCTAssertFalse(harness.controller.canRetryDelivery)
        harness.controller.retryUndeliveredText()
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(attempts, 1, "Programmatic retry must be blocked for typingInterrupted")
        XCTAssertEqual(savedRecord?.delivery, .notDelivered)
    }

    func testReturnSentOnlyWhenRequestedNonTerminalAndVerified() {
        let outcomes: [DictationDeliveryOutcome] = [.verified, .dispatched, .refused(.targetChanged)]
        for requested in [false, true] {
            for isTerminal in [false, true] {
                for outcome in outcomes {
                    let expected = requested && !isTerminal && outcome == .verified
                    XCTAssertEqual(
                        TextInserter.shouldPressReturn(
                            requested: requested, isTerminal: isTerminal, outcome: outcome),
                        expected,
                        "requested=\(requested) isTerminal=\(isTerminal) outcome=\(outcome)")
                }
            }
        }
    }

    func testOnVerifiedSkippedWhenReturnPosts() async {
        let text = "send me"
        var polls = 0
        var returns = 0
        var verifiedCalls = 0
        var readback = DictationTextReadback(
            position: {
                defer { polls += 1 }
                return polls < 2
                    ? .init(selection: NSRange(location: 0, length: 0), characterCount: 0)
                    : .init(selection: NSRange(location: text.utf16.count, length: 0), characterCount: text.utf16.count)
            },
            string: { _ in text })
        readback.pause = {}
        let target = TextInserter.Target(
            processID: 101, readback: readback, validate: { nil },
            insertMethod: .type, pressReturnAfterInsert: true)
        let outcome = await TextInserter.insert(
            text, into: target,
            effects: .init(
                waitForModifiers: { true },
                post: { _ in false },
                postUnicodeChunk: { _, _, _ in true },
                postReturn: { _, _ in returns += 1; return true },
                physicalModifiersHeld: { false },
                userKeyDownCount: { 0 },
                pauseBetweenChunks: {}),
            onVerified: { _, _ in verifiedCalls += 1 })
        XCTAssertEqual(outcome, .verified)
        XCTAssertEqual(returns, 1)
        XCTAssertEqual(verifiedCalls, 0)
    }

    func testReturnFailureAfterVerifyStaysVerifiedAndCallsOnVerified() async {
        let text = "send me"
        var polls = 0
        var verifiedCalls = 0
        var readback = DictationTextReadback(
            position: {
                defer { polls += 1 }
                return polls < 2
                    ? .init(selection: NSRange(location: 0, length: 0), characterCount: 0)
                    : .init(selection: NSRange(location: text.utf16.count, length: 0), characterCount: text.utf16.count)
            },
            string: { _ in text })
        readback.pause = {}
        let target = TextInserter.Target(
            processID: 101, readback: readback, validate: { nil },
            insertMethod: .type, pressReturnAfterInsert: true)
        let outcome = await TextInserter.insert(
            text, into: target,
            effects: .init(
                waitForModifiers: { true },
                post: { _ in false },
                postUnicodeChunk: { _, _, _ in true },
                postReturn: { _, _ in false },
                physicalModifiersHeld: { false },
                userKeyDownCount: { 0 },
                pauseBetweenChunks: {}),
            onVerified: { _, _ in verifiedCalls += 1 })
        XCTAssertEqual(outcome, .verified)
        XCTAssertEqual(verifiedCalls, 1)
    }

    func testReturnSkippedWhenValidationFailsRightBeforeReturnAfterVerify() async {
        let text = "hi"
        var shouldFail = false
        var polls = 0
        var returns = 0
        var verifiedCalls = 0
        var readback = DictationTextReadback(
            position: {
                defer { polls += 1 }
                if polls < 2 {
                    return .init(selection: NSRange(location: 0, length: 0), characterCount: 0)
                }
                return .init(selection: NSRange(location: text.utf16.count, length: 0), characterCount: text.utf16.count)
            },
            string: { _ in
                shouldFail = true
                return text
            })
        readback.pause = {}
        var postStringChecks = 0
        let target = TextInserter.Target(
            processID: 101,
            readback: readback,
            validate: {
                if shouldFail {
                    postStringChecks += 1
                    return postStringChecks >= 3 ? .targetChanged : nil
                }
                return nil
            },
            insertMethod: .type,
            pressReturnAfterInsert: true)
        let outcome = await TextInserter.insert(
            text, into: target,
            effects: .init(
                waitForModifiers: { true },
                post: { _ in false },
                postUnicodeChunk: { _, _, _ in true },
                postReturn: { _, _ in returns += 1; return true },
                physicalModifiersHeld: { false },
                userKeyDownCount: { 0 },
                pauseBetweenChunks: {}),
            onVerified: { _, _ in verifiedCalls += 1 })
        XCTAssertEqual(outcome, .verified)
        XCTAssertEqual(returns, 0)
        XCTAssertEqual(verifiedCalls, 1)
    }

    func testTerminalTargetNeverPostsReturnEvenIfForcedTrue() async {
        var returns = 0
        let target = TextInserter.Target(
            processID: 101, isTerminal: true, validate: { nil },
            insertMethod: .type, pressReturnAfterInsert: true)
        let outcome = await TextInserter.insert(
            "ls -la\n", into: target,
            effects: .init(
                waitForModifiers: { true },
                post: { _ in false },
                postUnicodeChunk: { _, _, _ in true },
                postReturn: { _, _ in returns += 1; return true },
                physicalModifiersHeld: { false },
                userKeyDownCount: { 0 },
                pauseBetweenChunks: {}))
        XCTAssertEqual(outcome, .dispatched)
        XCTAssertEqual(returns, 0)
    }

    func testTypingSegmentsKeepCombiningMarksAndZWJEmojiIntact() {
        let combining = String(repeating: "a", count: 19) + "e\u{0301}"
        XCTAssertEqual(
            TextInserter.typingSegments(for: combining),
            [.text(String(repeating: "a", count: 19)), .text("e\u{0301}")])

        let family = "👨‍👩‍👧‍👦"
        let families = String(repeating: family, count: 3)
        XCTAssertEqual(
            TextInserter.typingSegments(for: families),
            [.text(family), .text(family), .text(family)])
    }

    func testMultilineTerminalFallsBackToPasteAndNeverPostsReturn() async {
        let board = makeBoard()
        defer { board.releaseGlobally() }
        var pastes = 0
        var pasted: String?
        let target = TextInserter.Target(
            processID: 101, isTerminal: true, validate: { nil }, insertMethod: .type)
        let outcome = await TextInserter.insert(
            "line 1\nline 2\n", into: target, pasteboard: board,
            effects: .init(
                waitForModifiers: { true },
                post: { _ in
                    pastes += 1
                    pasted = board.string(forType: .string)
                    return true
                },
                postUnicodeChunk: { _, _, _ in
                    XCTFail("Multiline terminal text must fall back to paste")
                    return true
                },
                postReturn: { _, _ in
                    XCTFail("Terminal must never receive synthetic Return")
                    return true
                },
                physicalModifiersHeld: { false },
                userKeyDownCount: { 0 },
                pauseBetweenChunks: {}),
            clipboard: DictationClipboard())
        XCTAssertEqual(outcome, .dispatched)
        XCTAssertEqual(pastes, 1)
        XCTAssertEqual(pasted, "line 1\nline 2")
    }

    func testInsertByTypingDirectlyRefusesInternalLineBreakOnTerminal() async {
        let target = TextInserter.Target(
            processID: 101, isTerminal: true, validate: { nil }, insertMethod: .type)
        let outcome = await TextInserter.insertByTyping(
            "line 1\nline 2", into: target,
            effects: .init(
                waitForModifiers: { true },
                post: { _ in false },
                postUnicodeChunk: { _, _, _ in XCTFail("Must not post chunk"); return true },
                postReturn: { _, _ in XCTFail("Must not post Return"); return true },
                physicalModifiersHeld: { false },
                userKeyDownCount: { 0 },
                pauseBetweenChunks: {}))
        XCTAssertEqual(outcome, .refused(.eventUnavailable))
    }

    func testTypedDeliveryRefusesHeldModifierBeforeChunkZero() async {
        var chunks = 0
        var held = false
        let target = TextInserter.Target(
            processID: 101,
            validate: {
                held = true
                return nil
            },
            insertMethod: .type)
        let outcome = await TextInserter.insert(
            "hello", into: target,
            effects: .init(
                waitForModifiers: { true },
                post: { _ in false },
                postUnicodeChunk: { _, _, _ in chunks += 1; return true },
                postReturn: { _, _ in true },
                physicalModifiersHeld: { held },
                userKeyDownCount: { 0 },
                pauseBetweenChunks: {}))
        XCTAssertEqual(outcome, .refused(.modifiersStillPressed))
        XCTAssertEqual(chunks, 0)
    }

    func testTrailingReturnSkippedOnHeldModifierOrUserKeyDownAfterVerify() async {
        let text = "send me"
        for (triggerModifier, triggerKeyDown) in [(true, false), (false, true)] {
            var polls = 0
            var held = false
            var keyDowns: UInt32 = 4
            var returns = 0
            var verifiedCalls = 0
            var readback = DictationTextReadback(
                position: {
                    defer { polls += 1 }
                    if polls < 2 {
                        return .init(selection: NSRange(location: 0, length: 0), characterCount: 0)
                    }
                    return .init(
                        selection: NSRange(location: text.utf16.count, length: 0),
                        characterCount: text.utf16.count)
                },
                string: { _ in
                    if triggerModifier { held = true }
                    if triggerKeyDown { keyDowns = 5 }
                    return text
                })
            readback.pause = {}
            let target = TextInserter.Target(
                processID: 101, readback: readback, validate: { nil },
                insertMethod: .type, pressReturnAfterInsert: true)
            let outcome = await TextInserter.insert(
                text, into: target,
                effects: .init(
                    waitForModifiers: { true },
                    post: { _ in false },
                    postUnicodeChunk: { _, _, _ in true },
                    postReturn: { _, _ in returns += 1; return true },
                    physicalModifiersHeld: { held },
                    userKeyDownCount: { keyDowns },
                    pauseBetweenChunks: {}),
                onVerified: { _, _ in verifiedCalls += 1 })
            XCTAssertEqual(outcome, .verified)
            XCTAssertEqual(returns, 0)
            XCTAssertEqual(verifiedCalls, 1)
        }
    }

    func testPasteSkipsTrailingReturnOnUserKeyDownAfterVerify() async {
        let text = "paste me"
        let board = makeBoard()
        defer { board.releaseGlobally() }
        var polls = 0
        var keyDowns: UInt32 = 10
        var returns = 0
        var verifiedCalls = 0
        var readback = DictationTextReadback(
            position: {
                defer { polls += 1 }
                if polls < 2 {
                    return .init(selection: NSRange(location: 0, length: 0), characterCount: 0)
                }
                return .init(
                    selection: NSRange(location: text.utf16.count, length: 0),
                    characterCount: text.utf16.count)
            },
            string: { _ in
                keyDowns = 11
                return text
            })
        readback.pause = {}
        let target = TextInserter.Target(
            processID: 101, readback: readback, validate: { nil },
            pressReturnAfterInsert: true)
        let outcome = await TextInserter.insert(
            text, into: target, pasteboard: board,
            effects: .init(
                waitForModifiers: { true },
                post: { _ in true },
                postReturn: { _, _ in returns += 1; return true },
                physicalModifiersHeld: { false },
                userKeyDownCount: { keyDowns }),
            clipboard: DictationClipboard(),
            onVerified: { _, _ in verifiedCalls += 1 })
        XCTAssertEqual(outcome, .verified)
        XCTAssertEqual(returns, 0)
        XCTAssertEqual(verifiedCalls, 1)
    }

    func testTypedDeliveryRefusesOverMaxLengthAndInterruptsOnDurationBudget() async {
        let tooLong = String(repeating: "x", count: TextInserter.maxTypedCharactersUTF16 + 1)
        let target = TextInserter.Target(processID: 101, validate: { nil }, insertMethod: .type)
        let refused = await TextInserter.insert(
            tooLong, into: target,
            effects: .init(
                waitForModifiers: { true },
                post: { _ in false },
                postUnicodeChunk: { _, _, _ in XCTFail("Must refuse before chunk 0"); return true },
                postReturn: { _, _ in true },
                physicalModifiersHeld: { false },
                userKeyDownCount: { 0 },
                pauseBetweenChunks: {}))
        XCTAssertEqual(refused, .refused(.eventUnavailable))

        let start = ContinuousClock.now
        var clock = start
        var chunks = 0
        let interrupted = await TextInserter.insert(
            String(repeating: "y", count: 45), into: target,
            effects: .init(
                waitForModifiers: { true },
                post: { _ in false },
                postUnicodeChunk: { _, _, _ in
                    chunks += 1
                    clock = start.advanced(by: TextInserter.maxTypingDuration)
                    return true
                },
                postReturn: { _, _ in true },
                physicalModifiersHeld: { false },
                userKeyDownCount: { 0 },
                pauseBetweenChunks: {},
                now: { clock }))
        XCTAssertEqual(interrupted, .refused(.typingInterrupted))
        XCTAssertEqual(chunks, 1)
    }

    func testReadbackRejectsRegressionBackToBaselineAfterForwardProgress() async {
        let baseline = DictationTextReadback.Position(selection: NSRange(location: 0, length: 0), characterCount: 0)
        let positions: [DictationTextReadback.Position] = [
            .init(selection: NSRange(location: 3, length: 0), characterCount: 3),
            baseline,
            .init(selection: NSRange(location: 5, length: 0), characterCount: 5)
        ]
        var polls = 0
        var readback = DictationTextReadback(
            position: {
                defer { polls += 1 }
                return positions[min(polls, positions.count - 1)]
            },
            string: { _ in "abcde" })
        readback.pause = {}
        let target = TextInserter.Target(processID: 101, readback: readback, validate: { nil }, insertMethod: .type)
        let verified = await readback.verify("abcde", from: baseline, target: target, allowsIntermediateProgress: true)
        XCTAssertFalse(verified)
        XCTAssertEqual(polls, 2)
    }

    func testTrailingReturnSkippedOnUserKeyDownDuringFinalValidate() async {
        let text = "hi"
        var shouldBump = false
        var postStringChecks = 0
        var polls = 0
        var keyDowns: UInt32 = 4
        var returns = 0
        var verifiedCalls = 0
        var readback = DictationTextReadback(
            position: {
                defer { polls += 1 }
                if polls < 2 {
                    return .init(selection: NSRange(location: 0, length: 0), characterCount: 0)
                }
                return .init(
                    selection: NSRange(location: text.utf16.count, length: 0),
                    characterCount: text.utf16.count)
            },
            string: { _ in
                shouldBump = true
                return text
            })
        readback.pause = {}
        let target = TextInserter.Target(
            processID: 101,
            readback: readback,
            validate: {
                if shouldBump {
                    postStringChecks += 1
                    // Third post-string validate() is the final check inside finalizeVerifiedOutcome before Return.
                    if postStringChecks == 3 { keyDowns = 5 }
                }
                return nil
            },
            insertMethod: .type,
            pressReturnAfterInsert: true)
        let outcome = await TextInserter.insert(
            text, into: target,
            effects: .init(
                waitForModifiers: { true },
                post: { _ in false },
                postUnicodeChunk: { _, _, _ in true },
                postReturn: { _, _ in returns += 1; return true },
                physicalModifiersHeld: { false },
                userKeyDownCount: { keyDowns },
                pauseBetweenChunks: {}),
            onVerified: { _, _ in verifiedCalls += 1 })
        XCTAssertEqual(outcome, .verified)
        XCTAssertEqual(returns, 0)
        XCTAssertEqual(verifiedCalls, 1)
    }

    private func chunkLength(_ segment: TextInserter.TypingSegment) -> Int {
        switch segment {
        case .text(let chunk): chunk.utf16.count
        case .lineBreak: -1
        }
    }

    private func reconstruct(_ segments: [TextInserter.TypingSegment]) -> String {
        segments.map { segment in
            switch segment {
            case .text(let chunk): chunk
            case .lineBreak: "\n"
            }
        }.joined()
    }

    private func makeBoard() -> NSPasteboard {
        let board = NSPasteboard(name: .init("com.johnny4young.secreteo.typing-test." + UUID().uuidString))
        board.declareTypes([.string], owner: nil)
        board.setString("Original", forType: .string)
        return board
    }

    private func eventually(_ predicate: @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while !predicate(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        return predicate()
    }
}
