import AppKit
import ApplicationServices
import DictationKit
import os
import XCTest

@testable import DictationSession

@MainActor
final class TextInsertionReadbackTests: XCTestCase {
    func testActualInserterVerifiesOnlyExactInsertedUTF16Span() async {
        for text in ["Don’t delete: 1.250,50 €", "No borres el cafe\u{301} 👩🏽‍💻", "\nC++ — $1\\\n"] {
            let receiver = TextReadbackHarness()
            defer { receiver.board.releaseGlobally() }
            let result = await receiver.insert(text)
            XCTAssertEqual(result, .verified)
            XCTAssertEqual(receiver.posts, 1)
            XCTAssertEqual(receiver.requestedSpans, [NSRange(location: 7, length: text.utf16.count)])
            XCTAssertEqual(receiver.document, "Before " + text + " after")
            XCTAssertEqual(receiver.board.string(forType: .string), text)
        }
    }

    func testNoAcknowledgementNeverRetriesAndCannotClaimSuccess() async {
        for mode in ["unsupported", "noop", "wrong-text", "wrong-caret", "focus-changed", "read-unavailable", "metadata-unavailable"] {
            let receiver = TextReadbackHarness()
            defer { receiver.board.releaseGlobally() }
            switch mode {
            case "unsupported": receiver.readbackAvailable = false
            case "noop": receiver.appliesPaste = false
            case "wrong-text": receiver.readOverride = { _ in "Do delete." }
            case "wrong-caret": receiver.afterPost = { receiver.selection.location = 0 }
            case "focus-changed": receiver.afterPost = { receiver.targetFailure = .targetChanged }
            case "metadata-unavailable": receiver.afterPost = { receiver.positionOverride = { nil } }
            default: receiver.readOverride = { _ in nil }
            }
            let result = await receiver.insert("No delete.")
            XCTAssertEqual(result, .dispatched, mode)
            XCTAssertEqual(receiver.posts, 1, mode)
            if ["unsupported", "noop", "wrong-caret", "focus-changed"].contains(mode) {
                XCTAssertTrue(receiver.requestedSpans.isEmpty, "Never inspect an unrelated span")
            }
        }
    }

    func testMalformedMetadataAndReadLimitNeverTruncateOrBroadenReads() async {
        let invalid: [DictationTextReadback.Position] = [
            .init(selection: NSRange(location: -1, length: 0), characterCount: 10),
            .init(selection: NSRange(location: NSNotFound, length: 0), characterCount: .max),
            .init(selection: NSRange(location: 0, length: -1), characterCount: 10),
            .init(selection: NSRange(location: 0, length: 0), characterCount: -1),
            .init(selection: NSRange(location: 10, length: 1), characterCount: 10),
            .init(selection: NSRange(location: Int.max - 1, length: 0), characterCount: .max)
        ]
        for position in invalid {
            let receiver = TextReadbackHarness()
            defer { receiver.board.releaseGlobally() }
            receiver.positionOverride = { position }
            let result = await receiver.insert("Never truncate")
            XCTAssertEqual(result, .dispatched)
            XCTAssertEqual(receiver.posts, 1)
            XCTAssertTrue(receiver.requestedSpans.isEmpty)
        }
        for length in [16_384, 16_385] {
            let receiver = TextReadbackHarness()
            defer { receiver.board.releaseGlobally() }
            let text = String(repeating: "a", count: length)
            let result = await receiver.insert(text)
            XCTAssertEqual(result, length == 16_384 ? .verified : .dispatched)
            XCTAssertEqual(receiver.board.string(forType: .string), text)
            XCTAssertEqual(receiver.requestedSpans.count, length == 16_384 ? 1 : 0)
        }
    }

    func testSelectionChangedDuringFinalValidationRefusesBeforePost() async {
        let receiver = TextReadbackHarness()
        defer { receiver.board.releaseGlobally() }
        let original = receiver.board.string(forType: .string)
        receiver.onValidate = { count in if count == 2 { receiver.selection.location += 1 } }
        let result = await receiver.insert("No borres")
        XCTAssertEqual(result, .refused(.targetChanged))
        XCTAssertEqual(receiver.posts, 0)
        XCTAssertEqual(receiver.board.string(forType: .string), original)
    }

