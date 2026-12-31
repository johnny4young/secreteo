import AppKit
import ApplicationServices
import DictationKit
import XCTest

@testable import DictationSession

@MainActor
final class TextInsertionTargetTests: XCTestCase {
    func testFocusedElementBridgeRejectsWrongCoreFoundationType() async {
        let root = AXUIElementCreateSystemWide()
        let accepted: AXUIElement? = TextInserter.checkedCFValue(root, as: .accessibilityElement)
        let rejected: AXUIElement? = TextInserter.checkedCFValue("not an AX element" as CFString,
                                                                 as: .accessibilityElement)
        XCTAssertNotNil(accepted)
        XCTAssertNil(rejected)
    }

    func testProcessExitAtEachAdmissionBoundaryNeverPostsOrLosesClipboard() async {
        for exitAt in 1...3 {
            let board = makeBoard()
            defer { board.releaseGlobally() }
            let originalCount = board.changeCount
            var checks = 0
            let target = TextInserter.Target(processID: 101) { nil }
            let result = await TextInserter.insert(
                "No borres — don't delete", into: target, pasteboard: board,
                effects: .init(
                    waitForModifiers: { true },
                    post: { _ in XCTFail("An exited process received a paste event"); return true },
                    isProcessLive: { _ in
                        checks += 1
                        return checks < exitAt
                    }))
            XCTAssertEqual(result, .refused(.eventUnavailable))
            XCTAssertEqual(checks, exitAt)
            if exitAt < 3 { XCTAssertEqual(board.changeCount, originalCount) }
            XCTAssertEqual(board.string(forType: .string), "Original café")
            XCTAssertEqual(board.data(forType: .rtf), Data("{\\rtf1 Original}".utf8))
        }
    }

    func testChangedDestinationAfterModifierWaitNeverTouchesClipboard() async {
        let board = makeBoard()
        defer { board.releaseGlobally() }
        let originalCount = board.changeCount
        var isOriginal = true
        let target = TextInserter.Target(processID: 101) { isOriginal ? nil : .targetChanged }
        let result = await TextInserter.insert("No borres — don’t delete", into: target, pasteboard: board,
            effects: .init(waitForModifiers: { isOriginal = false; return true }, post: { _ in
                XCTFail("Changed focus reached native dispatch"); return true
            }))
        XCTAssertEqual(result, .refused(.targetChanged))
        XCTAssertEqual(board.changeCount, originalCount)
        XCTAssertEqual(board.string(forType: .string), "Original café")
    }

    func testFinalTargetCheckRestoresOwnedRichClipboardAndNeverDispatches() async {
        for failure: DictationDeliveryOutcome.Refusal in [.targetChanged, .secureField, .focusUnavailable] {
            let board = makeBoard()
            defer { board.releaseGlobally() }
            var checks = 0
            let target = TextInserter.Target(processID: 101) {
                checks += 1
                return checks == 1 ? nil : failure
            }
            let result = await TextInserter.insert("Don't send 1.250,50 €", into: target, pasteboard: board,
                effects: .init(waitForModifiers: { true }, post: { _ in
                    XCTFail("A changed final destination reached dispatch"); return true
                }))
            XCTAssertEqual(result, .refused(failure))
            XCTAssertEqual(checks, 2)
            XCTAssertEqual(board.string(forType: .string), "Original café")
            XCTAssertEqual(board.data(forType: .rtf), Data("{\\rtf1 Original}".utf8))
        }
    }

    func testCancellationInsideEitherValidationCannotPostAnEvent() async {
        for cancelAt in [1, 2] {
            let board = makeBoard()
            defer { board.releaseGlobally() }
            let originalCount = board.changeCount
            var checks = 0
            var job: Task<DictationDeliveryOutcome, Never>?
            let target = TextInserter.Target(processID: 101) {
                checks += 1
                if checks == cancelAt { job?.cancel() }
                return nil
            }
            job = Task {
                await TextInserter.insert("Cancellation is not permission", into: target, pasteboard: board,
                    effects: .init(waitForModifiers: { true }, post: { _ in
                        XCTFail("Cancellation during AX validation reached dispatch"); return true
                    }))
            }
            let result = await job?.value
            job = nil
            XCTAssertEqual(result, .refused(.cancelled))
            XCTAssertEqual(board.string(forType: .string), "Original café")
            if cancelAt == 1 { XCTAssertEqual(board.changeCount, originalCount) }
        }
    }

    func testRefusedFinalTargetDoesNotClobberNewClipboardOwner() async {
        let board = makeBoard()
        defer { board.releaseGlobally() }
        var checks = 0
        let target = TextInserter.Target(processID: 101) {
            checks += 1
            if checks == 2 {
                board.clearContents()
                board.setString("Someone else's copy", forType: .string)
                return .targetChanged
            }
            return nil
        }
        let result = await TextInserter.insert("Do not dispatch", into: target, pasteboard: board,
            effects: .init(waitForModifiers: { true }, post: { _ in XCTFail("Unexpected paste"); return true }))
        XCTAssertEqual(result, .refused(.targetChanged))
        XCTAssertEqual(board.string(forType: .string), "Someone else's copy")
    }

