import AppKit
import DictationKit
import Foundation
import XCTest

@testable import DictationSession

@MainActor
final class TextInserterTypingTests: XCTestCase {
    private typealias Position = DictationTextReadback.Position

    // MARK: Chunks

    func testTypingChunksFillWithoutSplittingCharacters() {
        XCTAssertEqual(chunkLengths(of: String(repeating: "a", count: 45)), [20, 20, 5])
        XCTAssertEqual(chunkLengths(of: String(repeating: "😀", count: 11)), [20, 2])
        XCTAssertEqual(
            TextInserter.typingChunks(for: String(repeating: "a", count: 19) + "e\u{0301}"),
            [String(repeating: "a", count: 19), "e\u{0301}"])
        let family = "👨‍👩‍👧‍👦"
        XCTAssertEqual(TextInserter.typingChunks(for: family + family), [family, family])
    }

    func testTypingChunksSplitAnOversizedCharacterOnScalars() {
        let stacked = "e" + String(repeating: "\u{0301}", count: 30)
        XCTAssertEqual(chunkLengths(of: stacked), [20, 11])
        XCTAssertTrue(TextInserter.typingChunks(for: stacked).joined().utf16.elementsEqual(stacked.utf16))
    }

    // MARK: Delivery

    func testTypedDeliveryNeverTouchesOrWaitsForTheClipboard() async {
        let board = makeBoard()
        defer { board.releaseGlobally() }
        let clipboard = DictationClipboard()
        guard let loan = clipboard.borrow("stale", on: board) else {
            return XCTFail("Expected clipboard loan")
        }
        clipboard.restoreLater(loan, on: board, after: .seconds(5))
        defer { clipboard.restore(loan, on: board) }
        let occupiedCount = board.changeCount

        let probe = TypingProbe()
        let started = ContinuousClock.now
        let outcome = await TextInserter.insert(
            String(repeating: "x", count: 25), into: target(), pasteboard: board,
            effects: probe.effects, clipboard: clipboard)
        XCTAssertEqual(outcome, .dispatched)
        XCTAssertLessThan(started.duration(to: .now), .seconds(1), "Must not wait for clipboard restoration")
        XCTAssertEqual(board.changeCount, occupiedCount)
        XCTAssertEqual(probe.events, ["text:20", "text:5"])
    }

    func testTypedDeliveryVerifiesThroughPartialProgressThenPressesReturn() async {
        let output = String(repeating: "a", count: 25)
        let probe = TypingProbe()
        let outcome = await TextInserter.insert(
            output,
            into: target(
                readback: field([caret(0), caret(0), caret(20), caret(25)], text: output),
                pressReturn: true),
            effects: probe.effects)
        XCTAssertEqual(outcome, .verified)
        XCTAssertEqual(probe.events, ["text:20", "text:5", "return"])
    }

    func testTextWithControlKeysIsPastedInsteadOfTyped() async {
        for text in ["uno\ndos", "uno\r\ndos", "uno\rdos", "uno\u{2028}dos", "uno\tdos", "uno\u{1B}dos"] {
            for isTerminal in [false, true] {
                let board = makeBoard()
                defer { board.releaseGlobally() }
                let probe = TypingProbe()
                var pasted: String?
                probe.onPaste = { pasted = board.string(forType: .string) }
                let outcome = await TextInserter.insert(
                    text, into: target(isTerminal: isTerminal), pasteboard: board,
                    effects: probe.effects, clipboard: DictationClipboard())
                XCTAssertEqual(outcome, .dispatched)
                XCTAssertEqual(probe.events, ["paste"])
                XCTAssertEqual(pasted, text)
            }
        }
    }

    func testPastedMultilineTextStillPressesReturnOnceVerified() async {
        let board = makeBoard()
        defer { board.releaseGlobally() }
        let probe = TypingProbe()
        let outcome = await TextInserter.insert(
            "uno\ndos", into: target(readback: landed("uno\ndos"), pressReturn: true), pasteboard: board,
            effects: probe.effects, clipboard: DictationClipboard())
        XCTAssertEqual(outcome, .verified)
        XCTAssertEqual(probe.events, ["paste", "return"])
    }

    func testTextPastTheReadbackLimitIsTypedWholeAndNeverPressesReturn() async {
        let text = String(repeating: "x", count: DictationTextReadback.maximumUTF16Length + 5)
        let probe = TypingProbe()
        let outcome = await TextInserter.insert(
            text, into: target(readback: landed(text), pressReturn: true), effects: probe.effects)
        XCTAssertEqual(outcome, .dispatched)
        XCTAssertEqual(probe.events.count, 820)
        XCTAssertEqual(probe.events.last, "text:9")
        XCTAssertFalse(probe.events.contains("return"))
    }