    func testLostReadableMetadataBeforePostingRefusesInsteadOfGuessing() async {
        let receiver = TextReadbackHarness()
        defer { receiver.board.releaseGlobally() }
        var reads = 0
        receiver.positionOverride = {
            reads += 1
            return reads == 1 ? .init(selection: receiver.selection, characterCount: receiver.document.utf16.count) : nil
        }
        let result = await receiver.insert("No borres")
        XCTAssertEqual(result, .refused(.focusUnavailable))
        XCTAssertEqual(receiver.posts, 0)
        XCTAssertEqual(receiver.board.string(forType: .string), "Original clipboard")
    }

    func testMetadataInspectionCannotReadTextAfterAFieldBecomesSecure() async {
        let receiver = TextReadbackHarness()
        defer { receiver.board.releaseGlobally() }
        receiver.positionOverride = {
            if receiver.posts > 0 { receiver.targetFailure = .secureField }
            return .init(selection: receiver.selection, characterCount: receiver.document.utf16.count)
        }
        let result = await receiver.insert("Don't delete")
        XCTAssertEqual(result, .dispatched)
        XCTAssertEqual(receiver.posts, 1)
        XCTAssertTrue(receiver.requestedSpans.isEmpty,
                      "Rejection after reading private text is too late; metadata can service a security transition")
    }

    func testFinalMetadataReadCannotVerifyAfterFocusChangesInsideThatAXCall() async {
        let receiver = TextReadbackHarness()
        defer { receiver.board.releaseGlobally() }
        var reads = 0
        receiver.positionOverride = {
            reads += 1
            let snapshot = DictationTextReadback.Position(
                selection: receiver.selection, characterCount: receiver.document.utf16.count)
            if reads == 4 { receiver.targetFailure = .targetChanged }
            return snapshot
        }
        let result = await receiver.insert("No borres — don’t delete")
        XCTAssertEqual(reads, 4, "Reach the final AX metadata call, not only the policy function")
        XCTAssertEqual(result, .dispatched, "A posted event cannot become retryable or verified after focus moves")
        XCTAssertEqual(receiver.posts, 1)
        XCTAssertEqual(receiver.document, "Before No borres — don’t delete after")
    }

    func testClipboardSnapshotFollowsTheBaselineAXCallThatMayServiceANewOwner() async {
        let receiver = TextReadbackHarness()
        defer { receiver.board.releaseGlobally() }
        var reads = 0
        receiver.positionOverride = {
            reads += 1
            if reads == 1 {
                receiver.board.clearContents()
                receiver.board.setString("New clipboard owner", forType: .string)
                return .init(selection: receiver.selection, characterCount: receiver.document.utf16.count)
            }
            return nil
        }
        let result = await receiver.insert("No borres")
        XCTAssertEqual(result, .refused(.focusUnavailable))
        XCTAssertEqual(receiver.posts, 0)
        XCTAssertEqual(receiver.board.string(forType: .string), "New clipboard owner")
    }

    func testCancelledReadbackOrChangedPositionAfterReadStaysDispatched() async {
        for cancelDuringRead in [false, true] {
            let receiver = TextReadbackHarness()
            defer { receiver.board.releaseGlobally() }
            var task: Task<DictationDeliveryOutcome, Never>?
            receiver.readOverride = { _ in
                if cancelDuringRead { task?.cancel() } else { receiver.selection.location = 0 }
                return "Don't delete"
            }
            task = Task { await receiver.insert("Don't delete") }
            let result = await task?.value
            task = nil
            XCTAssertEqual(result, .dispatched)
            XCTAssertEqual(receiver.posts, 1)
            XCTAssertEqual(receiver.document, "Before Don't delete after", "Cancellation cannot undo an already posted edit")
        }
    }

