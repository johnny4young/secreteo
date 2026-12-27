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

    func testDeliveryPolicyDisablesVerificationAndStripsTrailingNewlinesForTerminalsOnly() {
        for bundleID in DictationProfilePreset.terminalBundleIdentifiers {
            let defaultPolicy = TextInserter.deliveryPolicy(for: bundleID)
            XCTAssertFalse(defaultPolicy.verifiesInsertion, bundleID)
            XCTAssertTrue(defaultPolicy.suppressesShellLeadingJoin, bundleID)
            XCTAssertEqual(defaultPolicy.restoreDelay, TextInserter.restoreDelay, bundleID)
            XCTAssertTrue(defaultPolicy.stripsTrailingNewlines, bundleID)

            let fastPolicy = TextInserter.deliveryPolicy(
                for: bundleID, fastRestoreBundleIdentifiers: [bundleID])
            XCTAssertFalse(fastPolicy.verifiesInsertion, bundleID)
            XCTAssertTrue(fastPolicy.suppressesShellLeadingJoin, bundleID)
            XCTAssertEqual(fastPolicy.restoreDelay, TextInserter.terminalRestoreDelay, bundleID)
            XCTAssertTrue(fastPolicy.stripsTrailingNewlines, bundleID)
        }

        let nonTerminals: [String?] = [
            "com.apple.dt.Xcode",
            "com.microsoft.VSCode",
            "com.apple.Safari",
            "com.example.unknown",
            nil
        ]
        for bundleID in nonTerminals {
            let policy = TextInserter.deliveryPolicy(
                for: bundleID, fastRestoreBundleIdentifiers: bundleID.map { [$0] } ?? [])
            XCTAssertTrue(policy.verifiesInsertion)
            XCTAssertFalse(policy.suppressesShellLeadingJoin)
            XCTAssertEqual(policy.restoreDelay, TextInserter.restoreDelay)
            XCTAssertFalse(policy.stripsTrailingNewlines)
        }
    }

    func testContextOnlyReadbackSpacesConsecutiveDictationAndSkipsVerificationPolling() async {
        let cases: [(document: String, input: String, expected: String)] = [
            ("fix the bug", "and run tests", " and run tests"),
            ("KEY=", "value", "value"),
            ("cmd>", "out", "out"),
            ("$", "ls", "ls"),
            ("❯", "git status", "git status"),
            ("fix this:", "the login bug", " the login bug")
        ]
        for item in cases {
            let board = makeBoard()
            defer { board.releaseGlobally() }
            let clipboard = DictationClipboard()
            var positionCalls = 0
            var readback = DictationTextReadback(
                position: {
                    positionCalls += 1
                    // Simulates a live TUI redraw mutating scrollback length on any second poll.
                    let extra = positionCalls > 1 ? 42 : 0
                    return .init(
                        selection: NSRange(location: item.document.utf16.count, length: 0),
                        characterCount: item.document.utf16.count + extra)
                },
                string: { _ in
                    XCTFail("Context-only readback must never read verification spans")
                    return nil
                },
                pause: {
                    XCTFail("Context-only readback must never poll after posting")
                })
            readback.context = { span in
                (item.document as NSString).substring(with: span)
            }
            readback.verifiesInsertion = false
            readback.suppressesShellLeadingJoin = true

            let prepared = readback.prepare(item.input) { true }
            XCTAssertEqual(prepared.text, item.expected)
            XCTAssertNil(prepared.baseline)

            positionCalls = 0
            var pasted: String?
            let target = TextInserter.Target(
                processID: 101, readback: readback, validate: { nil },
                restoreDelay: .milliseconds(50), stripsTrailingNewlines: true)
            let outcome = await TextInserter.insert(
                item.input, into: target, pasteboard: board,
                effects: .init(waitForModifiers: { true }, post: { _ in
                    pasted = board.string(forType: .string)
                    return true
                }),
                clipboard: clipboard)
            XCTAssertEqual(outcome, .dispatched, item.document)
            XCTAssertEqual(pasted, item.expected, item.document)
            XCTAssertEqual(positionCalls, 1, "Context-only insert reads position once for spacing, never for baseline")
        }
    }

    func testTerminalDeliveryStripsTrailingNewlinesAndRefusesWhitespaceOnlyBeforeSideEffects() async {
        let cases: [(input: String, expected: String)] = [
            ("git status\n", "git status"),
            ("git status\n ", "git status"),
            ("cmd \r\n\t", "cmd "),
            ("cmd ", "cmd "),
            ("line 1\nline 2\n", "line 1\nline 2")
        ]
        for item in cases {
            let board = makeBoard()
            defer { board.releaseGlobally() }
            let clipboard = DictationClipboard()
            var pasted: String?
            let target = TextInserter.Target(
                processID: 101, validate: { nil },
                restoreDelay: .milliseconds(50), stripsTrailingNewlines: true)
            let outcome = await TextInserter.insert(
                item.input, into: target, pasteboard: board,
                effects: .init(waitForModifiers: { true }, post: { _ in
                    pasted = board.string(forType: .string)
                    return true
                }),
                clipboard: clipboard)
            XCTAssertEqual(outcome, .dispatched, item.input)
            XCTAssertEqual(pasted, item.expected, item.input)
        }

        for emptyInput in ["  \n", "\n\r\n", "   \t "] {
            let board = makeBoard()
            defer { board.releaseGlobally() }
            let clipboard = DictationClipboard()
            let initialCount = board.changeCount
            let target = TextInserter.Target(
                processID: 101, validate: {
                    XCTFail("Empty sanitized terminal text must refuse before validation")
                    return nil
                },
                stripsTrailingNewlines: true)
            let outcome = await TextInserter.insert(
                emptyInput, into: target, pasteboard: board,
                effects: .init(
                    waitForModifiers: {
                        XCTFail("Empty sanitized terminal text must refuse before waiting on modifiers")
                        return true
                    },
                    post: { _ in
                        XCTFail("Empty sanitized terminal text must never post")
                        return true
                    }),
                clipboard: clipboard)
            XCTAssertEqual(outcome, .refused(.emptyText))
            XCTAssertEqual(board.changeCount, initialCount)
            XCTAssertEqual(board.string(forType: .string), "Original café")
        }

        // Non-terminal targets preserve trailing newlines.
        let board = makeBoard()
        defer { board.releaseGlobally() }
        let clipboard = DictationClipboard()
        var nonTerminalPasted: String?
        let nonTerminal = TextInserter.Target(
            processID: 101, validate: { nil }, restoreDelay: .milliseconds(50), stripsTrailingNewlines: false)
        let nonTerminalOutcome = await TextInserter.insert(
            "git status\n", into: nonTerminal, pasteboard: board,
            effects: .init(waitForModifiers: { true }, post: { _ in
                nonTerminalPasted = board.string(forType: .string)
                return true
            }),
            clipboard: clipboard)
        XCTAssertEqual(nonTerminalOutcome, .dispatched)
        XCTAssertEqual(nonTerminalPasted, "git status\n")
    }

    func testTargetRestoreDelayIsHonoredAndNeverClobbersManualCopy() async {
        let board = makeBoard()
        defer { board.releaseGlobally() }
        let clipboard = DictationClipboard()
        let start = ContinuousClock.now
        let fastTarget = TextInserter.Target(
            processID: 107, validate: { nil }, restoreDelay: .milliseconds(50))
        let outcome = await TextInserter.insert(
            "git status", into: fastTarget, pasteboard: board,
            effects: .init(waitForModifiers: { true }, post: { _ in true }),
            clipboard: clipboard)
        XCTAssertEqual(outcome, .dispatched)
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(800))
        while board.string(forType: .string) != "Original café", ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(board.string(forType: .string), "Original café")
        XCTAssertLessThan(start.duration(to: ContinuousClock.now), .seconds(1))

        // A manual user copy during the restore window must not be overwritten.
        let secondBoard = makeBoard()
        defer { secondBoard.releaseGlobally() }
        let secondClipboard = DictationClipboard()
        let secondOutcome = await TextInserter.insert(
            "git diff", into: fastTarget, pasteboard: secondBoard,
            effects: .init(waitForModifiers: { true }, post: { _ in true }),
            clipboard: secondClipboard)
        XCTAssertEqual(secondOutcome, .dispatched)
        secondBoard.clearContents()
        secondBoard.setString("User manual copy", forType: .string)
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(secondBoard.string(forType: .string), "User manual copy")
    }

    private func makeBoard() -> NSPasteboard {
        let board = NSPasteboard(name: .init("com.johnny4young.secreteo.dictation-test." + UUID().uuidString))
        board.declareTypes([.string, .rtf], owner: nil)
        board.setString("Original café", forType: .string)
        board.setData(Data("{\\rtf1 Original}".utf8), forType: .rtf)
        return board
    }
}