    func testClipboardChangedDuringSuccessfulFinalValidationNeverDispatches() async {
        let board = makeBoard()
        defer { board.releaseGlobally() }
        var checks = 0
        let target = TextInserter.Target(processID: 101) {
            checks += 1
            if checks == 2 {
                board.clearContents()
                board.setString("An unrelated copied command", forType: .string)
            }
            return nil
        }
        let result = await TextInserter.insert("No borres nada", into: target, pasteboard: board,
            effects: .init(waitForModifiers: { true }, post: { _ in
                XCTFail("The clipboard no longer contains the dictation"); return true
            }))
        XCTAssertEqual(result, .refused(.clipboardUnavailable))
        XCTAssertEqual(board.string(forType: .string), "An unrelated copied command")
    }

    func testAcceptedDispatchUsesCapturedPIDAndActuallyRestoresClipboard() async {
        let board = makeBoard()
        defer { board.releaseGlobally() }
        var posted: [pid_t] = []
        let target = TextInserter.Target(processID: 107) { nil }
        let result = await TextInserter.insert("Café — no borres 0,5", into: target, pasteboard: board,
            effects: .init(waitForModifiers: { true }, post: { posted.append($0); return true }))
        XCTAssertEqual(result, .dispatched, "This is dispatch evidence, not an external editor acknowledgement")
        XCTAssertEqual(posted, [107])
        XCTAssertEqual(board.string(forType: .string), "Café — no borres 0,5")
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while board.string(forType: .string) != "Original café", ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(board.string(forType: .string), "Original café", "Observe restoration, not only elapsed time")
    }

    func testUnpinnedTargetKeepsTheSessionRouteInsteadOfTheProcess() async {
        let board = makeBoard()
        defer { board.releaseGlobally() }
        var sessionPosts = 0
        let target = TextInserter.Target(processID: 107, validate: { nil }, route: .session)
        let result = await TextInserter.insert("Electron — sin foco fijado", into: target, pasteboard: board,
            effects: .init(
                waitForModifiers: { true },
                post: { _ in XCTFail("An unpinned target must not switch to process routing"); return true },
                postToSession: { sessionPosts += 1; return true }))
        XCTAssertEqual(result, .dispatched, "No pinned field means no readback: dispatch, not verification")
        XCTAssertEqual(sessionPosts, 1)
    }

    func testSessionRouteRefusesWhileTheInactiveRecoveryPanelOwnsKeyboardFocus() async {
        // Clicking Reinsert keys the non-activating panel: a session Paste would land there.
        XCTAssertFalse(TextInserter.sessionStreamReachesFrontmostApplication(
            appIsActive: false, appHasKeyWindow: true))
        XCTAssertTrue(TextInserter.sessionStreamReachesFrontmostApplication(
            appIsActive: false, appHasKeyWindow: false))
        // Dictating into Secreteo itself keeps its own key window.
        XCTAssertTrue(TextInserter.sessionStreamReachesFrontmostApplication(
            appIsActive: true, appHasKeyWindow: true))
    }

    func testSessionRouteNeverOffersReinsertBecauseItsOwnClickWouldRefuseIt() async {
        let board = makeBoard()
        defer { board.releaseGlobally() }
        let destination = TextInserter.sessionDestination(for: .current, pasteboard: board)
        XCTAssertFalse(destination.canRetry)
        XCTAssertEqual(destination.name, NSRunningApplication.current.localizedName)
    }

    func testSessionRouteRefusesFocusedElementFromAnotherProcess() {
        XCTAssertTrue(TextInserter.sessionFocusedElementBelongsToApplication(focusedPID: 42, expectedPID: 42))
        XCTAssertFalse(TextInserter.sessionFocusedElementBelongsToApplication(focusedPID: 99, expectedPID: 42))
        XCTAssertFalse(TextInserter.sessionFocusedElementBelongsToApplication(focusedPID: nil, expectedPID: 42))
        XCTAssertFalse(TextInserter.sessionFocusedElementBelongsToApplication(focusedPID: 0, expectedPID: 0))
        XCTAssertFalse(TextInserter.sessionFocusedElementBelongsToApplication(focusedPID: -1, expectedPID: -1))
    }

    func testExplicitCopyWritesTheFullTextToTheChosenBoard() async {
        let board = makeBoard()
        defer { board.releaseGlobally() }
        let text = String(repeating: "Don’t remove — no borres 0,5. ", count: 100)
        XCTAssertTrue(TextInserter.copy(text, to: board))
        XCTAssertEqual(board.string(forType: .string), text)
    }