    func testTypedDeliveryVerifiesShorterReplacementOverLongSelection() async {
        let selected = Position(selection: NSRange(location: 2, length: 10), characterCount: 15)
        let outcome = await TextInserter.insert(
            "ok",
            into: target(readback: field(
                [selected, selected, selected, caret(3, of: 6), caret(4, of: 7)], text: "ok")),
            effects: TypingProbe().effects)
        XCTAssertEqual(outcome, .verified)
    }

    func testReadbackWaitsOutPositionsReadWhileTypedTextLands() async {
        let selected = Position(selection: NSRange(location: 2, length: 10), characterCount: 15)
        let torn = [
            // Selection and count from different chunks, then a selection past the new count.
            (caret(0), [caret(0, of: 3), caret(3, of: 5), caret(5)]),
            (selected, [Position(selection: selected.selection, characterCount: 6), caret(7, of: 10)])
        ]
        for (baseline, positions) in torn {
            let typed = field(positions, text: "abcde")
            let verified = await typed.verify("abcde", from: baseline, target: target(readback: typed))
            XCTAssertTrue(verified)

            let pasted = field(positions, text: "abcde")
            let paste = TextInserter.Target(processID: 101, readback: pasted, validate: { nil })
            let pasteVerified = await pasted.verify("abcde", from: baseline, target: paste)
            XCTAssertFalse(pasteVerified)
        }
    }

    func testReadbackFailsTypedTextThatSettlesElsewhere() async {
        let readback = field([caret(3), caret(4)], text: "abcde")
        let verified = await readback.verify("abcde", from: caret(0), target: target(readback: readback))
        XCTAssertFalse(verified)
    }

    // MARK: Interruption

    func testTypingStopsAfterTheChunkThatPrecedesAnInterruption() async {
        let interruptions: [(String, @MainActor (TypingProbe) -> Void)] = [
            ("focus change", { $0.refusal = .targetChanged }),
            ("secure field", { $0.refusal = .secureField }),
            ("physical key or click", { $0.inputs += 1 }),
            ("held modifier", { $0.modifiersHeld = true }),
            ("app quit", { $0.isLive = false }),
            ("failed event", { $0.postsChunks = false }),
            ("time budget", { $0.now = $0.now.advanced(by: TextInserter.typingBudget(forChunks: 3)) })
        ]
        for (name, interrupt) in interruptions {
            let probe = TypingProbe()
            probe.onChunk = { interrupt(probe) }
            let outcome = await TextInserter.insert(
                String(repeating: "a", count: 45), into: target(probe: probe, pressReturn: true),
                effects: probe.effects)
            XCTAssertEqual(outcome, .refused(.typingInterrupted), name)
            XCTAssertEqual(probe.events, ["text:20"], name)
        }
    }

    func testClicksCountAsUserInputLikeKeys() {
        for type in [CGEventType.keyDown, .leftMouseDown, .rightMouseDown] {
            XCTAssertEqual(TextInserter.userInputCount { $0 == type ? 1 : 0 }, 1, "\(type.rawValue)")
        }
    }

    func testAHeldKeyIsReleasedBeforeUserInputIsCounted() async {
        for (method, pressReturn) in [(DictationInsertMethod.type, false), (.paste, true)] {
            let board = makeBoard()
            defer { board.releaseGlobally() }
            let probe = TypingProbe()
            probe.onKeyRelease = { probe.inputs += 3 }
            var destination = target(readback: landed("send"), pressReturn: pressReturn)
            destination.insertMethod = method
            let outcome = await TextInserter.insert(
                "send", into: destination, pasteboard: board, effects: probe.effects, clipboard: DictationClipboard())
            XCTAssertEqual(outcome, .verified)
            XCTAssertEqual(probe.keyWaits, 1)
            XCTAssertEqual(probe.events.contains("return"), pressReturn)
        }
    }

    func testWaitingForAHeldKeyIsBounded() async {
        var held = [true, true, false]
        var pauses = 0
        await TextInserter.waitForKeyRelease(isKeyHeld: { held.removeFirst() }, pause: { pauses += 1 })
        XCTAssertEqual(pauses, 2)
        pauses = 0
        await TextInserter.waitForKeyRelease(isKeyHeld: { true }, pause: { pauses += 1 })
        XCTAssertEqual(pauses, 25)
    }

    func testTypingSurvivesAnUnansweredFocusCheck() async {
        let probe = TypingProbe()
        probe.onChunk = { if probe.events.count == 2 { probe.unanswered = 1 } }
        let outcome = await TextInserter.insert(
            String(repeating: "a", count: 65), into: target(probe: probe), effects: probe.effects)
        XCTAssertEqual(outcome, .dispatched)
        XCTAssertEqual(probe.events, ["text:20", "text:20", "text:20", "text:5"])
    }