    func testCanonicalEquivalenceIsNotExactLiteralDelivery() async {
        let receiver = TextReadbackHarness()
        defer { receiver.board.releaseGlobally() }
        receiver.readOverride = { _ in "café" }
        let result = await receiver.insert("cafe\u{301}")
        XCTAssertEqual(result, .dispatched)
        XCTAssertEqual(receiver.posts, 1)
    }

    func testEmptyInsertionCannotEraseExternalSelection() async {
        let receiver = TextReadbackHarness()
        defer { receiver.board.releaseGlobally() }
        let count = receiver.board.changeCount
        let result = await receiver.insert("")
        XCTAssertEqual(result, .refused(.emptyText))
        XCTAssertEqual(receiver.posts, 0)
        XCTAssertEqual(receiver.board.changeCount, count)
        XCTAssertEqual(receiver.document, "Before 📝 after")
    }

    func testCancellationInBaselineDoesNotBorrowClipboard() async {
        let receiver = TextReadbackHarness()
        defer { receiver.board.releaseGlobally() }
        let count = receiver.board.changeCount
        var task: Task<DictationDeliveryOutcome, Never>?
        receiver.positionOverride = {
            task?.cancel()
            return .init(selection: receiver.selection, characterCount: receiver.document.utf16.count)
        }
        task = Task { await receiver.insert("Don't delete") }
        let result = await task?.value
        task = nil
        XCTAssertEqual(result, .refused(.cancelled))
        XCTAssertEqual(receiver.posts, 0)
        XCTAssertEqual(receiver.board.changeCount, count)
    }

    func testLateMatchingReadIsNotVerifiedAfterItsDeadline() async {
        let receiver = TextReadbackHarness()
        defer { receiver.board.releaseGlobally() }
        receiver.readOverride = { _ in
            receiver.clock = receiver.clock.advanced(by: .seconds(1))
            return "No borres"
        }
        let result = await receiver.insert("No borres")
        XCTAssertEqual(result, .dispatched)
        XCTAssertEqual(receiver.posts, 1)
    }

    func testAXCountsRejectWrongTypesAndLossyNumericConversions() async {
        for value: AnyObject in [NSNumber(value: true), "3" as NSString, NSNumber(value: -1),
                                NSNumber(value: 1.5), NSNumber(value: Double.nan),
                                NSNumber(value: Double.infinity), NSNumber(value: Double(Int.max)), NSNumber(value: UInt64.max)] {
            XCTAssertNil(DictationTextReadback.characterCount(value), "Synthetic numeric boundary: \(value)")
        }
        for count in [0, 1, Int.max] {
            XCTAssertEqual(DictationTextReadback.characterCount(NSNumber(value: count)), count)
        }
        XCTAssertNil(TextInserter.checkedCFValue("not an AX range" as CFString, as: .accessibilityValue))
    }