    func testTerminalRedrawNeitherRefusesDeliveryNorPollsAfterPosting() async {
        let board = makeBoard()
        defer { board.releaseGlobally() }
        var positionCalls = 0
        var readback = DictationTextReadback(
            position: {
                defer { positionCalls += 1 }
                return .init(selection: NSRange(location: 11, length: 0), characterCount: 11 + positionCalls)
            },
            string: { _ in nil })
        readback.context = { ("fix the bug" as NSString).substring(with: $0) }
        var pasted: String?
        let target = TextInserter.Target(processID: 101, readback: readback, isTerminal: true, validate: { nil })
        let outcome = await TextInserter.insert(
            "and run tests", into: target, pasteboard: board,
            effects: .init(waitForModifiers: { true }, post: { _ in
                pasted = board.string(forType: .string)
                return true
            }),
            clipboard: DictationClipboard())
        XCTAssertEqual(outcome, .dispatched)
        XCTAssertEqual(pasted, " and run tests")
        XCTAssertEqual(positionCalls, 1, "Only spacing reads the caret")
    }

    func testOnlyTerminalDeliveryDropsTrailingLineBreaks() async {
        let cases: [(input: String, isTerminal: Bool, expected: String)] = [
            ("git status\n", true, "git status"),
            ("cmd \r\n\t", true, "cmd "),
            ("cmd ", true, "cmd "),
            ("line 1\nline 2\n ", true, "line 1\nline 2"),
            ("git status\n", false, "git status\n")
        ]
        for item in cases {
            let board = makeBoard()
            defer { board.releaseGlobally() }
            var pasted: String?
            let target = TextInserter.Target(processID: 101, isTerminal: item.isTerminal, validate: { nil })
            let outcome = await TextInserter.insert(
                item.input, into: target, pasteboard: board,
                effects: .init(waitForModifiers: { true }, post: { _ in
                    pasted = board.string(forType: .string)
                    return true
                }),
                clipboard: DictationClipboard())
            XCTAssertEqual(outcome, .dispatched, item.input)
            XCTAssertEqual(pasted, item.expected, item.input)
        }
    }

    func testBlankTerminalTextIsRefusedWithoutTouchingTheClipboard() async {
        let board = makeBoard()
        defer { board.releaseGlobally() }
        let initialCount = board.changeCount
        let target = TextInserter.Target(processID: 101, isTerminal: true, validate: { nil })
        let outcome = await TextInserter.insert(
            " \n", into: target, pasteboard: board,
            effects: .init(waitForModifiers: { true }, post: { _ in
                XCTFail("Blank text must never post")
                return true
            }),
            clipboard: DictationClipboard())
        XCTAssertEqual(outcome, .refused(.emptyText))
        XCTAssertEqual(board.changeCount, initialCount)
    }

    func testPastePostsReturnOnlyAfterVerifiedNonTerminalDelivery() async {
        let text = "ship it"
        for (isTerminal, verifies, expectedReturns, expectedOutcome) in [
            (false, true, 1, DictationDeliveryOutcome.verified),
            (false, false, 0, DictationDeliveryOutcome.dispatched),
            (true, true, 0, DictationDeliveryOutcome.dispatched)
        ] {
            let board = makeBoard()
            defer { board.releaseGlobally() }
            var polls = 0
            var returns = 0
            var verifiedCalls = 0
            var readback = DictationTextReadback(
                position: {
                    defer { polls += 1 }
                    if polls < 2 || !verifies {
                        return .init(selection: NSRange(location: 0, length: 0), characterCount: 0)
                    }
                    let len = text.utf16.count
                    return .init(selection: NSRange(location: len, length: 0), characterCount: len)
                },
                string: { _ in text })
            readback.pause = {}
            let target = TextInserter.Target(
                processID: 101, readback: readback, isTerminal: isTerminal, validate: { nil },
                pressReturnAfterInsert: true)
            let outcome = await TextInserter.insert(
                text, into: target, pasteboard: board,
                effects: .init(
                    waitForModifiers: { true },
                    post: { _ in true },
                    postReturn: { _, _ in returns += 1; return true },
                    physicalModifiersHeld: { false },
                    userKeyDownCount: { 0 }),
                clipboard: DictationClipboard(),
                onVerified: { _, _ in verifiedCalls += 1 })
            XCTAssertEqual(outcome, expectedOutcome)
            XCTAssertEqual(returns, expectedReturns)
            XCTAssertEqual(verifiedCalls, 0)
        }
    }

    private func makeBoard() -> NSPasteboard {
        let board = NSPasteboard(name: .init("com.johnny4young.secreteo.dictation-test." + UUID().uuidString))
        board.declareTypes([.string, .rtf], owner: nil)
        board.setString("Original café", forType: .string)
        board.setData(Data("{\\rtf1 Original}".utf8), forType: .rtf)
        return board
    }
}