    func testTypingBudgetGrowsWithLongText() async {
        let probe = TypingProbe()
        probe.onChunk = { probe.now = probe.now.advanced(by: .milliseconds(25)) }
        let chunks = 600
        let outcome = await TextInserter.insert(
            String(repeating: "a", count: chunks * TextInserter.maxTypedUTF16Units),
            into: target(), effects: probe.effects)
        XCTAssertEqual(outcome, .dispatched)
        XCTAssertEqual(probe.events.count, chunks)
    }

    func testTypingRefusesBeforeTheFirstChunkWithTheOriginalReason() async {
        let secure = TypingProbe()
        secure.refusal = .secureField
        let secureOutcome = await TextInserter.insert(
            "hello", into: target(probe: secure), effects: secure.effects)
        XCTAssertEqual(secureOutcome, .refused(.secureField))

        let held = TypingProbe()
        held.modifiersHeld = true
        let heldOutcome = await TextInserter.insert("hello", into: target(), effects: held.effects)
        XCTAssertEqual(heldOutcome, .refused(.modifiersStillPressed))
        XCTAssertEqual(secure.events + held.events, [])
    }

    func testTypingInterruptedOffersNoReinsert() async {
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
        let partial = await TestPolling.until { harness.controller.partialText == "Hola mundo" }
        XCTAssertTrue(partial)
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: deps)
        let recovered = await TestPolling.until { harness.controller.phase == .recovery(.typingInterrupted) }
        XCTAssertTrue(recovered)
        XCTAssertFalse(harness.controller.canRetryDelivery)
        harness.controller.retryUndeliveredText()
        XCTAssertFalse(harness.controller.isRetryingDelivery)
        XCTAssertEqual(attempts, 1)
        XCTAssertTrue(harness.controller.lastText.isPartlyTyped)
        let saved = await TestPolling.until { savedRecord != nil }
        XCTAssertTrue(saved)
        XCTAssertEqual(savedRecord?.delivery, .notDelivered)
    }

    // MARK: Return

    func testEditLearningSkipsAFieldThatReturnSubmitted() async {
        for posts in [true, false] {
            let probe = TypingProbe()
            probe.postsReturn = posts
            var learned = 0
            let outcome = await TextInserter.insert(
                "send", into: target(readback: landed("send"), pressReturn: true),
                effects: probe.effects, onVerified: { _, _ in learned += 1 })
            XCTAssertEqual(outcome, .verified)
            XCTAssertEqual(probe.events, ["text:4", "return"])
            XCTAssertEqual(learned, posts ? 0 : 1)
        }
    }

    func testReturnIsSkippedWhenTheUserActsAfterVerification() async {
        let board = makeBoard()
        defer { board.releaseGlobally() }
        let actions: [(String, @MainActor (TypingProbe) -> Void)] = [
            ("focus change", { $0.refusal = .targetChanged }),
            ("physical key or click", { $0.inputs += 1 }),
            ("held modifier", { $0.modifiersHeld = true })
        ]
        for method in DictationInsertMethod.allCases {
            for (name, act) in actions {
                let probe = TypingProbe()
                // The third check after the text is read back is the last one before Return.
                var checksAfterRead: Int?
                let destination = TextInserter.Target(
                    processID: 101, readback: landed("send") { checksAfterRead = 0 },
                    validate: {
                        if let checks = checksAfterRead {
                            checksAfterRead = checks + 1
                            if checks == 2 { act(probe) }
                        }
                        return probe.refusal
                    },
                    insertMethod: method, pressReturnAfterInsert: true)
                var learned = 0
                let outcome = await TextInserter.insert(
                    "send", into: destination, pasteboard: board, effects: probe.effects,
                    clipboard: DictationClipboard(), onVerified: { _, _ in learned += 1 })
                XCTAssertEqual(outcome, .verified, "\(method) \(name)")
                XCTAssertFalse(probe.events.contains("return"), "\(method) \(name)")
                XCTAssertEqual(learned, 1, "\(method) \(name)")
            }
        }
    }

    func testPasteLastNeverPressesReturnOverAPartlyTypedText() async {
        let harness = DictationControllerHarness(text: "Hola")
        defer { harness.controller.cancel() }
        var outcome = DictationDeliveryOutcome.refused(.targetChanged)
        var withheld = 0
        var deps = harness.dependencies
        deps.captureDestination = {
            var destination = CapturedDictationDestination(name: "Chat", canRetry: true) { _ in outcome }
            destination.withholdReturn = { withheld += 1 }
            return destination
        }
        harness.controller.lastText.remember("Hola mundo")
        // Each Paste last delivers, and only one that follows a partial text holds Return back.
        for (next, expected) in [
            (DictationDeliveryOutcome.refused(.targetChanged), 0), (.refused(.typingInterrupted), 0),
            (.refused(.targetChanged), 1), (.verified, 2), (.verified, 2)
        ] {
            outcome = next
            XCTAssertTrue(harness.controller.pasteLastDictation(using: deps))
            let finished = await TestPolling.until { !harness.controller.isRetryingDelivery }
            XCTAssertTrue(finished)
            XCTAssertEqual(withheld, expected, "\(next)")
        }
    }

    func testAWithheldReturnOutlastsTheSitePolicy() {
        var destination = target()
        destination.withholdsReturn = true
        destination.apply((.type, true))
        XCTAssertFalse(destination.pressReturnAfterInsert)
    }

    // MARK: Terminals

    func testTerminalNeverReceivesReturn() async {
        let probe = TypingProbe()
        let terminal = target(readback: landed("ls -la"), isTerminal: true, pressReturn: true)
        let outcome = await TextInserter.insert("ls -la\n", into: terminal, effects: probe.effects)
        XCTAssertEqual(outcome, .dispatched)
        XCTAssertEqual(probe.events, ["text:6"])
    }

    // MARK: Helpers

    private func target(
        probe: TypingProbe? = nil, readback: DictationTextReadback? = nil,
        isTerminal: Bool = false, pressReturn: Bool = false
    ) -> TextInserter.Target {
        TextInserter.Target(
            processID: 101, readback: readback, isTerminal: isTerminal, validate: { probe?.answerFocus() },
            insertMethod: .type, pressReturnAfterInsert: pressReturn)
    }

    private func caret(_ location: Int, of count: Int? = nil) -> Position {
        Position(selection: NSRange(location: location, length: 0), characterCount: count ?? location)
    }

    /// A field that answers each position in turn and then repeats the last one.
    private func field(
        _ positions: [Position], text: String, onRead: @escaping () -> Void = {}
    ) -> DictationTextReadback {
        var polls = 0
        var readback = DictationTextReadback(
            position: {
                defer { polls += 1 }
                return positions[min(polls, positions.count - 1)]
            },
            string: { _ in
                onRead()
                return text
            })
        readback.pause = {}
        return readback
    }

    /// An empty field that shows `text` right after delivery.
    private func landed(_ text: String, onRead: @escaping () -> Void = {}) -> DictationTextReadback {
        field([caret(0), caret(0), caret(text.utf16.count)], text: text, onRead: onRead)
    }

    private func chunkLengths(of text: String) -> [Int] {
        TextInserter.typingChunks(for: text).map(\.utf16.count)
    }

    private func makeBoard() -> NSPasteboard {
        let board = NSPasteboard(name: .init("com.johnny4young.secreteo.typing-test." + UUID().uuidString))
        board.declareTypes([.string], owner: nil)
        board.setString("Original", forType: .string)
        return board
    }
}