    func testVerifiedDeliveryAcceleratesClipboardRestoration() async {
        let receiver = TextReadbackHarness()
        defer { receiver.board.releaseGlobally() }
        let started = ContinuousClock.now
        let result = await receiver.insert("Sí, listo.")
        XCTAssertEqual(result, .verified)
        XCTAssertEqual(receiver.board.string(forType: .string), "Sí, listo.")
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(800))
        while receiver.board.string(forType: .string) != "Original clipboard", ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        let elapsed = started.duration(to: .now)
        XCTAssertEqual(receiver.board.string(forType: .string), "Original clipboard")
        XCTAssertLessThan(
            elapsed, TextInserter.restoreDelay,
            "Verified pastes must restore well before the unverified fallback window")
    }

    func testOnlyAnotherAppsFieldIsReadOffTheMainActor() {
        let external = DictationTextReadback.accessibility(AXUIElementCreateApplication(getppid()))
        XCTAssertNotNil(external?.readPosition)
        XCTAssertNotNil(external?.readString)
        let own = DictationTextReadback.accessibility(AXUIElementCreateApplication(getpid()))
        XCTAssertNotNil(own)
        XCTAssertNil(own?.readPosition, "Accessibility runs our own views' accessors on the calling thread")
        XCTAssertNil(own?.readString)
    }

    func testABlockedReadLeavesTheMainActorFreeAndGivesUpAtItsBudget() async {
        let mainActorRan = DispatchSemaphore(value: 0)
        Task { mainActorRan.signal() }
        let answered = await DictationTextReadback.offMain(budget: .seconds(10)) {
            mainActorRan.wait(timeout: .now() + 5) == .success
        }
        XCTAssertEqual(answered, true)

        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let late = await DictationTextReadback.offMain(budget: .milliseconds(20)) {
            release.wait(timeout: .now() + 5) == .success
        }
        XCTAssertNil(late)
    }

    func testAReadStartsWhileTheCooperativePoolIsBusy() async {
        let release = DispatchSemaphore(value: 0)
        let workers = ProcessInfo.processInfo.activeProcessorCount * 2
        let block: @Sendable () -> Void = { _ = release.wait(timeout: .now() + 10) }
        for _ in 0..<workers { Task.detached(priority: .userInitiated) { block() } }
        let started = OSAllocatedUnfairLock(initialState: false)
        let read = Task {
            await DictationTextReadback.offMain(budget: .seconds(20)) { started.withLock { $0 = true } }
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !started.withLock({ $0 }), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(started.withLock { $0 }, "Waiting for a pool thread would use up the read's budget")
        for _ in 0..<workers { release.signal() }
        _ = await read.value
    }

    func testAnAbandonedReadNeverAsksTheApp() async {
        let release = DispatchSemaphore(value: 0)
        let blocking = await DictationTextReadback.offMain(budget: .milliseconds(20)) {
            release.wait(timeout: .now() + 5) == .success
        }
        XCTAssertNil(blocking)
        let asked = OSAllocatedUnfairLock(initialState: false)
        let abandoned: Bool? = await DictationTextReadback.offMain(budget: .milliseconds(20)) {
            asked.withLock { $0 = true }
            return true
        }
        XCTAssertNil(abandoned)
        release.signal()
        let next = await DictationTextReadback.offMain(budget: .seconds(5)) { true }
        XCTAssertEqual(next, true)
        XCTAssertFalse(asked.withLock { $0 }, "Its last secure-field check is stale")
    }

    func testDeliveryUsesOnlyTheOffMainReadsWhenTheFieldHasThem() async {
        let receiver = TextReadbackHarness()
        defer { receiver.board.releaseGlobally() }
        receiver.providesContext = true
        var positionReads = 0
        receiver.offMainPosition = { positionReads = $0 }
        receiver.selection = NSRange(location: 6, length: 0)
        let result = await receiver.insert("No borres")
        XCTAssertEqual(result, .verified)
        XCTAssertEqual(positionReads, 4, "Prepare, before the paste, and twice to verify")
        XCTAssertEqual(receiver.requestedSpans.count, 3, "Both sides of the caret, then the inserted span")
        XCTAssertEqual(receiver.synchronousReads, 0)
    }

    func testFieldThatTurnsSecureBetweenContextReadsIsNotReadAgain() async {
        let receiver = TextReadbackHarness()
        defer { receiver.board.releaseGlobally() }
        receiver.providesContext = true
        receiver.offMainPosition = { _ in }
        receiver.readOverride = { _ in
            receiver.targetFailure = .secureField
            return "e "
        }
        let result = await receiver.insert("No borres")
        XCTAssertEqual(result, .refused(.secureField))
        XCTAssertEqual(receiver.requestedSpans.count, 1)
        XCTAssertEqual(receiver.posts, 0)
    }

    func testUnansweredContextKeepsTheCaretCheckBeforePosting() async {
        let receiver = TextReadbackHarness()
        defer { receiver.board.releaseGlobally() }
        receiver.providesContext = true
        receiver.offMainPosition = { if $0 == 2 { receiver.selection.location += 1 } }
        receiver.readOverride = { _ in nil }
        let result = await receiver.insert("No borres")
        XCTAssertEqual(result, .refused(.targetChanged))
        XCTAssertEqual(receiver.posts, 0)
    }

    func testAnotherDeliveryWaitsWhileTheFieldIsReadBeforePosting() async {
        let first = TextReadbackHarness()
        defer { first.board.releaseGlobally() }
        let second = TextReadbackHarness(board: first.board)
        var waiting: Task<DictationDeliveryOutcome, Never>?
        first.offMainPosition = { read in
            guard read == 2 else { return }
            waiting = Task { await second.insert("Second") }
            try? await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(second.validations, 0, "The held clipboard comes before any check of the target")
        }
        let firstResult = await first.insert("First")
        let secondResult = await waiting?.value
        XCTAssertEqual(firstResult, .verified)
        XCTAssertEqual(secondResult, .verified)
        XCTAssertEqual(second.document, "Before Second after")
    }
}

/// Deterministic receiver behind the real inserter. This does not grant AX or
/// post a native event; the separate app receiver remains the native oracle.
@MainActor
final class TextReadbackHarness {
    let board: NSPasteboard
    var document = "Before 📝 after"
    var selection = NSRange(location: 7, length: 2)
    var posts = 0
    var validations = 0
    var requestedSpans: [NSRange] = []
    var readbackAvailable = true
    var appliesPaste = true
    var targetFailure: DictationDeliveryOutcome.Refusal?
    var afterPost: (() -> Void)?
    var onValidate: ((Int) -> Void)?
    var positionOverride: (() -> DictationTextReadback.Position?)?
    var readOverride: ((NSRange) -> String?)?
    /// Gives the field off-main reads; called with the number of each position read before it answers.
    var offMainPosition: ((Int) async -> Void)?
    var synchronousReads = 0
    /// Off by default so verification tests see only the inserted span.
    var providesContext = false
    var contextSpans: [NSRange] = []
    var caretCase: DictationCaretCase?
    var clock = ContinuousClock.now

    init(
        board: NSPasteboard = .init(name: .init("com.johnny4young.secreteo.dictation-test." + UUID().uuidString))
    ) {
        self.board = board
        board.setString("Original clipboard", forType: .string)
    }

    func insert(_ text: String) async -> DictationDeliveryOutcome {
        var readback = DictationTextReadback(position: { [self] in
            if let positionOverride { return positionOverride() }
            return .init(selection: selection, characterCount: document.utf16.count)
        }, string: { [self] span in
            requestedSpans.append(span)
            if let readOverride { return readOverride(span) }
            return (document as NSString).substring(with: span)
        }, now: { [self] in clock }, pause: { [self] in clock = clock.advanced(by: .milliseconds(25)) })
        if providesContext {
            readback.context = { [self] span in
                contextSpans.append(span)
                return (document as NSString).substring(with: span)
            }
            readback.caretCase = caretCase
        }
        if let offMainPosition { readback = readOffMain(readback, onPosition: offMainPosition) }
        let target = TextInserter.Target(processID: 101, readback: readbackAvailable ? readback : nil) { [self] in
            validations += 1
            onValidate?(validations)
            return targetFailure
        }
        return await TextInserter.insert(text, into: target, pasteboard: board,
            effects: .init(waitForModifiers: { true }, post: { [self] _ in
                posts += 1
                if appliesPaste {
                    // A paste applies the borrowed clipboard, which may be a spaced output.
                    let pasted = board.string(forType: .string) ?? text
                    document = (document as NSString).replacingCharacters(in: selection, with: pasted)
                    selection = NSRange(location: selection.location + pasted.utf16.count, length: 0)
                }
                afterPost?()
                return true
            }))
    }

    private func readOffMain(
        _ readback: DictationTextReadback, onPosition: @escaping (Int) async -> Void
    ) -> DictationTextReadback {
        func synchronous<Value>() -> Value? {
            synchronousReads += 1
            return nil
        }
        var reads = 0
        return DictationTextReadback(
            position: { synchronous() }, string: { _ in synchronous() }, now: readback.now, pause: readback.pause,
            context: readback.context.map { _ in { _ in synchronous() } }, caretCase: readback.caretCase,
            readPosition: {
                reads += 1
                await onPosition(reads)
                return readback.position()
            }, readString: { readback.string($0) })
    }
}