/// Records what a delivery posted, with controllable user activity.
@MainActor
private final class TypingProbe {
    var events: [String] = []
    var refusal: DictationDeliveryOutcome.Refusal?
    /// How many focus checks the app leaves without an answer.
    var unanswered = 0
    var inputs: UInt32 = 4
    var modifiersHeld = false
    var isLive = true
    var postsChunks = true
    var postsReturn = true
    var now = ContinuousClock.now
    var onChunk: () -> Void = {}
    var onPaste: () -> Void = {}
    var onKeyRelease: () -> Void = {}
    var keyWaits = 0

    func answerFocus() -> DictationDeliveryOutcome.Refusal? {
        guard unanswered > 0 else { return refusal }
        unanswered -= 1
        return .focusUnavailable
    }

    var effects: TextInserter.Effects {
        TextInserter.Effects(
            waitForModifiers: { true },
            post: { _ in
                self.events.append("paste")
                self.onPaste()
                return true
            },
            waitForKeyRelease: {
                self.keyWaits += 1
                self.onKeyRelease()
            },
            isProcessLive: { _ in self.isLive },
            postUnicodeChunk: { chunk, _, _ in
                guard self.postsChunks else { return false }
                self.events.append("text:\(chunk.utf16.count)")
                self.onChunk()
                return true
            },
            postReturn: { _, _ in
                self.events.append("return")
                return self.postsReturn
            },
            physicalModifiersHeld: { self.modifiersHeld },
            userInputCount: { self.inputs },
            pauseBetweenChunks: {},
            now: { self.now })
    }
}
