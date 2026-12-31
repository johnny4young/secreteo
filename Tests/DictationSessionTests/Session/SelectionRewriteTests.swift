import AppKit
import Carbon.HIToolbox
import Foundation
import DictationKit
import Testing

@testable import DictationSession

@Suite(.serialized, .timeLimit(.minutes(1)))
@MainActor
struct SelectionRewriteControllerTests {
    private final class Recorder {
        var insertions: [String] = []
        var recipes: [String?] = []
        var copies: [String] = []
        var keys: [UInt32: () -> Void] = [:]
        var changed = false
    }

    private final class Registration: GlobalHotkeyRegistration {
        let onUnregister: () -> Void
        init(onUnregister: @escaping () -> Void) { self.onUnregister = onUnregister }
        func unregister() { onUnregister() }
    }

    private func dependencies(
        _ recorder: Recorder,
        capture: Result<String, SelectionRewriteFailure> = .success("so we ship it tomorrow"),
        requiresWholeLineConfirmation: Bool = false,
        polish: @escaping (String, String?) async -> DictationPolishOutcome
    ) -> SelectionRewriteController.Dependencies {
        SelectionRewriteController.Dependencies(
            admission: DictationAdmission.open,
            capture: {
                capture.map { text in
                    CapturedSelection(
                        text: text, applicationName: "Receiver",
                        revalidate: { recorder.changed ? .selectionChanged : nil },
                        destination: CapturedDictationDestination(name: "Receiver", canRetry: false) { text in
                            recorder.insertions.append(text)
                            return .verified
                        },
                        requiresWholeLineConfirmation: requiresWholeLineConfirmation)
                }
            },
            polish: { text, _, recipe in
                recorder.recipes.append(recipe)
                return await polish(text, recipe)
            },
            recipes: { DictationRecipe.builtIns },
            protectedTerms: { [] },
            copyText: { recorder.copies.append($0); return true },
            registerKey: { keyCode, onPress in
                recorder.keys[keyCode] = onPress
                return Registration { recorder.keys[keyCode] = nil }
            },
            wait: { _ in try await Task.sleep(for: .seconds(3_600)) })
    }

    private func eventually(_ condition: @MainActor () -> Bool) async throws {
        _ = await TestPolling.until(condition)
        try #require(condition())
    }

    @Test
    func nothingIsReplacedBeforeThePreviewIsAccepted() async throws {
        let recorder = Recorder()
        let controller = SelectionRewriteController(presentsPanel: false)
        defer { controller.cancel() }
        controller.start(using: dependencies(recorder) { _, _ in .polished("So we ship it tomorrow.") })
        try await eventually { controller.phase == .choosing }
        #expect(controller.original == "so we ship it tomorrow")
        #expect(recorder.keys[UInt32(kVK_Return)] == nil)
        controller.choose(nil)
        try await eventually { controller.phase == .preview("So we ship it tomorrow.") }
        #expect(recorder.insertions.isEmpty)
        #expect(recorder.recipes == [nil])
        let enter = try #require(recorder.keys[UInt32(kVK_Return)])
        enter()
        try await eventually { controller.phase == .replaced }
        #expect(recorder.insertions == ["So we ship it tomorrow."])
        #expect(recorder.keys.isEmpty)
    }

    @Test
    func aRewriteStartsNoListInATerminal() async throws {
        for (app, allowed) in [("com.apple.Terminal", false), ("com.apple.Notes", true)] {
            var mayStartList: [Bool] = []
            var routed = dependencies(Recorder()) { text, _ in
                mayStartList.append(PolishDictation.mayStartList)
                return .polished(text)
            }
            routed.capture = {
                .success(CapturedSelection(
                    text: "first, git pull, second, make test", applicationName: app, revalidate: { nil },
                    destination: CapturedDictationDestination(name: app, bundleIdentifier: app, canRetry: false) { _ in
                        .verified
                    }))
            }
            let controller = SelectionRewriteController(presentsPanel: false)
            defer { controller.cancel() }
            controller.start(using: routed)
            try await eventually { controller.phase == .choosing }
            controller.choose(nil)
            try await eventually { !mayStartList.isEmpty }
            #expect(mayStartList == [allowed])
        }
    }

    @Test
    func aRecipeReachesTheEngineAndAKeptRewriteKeepsTheChoicesOpen() async throws {
        let recorder = Recorder()
        let controller = SelectionRewriteController(presentsPanel: false)
        defer { controller.cancel() }
        controller.start(using: dependencies(recorder) { _, _ in .kept(.changedMeaning(.negation)) })
        try await eventually { controller.phase == .choosing }
        let formal = try #require(DictationRecipe.builtIns.first)
        controller.choose(formal)
        try await eventually { controller.phase == .choosing && controller.notice != nil }
        #expect(recorder.recipes == [formal.instruction])
        #expect(controller.chosenRecipeID == formal.id)
        #expect(recorder.insertions.isEmpty)
    }

    @Test
    func aChangedSelectionIsNeverReplacedButTheRewriteCanBeCopied() async throws {
        let recorder = Recorder()
        let controller = SelectionRewriteController(presentsPanel: false)
        defer { controller.cancel() }
        controller.start(using: dependencies(recorder) { _, _ in .polished("So we ship it tomorrow.") })
        try await eventually { controller.phase == .choosing }
        controller.choose(nil)
        try await eventually { controller.result != nil }
        recorder.changed = true
        controller.replace()
        try await eventually {
            controller.phase == .failed(SelectionRewriteController.message(for: .selectionChanged))
        }
        #expect(recorder.insertions.isEmpty)
        controller.copyResult()
        #expect(recorder.copies == ["So we ship it tomorrow."])
        #expect(controller.copied)
    }

    @Test
    func aNewPreviewIsNotTheOneAlreadyCopied() async throws {
        let recorder = Recorder()
        let controller = SelectionRewriteController(presentsPanel: false)
        defer { controller.cancel() }
        controller.start(using: dependencies(recorder) { _, recipe in
            .polished(recipe == nil ? "So we ship it tomorrow." : "We ship it tomorrow.")
        })
        try await eventually { controller.phase == .choosing }
        controller.choose(nil)
        try await eventually { controller.phase == .preview("So we ship it tomorrow.") }
        controller.copyResult()
        #expect(controller.copied)
        controller.chooseAgain()
        controller.choose(DictationRecipe.builtIns[0])
        try await eventually { controller.phase == .preview("We ship it tomorrow.") }
        #expect(!controller.copied, "the clipboard still holds the first rewrite")
        #expect(recorder.copies == ["So we ship it tomorrow."])
    }

    @Test
    func aFailedCaptureExplainsWhy() async throws {
        let recorder = Recorder()
        let controller = SelectionRewriteController(presentsPanel: false)
        defer { controller.cancel() }
        controller.start(using: dependencies(recorder, capture: .failure(.secureField)) { _, _ in .polished("") })
        try await eventually { controller.phase == .failed(SelectionRewriteController.message(for: .secureField)) }
        #expect(recorder.recipes.isEmpty)
    }

    @Test
    func escapeAbandonsALateRewrite() async throws {
        let recorder = Recorder()
        let controller = SelectionRewriteController(presentsPanel: false)
        defer { controller.cancel() }
        controller.start(using: dependencies(recorder) { _, _ in
            try? await Task.sleep(for: .milliseconds(200))
            return .polished("Late.")
        })
        try await eventually { controller.phase == .choosing }
        controller.choose(nil)
        let escape = try #require(recorder.keys[UInt32(kVK_Escape)])
        escape()
        try await eventually { controller.phase == .idle }
        try await Task.sleep(for: .milliseconds(300))
        #expect(controller.phase == .idle)
        #expect(controller.result == nil)
        #expect(recorder.insertions.isEmpty)
    }

    @Test
    func aDoubtfulWholeLineIsConfirmedFirstAndOnlyCopied() async throws {
        let recorder = Recorder()
        let controller = SelectionRewriteController(presentsPanel: false)
        defer { controller.cancel() }
        controller.start(using: dependencies(recorder, requiresWholeLineConfirmation: true) { _, _ in
            .polished("So we ship it tomorrow.")
        })
        try await eventually { controller.phase == .confirmWholeLine }
        controller.choose(nil)
        #expect(controller.phase == .confirmWholeLine)

        let confirm = try #require(recorder.keys[UInt32(kVK_Return)])
        confirm()
        try await eventually { controller.phase == .choosing }
        #expect(recorder.keys[UInt32(kVK_Return)] == nil)
        controller.choose(nil)
        try await eventually { controller.phase == .preview("So we ship it tomorrow.") }

        controller.replace()
        #expect(controller.phase == .preview("So we ship it tomorrow."))
        let copy = try #require(recorder.keys[UInt32(kVK_Return)])
        copy()
        try await eventually { controller.copied }
        #expect(recorder.copies == ["So we ship it tomorrow."])
        #expect(recorder.keys[UInt32(kVK_Return)] == nil, "the editor gets Return back once it is copied")
        #expect(recorder.keys[UInt32(kVK_Escape)] != nil)
        #expect(recorder.insertions.isEmpty)
    }

    @Test
    func aCardThatGaveUpItsGlobalKeysNeverTakesThemBack() async throws {
        let recorder = Recorder()
        let controller = SelectionRewriteController(presentsPanel: false)
        defer { controller.cancel() }
        let dependencies = dependencies(recorder, requiresWholeLineConfirmation: true) { _, _ in
            .polished("So we ship it tomorrow.")
        }
        controller.start(using: dependencies)
        try await eventually { controller.phase == .confirmWholeLine }

        controller.releaseGlobalKeys()
        controller.confirmWholeLine()
        #expect(controller.phase == .choosing)
        #expect(recorder.keys.isEmpty)
        controller.choose(nil)
        try await eventually { controller.phase == .preview("So we ship it tomorrow.") }
        #expect(recorder.keys.isEmpty)

        controller.start(using: dependencies)
        try await eventually { controller.phase == .confirmWholeLine }
        #expect(recorder.keys.count == 2)
    }

    @Test
    func aLanguageViolationInRewriteNamesTheLanguage() {
        #expect(
            SelectionRewriteController.message(for: .changedMeaning(.language))
                == "The rewrite changed the language, so it is not offered.")
        #expect(
            SelectionRewriteController.message(for: .changedMeaning(.numbers))
                == "The rewrite changed a fact, name or number, so it is not offered. Try another recipe.")
    }
}

@MainActor
struct SelectionCopyClipboardTests {
    private func board() -> NSPasteboard {
        let board = NSPasteboard(name: .init("com.johnny4young.secreteo.rewrite-test." + UUID().uuidString))
        board.clearContents()
        board.setString("The user's clipboard", forType: .string)
        return board
    }

    @Test
    func aCopiedSelectionIsReadAndTheClipboardRestored() async {
        let board = board()
        defer { board.releaseGlobally() }
        let copied = await DictationClipboard.shared.copySelection(on: board) {
            board.clearContents()
            return board.setString("the selected words", forType: .string)
        }
        #expect(copied == CopiedSelection(text: "the selected words"))
        #expect(board.string(forType: .string) == "The user's clipboard")
    }

    @Test
    func theCopyIsAllowedOnlyAfterTheLastPasteIsRestored() async throws {
        let board = board()
        defer { board.releaseGlobally() }
        let clipboard = DictationClipboard()
        let loan = try #require(clipboard.borrow("the last dictation", on: board))
        clipboard.restoreLater(loan, on: board, after: .milliseconds(50))
        var boardWhenAsked: String?
        var posted = false
        _ = await clipboard.copySelection(on: board, mayCopy: {
            boardWhenAsked = board.string(forType: .string)
            return false
        }, post: {
            posted = true
            return true
        })
        #expect(boardWhenAsked == "The user's clipboard")
        #expect(!posted)
    }

    private final class PromisedText: NSObject, NSPasteboardItemDataProvider {
        /// Written and read on the main thread only, where the board asks for its data.
        nonisolated(unsafe) var wasRead = false
        nonisolated(unsafe) var whenRead: () -> Void = {}

        func pasteboard(
            _ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType
        ) {
            wasRead = true
            item.setString("promised", forType: type)
            whenRead()
        }
    }

    @Test
    func theCopyIsAskedForOnlyAfterTheClipboardIsRead() async {
        let board = board()
        defer { board.releaseGlobally() }
        let provider = PromisedText()
        let item = NSPasteboardItem()
        item.setDataProvider(provider, forTypes: [.string])
        board.clearContents()
        board.writeObjects([item])
        var readWhenAsked: Bool?
        _ = await DictationClipboard.shared.copySelection(on: board, mayCopy: {
            readWhenAsked = provider.wasRead
            return false
        }, post: { true })
        #expect(readWhenAsked == true)
    }

    @Test
    func aCopyPublishedWhileAskingIsKeptAndTheCopyStartsOver() async {
        let board = board()
        defer { board.releaseGlobally() }
        var asked = 0
        let copied = await DictationClipboard.shared.copySelection(on: board, mayCopy: {
            asked += 1
            if asked == 1 {
                board.clearContents()
                board.setString("a newer copy", forType: .string)
            }
            return true
        }, post: {
            board.clearContents()
            return board.setString("the selected words", forType: .string)
        })
        #expect(copied == CopiedSelection(text: "the selected words"))
        #expect(asked == 2)
        #expect(board.string(forType: .string) == "a newer copy")
    }

    @Test
    func aCopyPublishedWhileTheClipboardIsSavedStartsOver() async {
        let board = board()
        defer { board.releaseGlobally() }
        let provider = PromisedText()
        provider.whenRead = {
            board.clearContents()
            board.setString("a newer copy", forType: .string)
        }
        let item = NSPasteboardItem()
        item.setDataProvider(provider, forTypes: [.string])
        board.clearContents()
        board.writeObjects([item])
        let copied = await DictationClipboard.shared.copySelection(on: board) {
            board.clearContents()
            return board.setString("the selected words", forType: .string)
        }
        #expect(provider.wasRead)
        #expect(copied == CopiedSelection(text: "the selected words"))
        #expect(board.string(forType: .string) == "a newer copy")
    }

    @Test
    func theRunLoopTurnsBetweenSavingTheClipboardAndAsking() async {
        let board = board()
        defer { board.releaseGlobally() }
        var turned = false
        var turnedAfterAsking = false
        var seenWhenAsked: Bool?
        var seenWhenPosted: Bool?
        let provider = PromisedText()
        provider.whenRead = { Task { @MainActor in turned = true } }
        let item = NSPasteboardItem()
        item.setDataProvider(provider, forTypes: [.string])
        board.clearContents()
        board.writeObjects([item])
        _ = await DictationClipboard.shared.copySelection(on: board, timeout: .milliseconds(20), mayCopy: {
            seenWhenAsked = turned
            Task { @MainActor in turnedAfterAsking = true }
            return true
        }, post: {
            seenWhenPosted = turnedAfterAsking
            return true
        })
        #expect(seenWhenAsked == true)
        #expect(seenWhenPosted == false)
    }

    @Test
    func theRunLoopTurnsBetweenReadingTheFieldAndAsking() async {
        let board = board()
        defer { board.releaseGlobally() }
        var switched = false
        var seenWhenAsked: Bool?
        _ = await DictationClipboard.shared.copySelection(on: board, readField: {
            Task { @MainActor in switched = true }
        }, mayCopy: {
            seenWhenAsked = switched
            return false
        }, post: { true })
        #expect(seenWhenAsked == true)
    }

    @Test
    func nobodyTakesTheBoardWhileTheCopyLetsTheRunLoopTurn() async {
        let board = board()
        defer { board.releaseGlobally() }
        let clipboard = DictationClipboard()
        var posted = false
        var borrowed: DictationClipboard.Loan?
        var waiter: Task<Bool, Never>?
        _ = await clipboard.copySelection(on: board, timeout: .milliseconds(20), readField: {
            Task { @MainActor in
                borrowed = clipboard.borrow("A dictation", on: board)
                waiter = Task { @MainActor in
                    _ = await clipboard.waitForRestoration(on: board)
                    return posted
                }
            }
        }, post: {
            posted = true
            return true
        })
        #expect(borrowed == nil)
        #expect(await waiter?.value == true)
    }

    @Test
    func aCopyCancelledWhileTheRunLoopTurnsIsNeverSent() async {
        let board = board()
        defer { board.releaseGlobally() }
        var copy: Task<CopiedSelection?, Never>?
        var posted = false
        let provider = PromisedText()
        provider.whenRead = { MainActor.assumeIsolated { copy?.cancel() } }
        let item = NSPasteboardItem()
        item.setDataProvider(provider, forTypes: [.string])
        board.clearContents()
        board.writeObjects([item])
        copy = Task { @MainActor in
            await DictationClipboard.shared.copySelection(on: board) {
                posted = true
                return true
            }
        }
        _ = await copy?.value
        #expect(provider.wasRead)
        #expect(!posted)
    }

    @Test
    func aClipboardThatChangesEveryTimeIsReportedAndLeftAlone() async {
        let board = board()
        defer { board.releaseGlobally() }
        var asked = 0
        var blocked: DictationClipboard.CopyBlock?
        var posted = false
        let copied = await DictationClipboard.shared.copySelection(on: board, mayCopy: {
            asked += 1
            board.clearContents()
            return board.setString("copy \(asked)", forType: .string)
        }, blocked: {
            blocked = $0
        }, post: {
            posted = true
            return true
        })
        #expect(copied == nil)
        #expect(blocked == .keptChanging)
        #expect(!posted)
        #expect(asked == 3)
        #expect(board.string(forType: .string) == "copy 3")
    }

    @Test
    func aClipboardThatCannotBeSavedIsReportedAndLeftAlone() async {
        let board = board()
        defer { board.releaseGlobally() }
        let provider = SilentProvider()
        let item = NSPasteboardItem()
        item.setDataProvider(provider, forTypes: [.rtf])
        board.clearContents()
        board.writeObjects([item])
        let generation = board.changeCount
        var blocked: DictationClipboard.CopyBlock?
        var posted = false
        _ = await DictationClipboard.shared.copySelection(on: board, blocked: { blocked = $0 }, post: {
            posted = true
            return true
        })
        #expect(blocked == .unsaved)
        #expect(!posted)
        #expect(board.changeCount == generation)
    }

    /// Promises a type and never provides it.
    private final class SilentProvider: NSObject, NSPasteboardItemDataProvider {
        func pasteboard(
            _ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType
        ) {}
    }

    @Test
    func anEditorThatCopiesNothingLeavesTheClipboardAlone() async {
        let board = board()
        defer { board.releaseGlobally() }
        let before = board.changeCount
        let copied = await DictationClipboard.shared.copySelection(on: board, timeout: .milliseconds(60)) { true }
        #expect(copied == nil)
        #expect(board.changeCount == before)
        #expect(board.string(forType: .string) == "The user's clipboard")
    }

    @Test(arguments: [true, false, nil], [true, false])
    func theEditorSaysWhatWasSelected(marker: Bool?, severalCursors: Bool) async throws {
        let board = board()
        defer { board.releaseGlobally() }
        // Copied text that quotes the field is escaped inside the JSON.
        let quoted = #""mode":"\"isFromEmptySelection\":true,\"multicursorText\":[""#
        let field = marker.map { #","isFromEmptySelection":\#($0)"# } ?? ""
        let cursors = #""multicursorText":"# + (severalCursors ? #"["a\n","b\n"]"# : "null")
        let metadata = "vscode-editor-data" + #"{"version":1\#(field),\#(cursors),\#(quoted)}"#
        let blob = try Data([0, 0, 0, 0]) + #require(metadata.data(using: .utf16LittleEndian))

        let copied = await DictationClipboard.shared.copySelection(on: board) {
            board.clearContents()
            return board.setString("let x = 1\n", forType: .string)
                && board.setData(blob, forType: CopiedSelection.webCustomDataType)
        }

        #expect(copied == CopiedSelection(
            text: "let x = 1\n", isFromEmptySelection: marker, hasSeveralCursors: severalCursors))
        #expect(board.string(forType: .string) == "The user's clipboard")
    }
}

@MainActor
struct SelectionCaptureClipboardTests {
    /// What the frontmost app would answer; the first copy is the capture, the next one the check.
    @MainActor
    private final class Editor {
        var copies: [CopiedSelection?]
        var isFocused = true
        var isSecure = false
        var isLive = true
        var duringWait: () -> Void = {}
        var duringCopyWait: () -> Void = {}
        /// Runs as the last run loop turn before a copy.
        var duringTurn: () -> Void = {}
        /// Runs while the field's security is read for a copy.
        var duringSecurityRead: () -> Void = {}
        private var isCopying = false
        var clipboardBlocks: DictationClipboard.CopyBlock?
        /// Answers given before the ones `isFocused` and `isSecure` describe.
        var focusReadings: [TextInserter.FocusReading] = []
        var securityReadings: [TextInserter.FocusedFieldSecurity] = []
        var isPinned = true
        var pauses = 0
        var pauseIsCancelled = false

        init(_ copies: CopiedSelection?...) { self.copies = copies }

        func capture() async -> Result<CapturedSelection, SelectionRewriteFailure> {
            await TextInserter.captureClipboardSelection(
                applicationName: "Editor",
                destination: CapturedDictationDestination(name: "Editor", canRetry: false) { _ in .verified },
                probe: TextInserter.ClipboardSelectionProbe(
                    focus: {
                        guard self.focusReadings.isEmpty else { return self.focusReadings.removeFirst() }
                        return self.isFocused ? .held : .moved
                    },
                    fieldSecurity: {
                        if self.isCopying { self.duringSecurityRead() }
                        guard self.securityReadings.isEmpty else { return self.securityReadings.removeFirst() }
                        return self.isSecure ? .secure : .regular
                    },
                    waitForModifiers: { self.duringWait(); return true },
                    copySelection: { readField, mayCopy, blocked in
                        self.duringCopyWait()
                        self.isCopying = true
                        defer { self.isCopying = false }
                        readField()
                        self.duringTurn()
                        guard mayCopy() else { return nil }
                        if let block = self.clipboardBlocks { blocked(block); return nil }
                        return self.copies.removeFirst()
                    },
                    isProcessLive: { self.isLive },
                    isPinned: isPinned,
                    pause: {
                        self.pauses += 1
                        if self.pauseIsCancelled { throw CancellationError() }
                    }))
        }
    }

    enum Interruption: CaseIterable {
        case focusMoved, turnedSecure, processExited

        var atCapture: SelectionRewriteFailure { self == .turnedSecure ? .secureField : .focusMoved }
        var atReplace: SelectionRewriteFailure { self == .turnedSecure ? .secureField : .selectionChanged }
    }

    private func interrupt(_ editor: Editor, with interruption: Interruption) {
        switch interruption {
        case .focusMoved: editor.isFocused = false
        case .turnedSecure: editor.isSecure = true
        case .processExited: editor.isLive = false
        }
    }

    enum Wait: CaseIterable {
        case heldModifiers, lastPaste, securityRead, runLoopTurn
    }

    private func interrupt(_ editor: Editor, during wait: Wait, with interruption: Interruption) {
        let change = { self.interrupt(editor, with: interruption) }
        switch wait {
        case .heldModifiers: editor.duringWait = change
        case .lastPaste: editor.duringCopyWait = change
        case .securityRead: editor.duringSecurityRead = change
        case .runLoopTurn: editor.duringTurn = change
        }
    }

    @Test(arguments: Interruption.allCases, Wait.allCases)
    func nothingIsCopiedWhenTheTargetChangesWhileWaiting(_ interruption: Interruption, _ wait: Wait) async {
        let editor = Editor(CopiedSelection(text: "selected"))
        interrupt(editor, during: wait, with: interruption)
        guard case .failure(let failure) = await editor.capture() else {
            Issue.record("A changed target was copied")
            return
        }
        #expect(failure == interruption.atCapture)
        #expect(editor.copies.count == 1)
    }

    @Test(arguments: Interruption.allCases, Wait.allCases)
    func revalidationDoesNotCopyWhenTheTargetChangesWhileWaiting(
        _ interruption: Interruption, _ wait: Wait
    ) async throws {
        let editor = Editor(CopiedSelection(text: "selected"), CopiedSelection(text: "selected"))
        let captured = try await editor.capture().get()
        interrupt(editor, during: wait, with: interruption)
        #expect(await captured.revalidate() == interruption.atReplace)
        #expect(editor.copies.count == 1)
    }

    @Test(arguments: [
        (block: DictationClipboard.CopyBlock.keptChanging, failure: SelectionRewriteFailure.clipboardChanged),
        (block: .unsaved, failure: .clipboardUnsaved)
    ])
    func aClipboardThatStopsTheCopyIsNotAnEmptySelection(
        block: DictationClipboard.CopyBlock, failure: SelectionRewriteFailure
    ) async {
        let editor = Editor(CopiedSelection(text: "selected"))
        editor.clipboardBlocks = block
        guard case .failure(let refused) = await editor.capture() else {
            Issue.record("Nothing was copied, yet a selection was captured")
            return
        }
        #expect(refused == failure)
    }

    @Test(arguments: [DictationClipboard.CopyBlock.keptChanging, .unsaved])
    func aClipboardThatStopsTheCopyAtReplaceSaysNothingWasReplaced(
        block: DictationClipboard.CopyBlock
    ) async throws {
        let editor = Editor(CopiedSelection(text: "selected"))
        let captured = try await editor.capture().get()
        editor.clipboardBlocks = block
        #expect(await captured.revalidate() == .notReplaced)
    }

    struct Reads: Sendable {
        var focus: [TextInserter.FocusReading] = []
        var security: [TextInserter.FocusedFieldSecurity] = []
        /// Nil when the selection is copied in the end.
        var failure: SelectionRewriteFailure?
        var pauses = 0
    }

    @Test(arguments: [
        Reads(focus: [.unreadable, .held], pauses: 1),
        Reads(focus: [.unreadable, .unreadable, .held], pauses: 2),
        Reads(focus: [.unreadable, .unreadable, .unreadable, .held], failure: .unavailable, pauses: 2),
        Reads(focus: [.moved, .held], failure: .focusMoved),
        Reads(focus: [.absent, .held], pauses: 1),
        Reads(focus: [.absent, .absent, .absent, .held], failure: .focusMoved, pauses: 2),
        Reads(focus: [.unreadable, .moved, .held], failure: .focusMoved, pauses: 1),
        Reads(security: [.unavailable, .unavailable, .regular], pauses: 1),
        Reads(security: Array(repeating: .unavailable, count: 6) + [.regular], failure: .unavailable, pauses: 2),
        Reads(security: [.secure, .regular], failure: .secureField),
        Reads(security: [.regular, .secure], failure: .secureField),
        Reads(security: [.unavailable, .unavailable, .secure, .regular], failure: .secureField, pauses: 1)
    ])
    func onlyAReadTheAppMissesIsAskedAgain(_ reads: Reads) async {
        let editor = Editor(CopiedSelection(text: "selected"))
        editor.focusReadings = reads.focus
        editor.securityReadings = reads.security
        let result = await editor.capture()
        if case .failure(let failure) = result {
            #expect(failure == reads.failure)
        } else {
            #expect(reads.failure == nil)
        }
        #expect(editor.copies.count == (reads.failure == nil ? 0 : 1))
        #expect(editor.pauses == reads.pauses)
    }

    @Test
    func anAppThatReportsNoFieldIsCopiedFromWithUnreadableSecurity() async throws {
        let editor = Editor(CopiedSelection(text: "selected"))
        editor.isPinned = false
        editor.securityReadings = [.unavailable, .unavailable]
        _ = try await editor.capture().get()
        #expect(editor.pauses == 0)
    }

    @Test
    func aFieldReadAsSecureOnceIsNotCopiedFrom() async {
        let editor = Editor(CopiedSelection(text: "selected"))
        editor.isPinned = false
        editor.securityReadings = [.secure, .unavailable]
        _ = await editor.capture()
        #expect(editor.copies.count == 1)
    }

    @Test
    func aCancelledPauseEndsTheTriesWithoutCopying() async {
        let editor = Editor(CopiedSelection(text: "selected"))
        editor.focusReadings = [.unreadable, .held]
        editor.pauseIsCancelled = true
        _ = await editor.capture()
        #expect(editor.copies.count == 1)
        #expect(editor.focusReadings == [.held])
    }

    @Test(arguments: [
        (security: [.unavailable], failure: nil, copiesLeft: 0),
        (security: [.unavailable, .unavailable, .unavailable], failure: .notReplaced, copiesLeft: 1)
    ] as [(security: [TextInserter.FocusedFieldSecurity], failure: SelectionRewriteFailure?, copiesLeft: Int)])
    func replaceSendsNoCopyWhileSecurityStaysUnreadable(
        security: [TextInserter.FocusedFieldSecurity], failure: SelectionRewriteFailure?, copiesLeft: Int
    ) async throws {
        let editor = Editor(CopiedSelection(text: "selected"), CopiedSelection(text: "selected"))
        let captured = try await editor.capture().get()
        editor.securityReadings = security
        #expect(await captured.revalidate() == failure)
        #expect(editor.copies.count == copiesLeft)
    }

    @Test(arguments: [
        (reading: TextInserter.FocusReading.absent, failure: SelectionRewriteFailure.selectionChanged),
        (reading: .unreadable, failure: .notReplaced)
    ])
    func replaceTellsAGoneFieldFromAnUnansweredOne(
        reading: TextInserter.FocusReading, failure: SelectionRewriteFailure
    ) async throws {
        let editor = Editor(CopiedSelection(text: "selected"), CopiedSelection(text: "selected"))
        let captured = try await editor.capture().get()
        editor.focusReadings = [reading, reading, reading]
        #expect(await captured.revalidate() == failure)
        #expect(editor.copies.count == 1)
    }

    @Test
    func anAppWithNoFieldGetsADestinationForTheCopiedApp() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let destination = TextInserter.startingDestination(
            for: .current, element: nil, security: .regular, pasteboard: board)
        #expect(destination.processID == NSRunningApplication.current.processIdentifier)
    }

    @Test
    func aMissedReadIsAskedAgainOnlyAfterAPause() async {
        var asked: [ContinuousClock.Instant] = []
        _ = await TextInserter.retryingUnanswered({ asked.append(.now) }, isUnanswered: { _ in true })
        #expect(asked.count == 3)
        #expect(zip(asked, asked.dropFirst()).allSatisfy { $0.duration(to: $1) >= .milliseconds(90) })
    }

    struct Start: Sendable {
        /// Focus replies in order: `none` reported, or `late` for one that did not come.
        enum Reply { case field, none, late }
        var focus: [Reply] = [.field]
        var security: [TextInserter.FocusedFieldSecurity] = [.regular]
        var pinned = true
        var pauses = 0
        var asks = 1
    }

    @Test(arguments: [
        Start(),
        Start(security: [.unavailable, .regular], pauses: 1),
        Start(focus: [.late, .field], pauses: 1, asks: 2),
        Start(focus: [.none, .field], security: [.regular, .regular], asks: 2),
        Start(focus: [.none, .field], security: [.unavailable, .unavailable, .regular], pauses: 1, asks: 2),
        Start(focus: [.none], pinned: false, asks: 2),
        Start(focus: [.late, .late, .late], pinned: false, pauses: 2, asks: 4),
        Start(focus: [.late, .field], security: [.unavailable, .regular], pauses: 2, asks: 2)
    ])
    func theRewriteStartsFromTheReadingThatAnswered(_ start: Start) async {
        var replies = start.focus
        var readings = start.security
        var pauses = 0
        var asks = 0
        var built: [TextInserter.FocusedFieldSecurity] = []
        let target = await TextInserter.startingTarget(
            pause: { pauses += 1 },
            focus: {
                asks += 1
                return switch replies.isEmpty ? .none : replies.removeFirst() {
                case .field: TextInserter.FocusReply(status: .success, element: AXUIElementCreateApplication(1))
                case .none: TextInserter.FocusReply(status: .noValue)
                case .late: TextInserter.FocusReply(status: .cannotComplete)
                }
            },
            security: { _ in readings.isEmpty ? .regular : readings.removeFirst() },
            destination: { _, security in
                built.append(security)
                return CapturedDictationDestination(name: "Editor", canRetry: false) { _ in .verified }
            })
        #expect((target.element != nil) == start.pinned)
        #expect(built == [.regular])
        #expect(pauses == start.pauses && asks == start.asks)
        #expect(replies.isEmpty && readings.isEmpty)
    }

    @Test(arguments: [true, false])
    func onlyAFieldReadAsRegularTakesText(isRegular: Bool) {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let destination = TextInserter.pinnedDestination(
            for: .current, element: AXUIElementCreateApplication(getpid()),
            security: isRegular ? .regular : .unavailable, pasteboard: board)
        #expect(destination.canRetry == isRegular)
    }

    @Test
    func aDifferentOrGoneElementIsNotAnUnreadableOne() {
        let captured = AXUIElementCreateApplication(1)
        let reading = { (status: AXError, element: AXUIElement?) in
            TextInserter.focusReading(of: .init(status: status, element: element), captured: captured)
        }
        // Read outside `#expect`: CI's compiler rejects a main-actor call inside it.
        let readings = [
            reading(.cannotComplete, nil), reading(.noValue, nil),
            reading(.success, AXUIElementCreateApplication(1)), reading(.success, AXUIElementCreateApplication(2))
        ]
        #expect(readings == [.unreadable, .absent, .held, .moved])
    }

    @Test
    func aLineCopiedFromAnEmptySelectionIsNotASelection() async {
        let editor = Editor(CopiedSelection(text: "let x = 1\n", isFromEmptySelection: true))
        guard case .failure(.nothingSelected) = await editor.capture() else {
            Issue.record("An empty selection was offered for a rewrite")
            return
        }
    }

    @Test(arguments: [
        (CopiedSelection(text: "let x = 1\n"), true),
        (CopiedSelection(text: "let x = 1\r\n"), true),
        (CopiedSelection(text: "let x = 1\n", isFromEmptySelection: false), false),
        (CopiedSelection(text: "let x = 1"), false),
        (CopiedSelection(text: "a\nb\n"), false),
        (CopiedSelection(text: "a\n\nb\n", isFromEmptySelection: false, hasSeveralCursors: true), true),
        (CopiedSelection(text: "a\nb", isFromEmptySelection: false, hasSeveralCursors: true), false)
    ])
    func onlyLinesNobodyMayHaveSelectedAreDoubtful(copied: CopiedSelection, doubtful: Bool) async throws {
        #expect(try await Editor(copied).capture().get().requiresWholeLineConfirmation == doubtful)
    }

    @Test(arguments: [
        (CopiedSelection(text: "selected"), nil),
        (CopiedSelection(text: "something else"), .selectionChanged),
        (CopiedSelection(text: "selected", isFromEmptySelection: true), .selectionChanged),
        (nil, .selectionChanged)
    ] as [(CopiedSelection?, SelectionRewriteFailure?)])
    func aSecondCopyMustMatchTheFirst(second: CopiedSelection?, failure: SelectionRewriteFailure?) async throws {
        let editor = Editor(CopiedSelection(text: "selected"), second)
        #expect(try await editor.capture().get().revalidate() == failure)
    }

    @Test
    func aFieldThatLostFocusOrTurnedSecureIsNotCopiedAgain() async throws {
        let editor = Editor(CopiedSelection(text: "selected"), CopiedSelection(text: "selected"))
        let captured = try await editor.capture().get()
        editor.isSecure = true
        #expect(await captured.revalidate() == .secureField)
        editor.isFocused = false
        #expect(await captured.revalidate() == .selectionChanged)
        #expect(editor.copies.count == 1)
    }
}

/// The live wiring of a capture, run against a machine that answers for Accessibility and the editor.
@Suite(.serialized, .timeLimit(.minutes(1)))
@MainActor
struct SelectionCaptureWiringTests {
    @MainActor
    private final class Machine {
        let board = NSPasteboard(name: .init("com.johnny4young.secreteo.wiring-test." + UUID().uuidString))
        let field = AXUIElementCreateApplication(1)
        var focused: AXUIElement?
        /// Any live app with a process: the test runner has none, and nothing is sent to it.
        let app = NSWorkspace.shared.runningApplications.first { $0.processIdentifier > 0 }
        var frontmost: NSRunningApplication?
        var security: TextInserter.FocusedFieldSecurity = .regular
        /// Answers the field gives before `security`.
        var securityReadings: [TextInserter.FocusedFieldSecurity] = []
        var posted: [pid_t] = []
        var duringWait: () -> Void = {}
        /// The selection the field exposes through Accessibility; nil leaves only ⌘C.
        var exposed: String?
        var textReads = 0
        /// How many asks find no field before `focused` is reported.
        var silentAsks = 0
        /// How long each read with no pinned field takes, on the capture's clock.
        var sessionReadTime: Duration = .zero
        var sessionReads = 0
        private var clock = ContinuousClock.now

        init() {
            focused = field
            frontmost = app
            board.clearContents()
            board.setString("The user's clipboard", forType: .string)
        }

        func capture() async -> Result<CapturedSelection, SelectionRewriteFailure> {
            var system = TextInserter.CaptureSystem()
            system.canInsert = { true }
            system.frontmostApplication = { self.frontmost }
            system.focus = { _ in
                self.silentAsks -= 1
                let element = self.silentAsks < 0 ? self.focused : nil
                return .init(status: element == nil ? .noValue : .success, element: element)
            }
            system.fieldSecurity = { _ in
                self.securityReadings.isEmpty ? self.security : self.securityReadings.removeFirst()
            }
            system.sessionSecurity = { _ in
                self.sessionReads += 1
                self.clock += self.sessionReadTime
                return self.security
            }
            system.now = { self.clock }
            system.readback = { _ in
                self.exposed.map { text in
                    DictationTextReadback(
                        position: {
                            .init(selection: NSRange(location: 0, length: text.utf16.count),
                                  characterCount: text.utf16.count)
                        },
                        string: { _ in
                            self.textReads += 1
                            return text
                        })
                }
            }
            system.waitForModifiers = { self.duringWait(); return true }
            system.postCopy = { processID in
                self.posted.append(processID)
                self.board.clearContents()
                return self.board.setString("the selected words", forType: .string)
            }
            system.clipboard = DictationClipboard()
            return await TextInserter.captureSelection(pasteboard: board, system: system)
        }
    }

    enum Change: CaseIterable {
        case anotherField, anotherApp, secureField

        var failure: SelectionRewriteFailure { self == .secureField ? .secureField : .focusMoved }
    }

    private func apply(_ change: Change, to machine: Machine) {
        switch change {
        case .anotherField: machine.focused = AXUIElementCreateApplication(2)
        case .anotherApp: machine.frontmost = nil
        case .secureField: machine.security = .secure
        }
    }

    @Test
    func theCopyGoesToTheAppThatWasReadAndTheClipboardComesBack() async throws {
        let machine = Machine()
        defer { machine.board.releaseGlobally() }
        let selection = try await machine.capture().get()
        #expect(selection.text == "the selected words")
        #expect(machine.posted == [machine.app?.processIdentifier])
        #expect(machine.board.string(forType: .string) == "The user's clipboard")
    }

    @Test(arguments: Change.allCases)
    func aChangeDuringTheModifierWaitSendsNoCopy(_ change: Change) async {
        let machine = Machine()
        defer { machine.board.releaseGlobally() }
        machine.duringWait = { self.apply(change, to: machine) }
        guard case .failure(let failure) = await machine.capture() else {
            Issue.record("A changed target was copied")
            return
        }
        #expect(failure == change.failure)
        #expect(machine.posted.isEmpty)
    }

    @Test
    func anExposedSelectionIsReadWithoutACopy() async throws {
        let machine = Machine()
        defer { machine.board.releaseGlobally() }
        machine.exposed = "exposed words"
        let selection = try await machine.capture().get()
        #expect(selection.text == "exposed words")
        #expect(await selection.revalidate() == nil)
        #expect(machine.posted.isEmpty)
    }

    @Test
    func anExposedSelectionIsNotReadWhileSecurityIsUnreadable() async {
        let machine = Machine()
        defer { machine.board.releaseGlobally() }
        machine.exposed = "exposed words"
        machine.security = .unavailable
        guard case .failure(let failure) = await machine.capture() else {
            Issue.record("A field that would not say was read")
            return
        }
        #expect(failure == .unavailable)
        #expect(machine.textReads == 0)
        #expect(machine.posted.isEmpty)
    }

    @Test(arguments: [
        (security: TextInserter.FocusedFieldSecurity.secure, failure: SelectionRewriteFailure.secureField),
        (security: .unavailable, failure: .notReplaced)
    ])
    func anExposedSelectionIsNotReadAgainFromAFieldThatChanged(
        security: TextInserter.FocusedFieldSecurity, failure: SelectionRewriteFailure
    ) async throws {
        let machine = Machine()
        defer { machine.board.releaseGlobally() }
        machine.exposed = "exposed words"
        let selection = try await machine.capture().get()
        machine.security = security
        let reads = machine.textReads
        #expect(await selection.revalidate() == failure)
        #expect(machine.textReads == reads)
    }

    @Test
    func aReportedFieldUnreadableAtTheStartIsRefusedBeforeAnyCopy() async {
        let machine = Machine()
        defer { machine.board.releaseGlobally() }
        machine.securityReadings = [.unavailable, .unavailable, .unavailable]
        guard case .failure(let failure) = await machine.capture() else {
            Issue.record("A rewrite started that could never replace")
            return
        }
        #expect(failure == .unavailable)
        #expect(machine.posted.isEmpty)
    }

    @Test(arguments: [
        (time: Duration.zero, atCapture: 3, afterReplace: 6),
        (time: .milliseconds(1500), atCapture: 1, afterReplace: 2)
    ])
    func aSlowReadWithNoFieldIsNotRepeatedWithinAnOperation(
        time: Duration, atCapture: Int, afterReplace: Int
    ) async throws {
        let machine = Machine()
        defer { machine.board.releaseGlobally() }
        (machine.focused, machine.security, machine.sessionReadTime) = (nil, .unavailable, time)
        let selection = try await machine.capture().get()
        #expect(machine.sessionReads == atCapture)
        #expect(await selection.revalidate() == nil)
        #expect(machine.sessionReads == afterReplace)
    }

    @Test
    func aFieldReportedOnTheSecondAskIsPinned() async throws {
        let machine = Machine()
        defer { machine.board.releaseGlobally() }
        machine.silentAsks = 1
        let selection = try await machine.capture().get()
        #expect(selection.destination.canRetry)
        machine.focused = AXUIElementCreateApplication(2)
        #expect(await selection.revalidate() == .selectionChanged)
    }

    @Test
    func anAppThatReportsNoFieldIsStillCopiedFrom() async throws {
        let machine = Machine()
        defer { machine.board.releaseGlobally() }
        machine.focused = nil
        machine.security = .unavailable
        _ = try await machine.capture().get()
        #expect(machine.posted.count == 1)
    }
}

@Suite(.serialized, .exclusiveArgumentDomain, .timeLimit(.minutes(1)))
@MainActor
struct SelectionRewriteSayHowTests {
    private final class Recorder {
        var recipes: [String?] = []
        var insertions: [String] = []
        var dictating = false
        var capsuleIsShown = false
    }

    private func dependencies(
        _ recorder: Recorder, requiresWholeLineConfirmation: Bool = false
    ) -> SelectionRewriteController.Dependencies {
        var dependencies = SelectionRewriteController.Dependencies(
            admission: DictationAdmission.open,
            capture: {
                .success(CapturedSelection(
                    text: "so we ship it tomorrow", applicationName: "Receiver",
                    revalidate: { nil },
                    destination: CapturedDictationDestination(name: "Receiver", canRetry: false) { text in
                        recorder.insertions.append(text)
                        return .verified
                    },
                    requiresWholeLineConfirmation: requiresWholeLineConfirmation))
            },
            polish: { text, _, recipe in
                recorder.recipes.append(recipe)
                return .polished(text.uppercased())
            },
            recipes: { [] }, protectedTerms: { [] }, copyText: { _ in true },
            wait: { _ in try await Task.sleep(for: .seconds(3_600)) })
        dependencies.isDictating = { recorder.dictating }
        dependencies.capsuleIsShown = { recorder.capsuleIsShown }
        return dependencies
    }

    private func eventually(_ condition: @MainActor () -> Bool) async throws {
        _ = await TestPolling.until(condition)
        try #require(condition())
    }

    @Test
    func theCardStaysAboveAFailedInstructionUntilItsCapsuleCloses() async throws {
        let recorder = Recorder()
        let rewrite = SelectionRewriteController(presentsPanel: false)
        defer { rewrite.cancel() }
        rewrite.start(using: dependencies(recorder))
        try await eventually { rewrite.phase == .choosing }
        #expect(!rewrite.staysAboveCapsule)

        let harness = DictationControllerHarness(text: "")
        defer { harness.controller.cancel() }
        // The session is admitted and then fails: the capsule keeps showing why.
        recorder.capsuleIsShown = true
        rewrite.instructionDependencies(harness.dependencies).sessionAdmitted()
        #expect(rewrite.phase == .listening)
        #expect(rewrite.staysAboveCapsule)
        try await eventually { rewrite.phase == .choosing }
        #expect(rewrite.notice != nil)
        #expect(rewrite.staysAboveCapsule, "the capsule's error is still on screen")

        recorder.capsuleIsShown = false
        try await eventually { !rewrite.staysAboveCapsule }
        #expect(rewrite.phase == .choosing)
    }

    @Test
    func sayingHowToRewriteADoubtfulLineConfirmsItAndStillOnlyCopies() async throws {
        let recorder = Recorder()
        let rewrite = SelectionRewriteController(presentsPanel: false)
        defer { rewrite.cancel() }
        rewrite.start(using: dependencies(recorder, requiresWholeLineConfirmation: true))
        try await eventually { rewrite.phase == .confirmWholeLine }
        #expect(rewrite.capturesInstruction, "the words must not be pasted over the line")

        let harness = DictationControllerHarness(text: "")
        defer { harness.controller.cancel() }
        let session = rewrite.instructionDependencies(harness.dependencies)
        session.sessionAdmitted()
        #expect(rewrite.phase == .listening)
        _ = await session.captureDestination().insert("make it shorter")

        try await eventually { rewrite.phase == .preview("SO WE SHIP IT TOMORROW") }
        #expect(recorder.recipes == ["make it shorter"])
        #expect(!rewrite.canReplace)
    }

    @Test
    func theSpokenInstructionBecomesTheRecipeAndNothingIsDelivered() async throws {
        let recorder = Recorder()
        let rewrite = SelectionRewriteController(presentsPanel: false)
        defer { rewrite.cancel() }
        rewrite.start(using: dependencies(recorder))
        try await eventually { rewrite.phase == .choosing }
        #expect(rewrite.capturesInstruction)

        let harness = DictationControllerHarness(text: "um make it formal")
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        harness.defaults.set(
            DictationTranslationTarget.english.rawValue, forKey: DictationTextPreferences.translationKey)
        harness.defaults.set("es", forKey: DictationController.languageKey)
        var history: [DictationRecord] = []
        var translations: [String] = []
        var base = harness.dependencies
        base.beginHistory = { { record in history.append(record); return true } }
        base.translateDictation = { text, _, _ in
            translations.append(text)
            return .translated("hazlo formal")
        }
        let session = rewrite.instructionDependencies(base)
        #expect(session.textModeOverride == .clean)
        #expect(session.deliversInternally)

        recorder.dictating = true
        harness.controller.toggle(using: session)
        #expect(rewrite.phase == .listening)
        try await eventually { harness.controller.partialText == harness.text }
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: session)
        try await eventually { rewrite.phase == .preview("SO WE SHIP IT TOMORROW") }
        recorder.dictating = false
        #expect(recorder.recipes == ["make it formal"])
        #expect(rewrite.spokenInstruction == "make it formal")
        #expect(translations.isEmpty)
        #expect(harness.insertions.isEmpty)
        #expect(history.isEmpty)
        #expect(harness.controller.lastText.current == nil)
        try await eventually { harness.controller.phase == .idle }
        #expect(recorder.insertions.isEmpty)
    }

    @Test(arguments: [false, true])
    func aSpokenRewriteInstructionNeverCorrectsThePreviousDictation(_ refusesEdit: Bool) async throws {
        let receiver = DictationFixtureReceiver()
        // Harness construction clears the process-wide argument domain; keep other suites
        // intact across these synchronous, main-actor construction boundaries.
        let firstArguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        let first = DictationControllerHarness(text: "ship it on friday")
        first.defaults.setVolatileDomain(firstArguments, forName: UserDefaults.argumentDomain)
        defer { first.controller.cancel() }
        first.defaults.set(true, forKey: DictationCorrections.defaultsKey)
        var initial = first.dependencies
        var editCalls = 0
        initial.captureDestination = {
            var destination = CapturedDictationDestination(name: "Synthetic receiver", canRetry: true) {
                receiver.insert($0)
            }
            destination.lastInsertion = {
                guard let last = receiver.last else { return nil }
                return DictationInsertion(
                    text: last.text, insertedAt: last.insertedAt, isIntact: last.isIntact
                ) { range, replacement in
                    editCalls += 1
                    if refusesEdit { return nil }
                    return await last.edit(range, replacement)
                }
            }
            return destination
        }
        first.controller.toggle(using: initial)
        try await eventually { first.controller.partialText == first.text }
        first.now = first.now.addingTimeInterval(1)
        first.controller.toggle(using: initial)
        try await eventually { !first.controller.isActive }
        #expect(receiver.text == "ship it on friday")
        try #require(first.controller.lastText.current == "ship it on friday")

        let recorder = Recorder()
        let rewrite = SelectionRewriteController(presentsPanel: false)
        defer { rewrite.cancel() }
        rewrite.start(using: dependencies(recorder))
        try await eventually { rewrite.phase == .choosing }
        let commandArguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        let command = DictationControllerHarness(text: "change friday to monday", controller: first.controller)
        command.defaults.setVolatileDomain(commandArguments, forName: UserDefaults.argumentDomain)
        command.defaults.set(true, forKey: DictationCorrections.defaultsKey)
        try #require(DictationCorrections.isEnabled(in: command.defaults))
        let session = rewrite.instructionDependencies(command.dependencies)
        recorder.dictating = true
        defer { recorder.dictating = false }
        command.controller.toggle(using: session)
        try await eventually { command.controller.partialText == command.text }
        command.now = command.now.addingTimeInterval(1)
        command.controller.toggle(using: session)
        try await eventually { !command.controller.isActive }
        #expect(receiver.text == "ship it on friday")
        #expect(editCalls == 0)
        #expect(first.controller.lastText.current == "ship it on friday")
        #expect(rewrite.spokenInstruction == "change friday to monday")
        try await eventually { rewrite.phase == .preview("SO WE SHIP IT TOMORROW") }
        #expect(recorder.recipes == ["change friday to monday"])
        #expect(recorder.insertions.isEmpty)
    }

    @Test
    func aDictationThatEndsWithoutWordsReturnsToTheChoices() async throws {
        let recorder = Recorder()
        let rewrite = SelectionRewriteController(presentsPanel: false)
        defer { rewrite.cancel() }
        rewrite.start(using: dependencies(recorder))
        try await eventually { rewrite.phase == .choosing }
        let harness = DictationControllerHarness(text: "")
        rewrite.instructionDependencies(harness.dependencies).sessionAdmitted()
        #expect(rewrite.phase == .listening)
        try await eventually { rewrite.phase == .choosing }
        #expect(recorder.recipes.isEmpty)
        #expect(rewrite.notice == "Nothing was heard. Say how again, or choose a recipe.")
    }
}

@Suite(.serialized, .exclusiveArgumentDomain, .timeLimit(.minutes(1)))
@MainActor
struct SelectionRewriteTranslationTests {
    private final class Recorder {
        var insertions: [String] = []
        var copies: [String] = []
        var polishCalls: [(String, String?)] = []
        var translateCalls: [(String, String?, String)] = []
        var keys: [UInt32: () -> Void] = [:]
        var changed = false
    }

    private final class Registration: GlobalHotkeyRegistration {
        let onUnregister: () -> Void
        init(onUnregister: @escaping () -> Void) { self.onUnregister = onUnregister }
        func unregister() { onUnregister() }
    }

    private struct StaticTranslator: DictationTextTranslating {
        let reply: @Sendable (String, String, String) async throws -> String

        func translate(_ text: String, from source: String, to target: String) async throws -> String {
            try await reply(text, source, target)
        }
    }

    private func dependencies(
        _ recorder: Recorder,
        text: String = "Don't delete these notes.",
        requiresWholeLineConfirmation: Bool = false,
        translationIsSupportedOS: Bool = true,
        translate: @escaping (String, String?, String) async -> DictationTranslationOutcome
            = { _, _, target in .translated(target == "es" ? "No borres estas notas." : "Don't delete these notes.") }
    ) -> SelectionRewriteController.Dependencies {
        SelectionRewriteController.Dependencies(
            admission: DictationAdmission.open,
            capture: {
                .success(CapturedSelection(
                    text: text, applicationName: "Receiver",
                    revalidate: { recorder.changed ? .selectionChanged : nil },
                    destination: CapturedDictationDestination(name: "Receiver", canRetry: false) { text in
                        recorder.insertions.append(text)
                        return .verified
                    },
                    requiresWholeLineConfirmation: requiresWholeLineConfirmation))
            },
            polish: { text, _, recipe in
                recorder.polishCalls.append((text, recipe))
                return .polished("POLISHED: \(text)")
            },
            recipes: { DictationRecipe.builtIns },
            protectedTerms: { [] },
            copyText: { recorder.copies.append($0); return true },
            registerKey: { keyCode, onPress in
                recorder.keys[keyCode] = onPress
                return Registration { recorder.keys[keyCode] = nil }
            },
            wait: { _ in try await Task.sleep(for: .seconds(3_600)) },
            translate: { text, source, target in
                recorder.translateCalls.append((text, source, target))
                return await translate(text, source, target)
            },
            translationIsSupportedOS: translationIsSupportedOS)
    }

    private func eventually(_ condition: @MainActor () -> Bool) async throws {
        _ = await TestPolling.until(condition)
        try #require(condition())
    }

    @Test
    func translatingEnglishSelectionPreviewsAndReplaces() async throws {
        let recorder = Recorder()
        let controller = SelectionRewriteController(presentsPanel: false)
        defer { controller.cancel() }
        controller.start(using: dependencies(recorder))
        try await eventually { controller.phase == .choosing }
        #expect(controller.detectedLanguage == "en")
        #expect(controller.translationTarget == .spanish)

        controller.translate(to: .spanish)
        try await eventually { controller.phase == .preview("No borres estas notas.") }
        #expect(controller.choseTranslation)
        #expect(recorder.polishCalls.isEmpty)
        #expect(recorder.translateCalls.count == 1)
        #expect(recorder.translateCalls[0].1 == "en" && recorder.translateCalls[0].2 == "es")

        let enter = try #require(recorder.keys[UInt32(kVK_Return)])
        enter()
        try await eventually { controller.phase == .replaced }
        #expect(recorder.insertions == ["No borres estas notas."])
    }

    @Test
    func replacingKeepsTheSpacesAndLineBreaksAroundTheSelection() async throws {
        let recorder = Recorder()
        let controller = SelectionRewriteController(presentsPanel: false)
        defer { controller.cancel() }
        controller.start(using: dependencies(recorder, text: " Don't delete these notes.\n\n"))
        try await eventually { controller.phase == .choosing }
        controller.translate(to: .spanish)
        try await eventually { controller.phase == .preview("No borres estas notas.") }
        controller.replace()
        try await eventually { controller.phase == .replaced }
        #expect(recorder.insertions == [" No borres estas notas.\n\n"])
    }

    @Test
    func theSpokenSourceSettlesASelectionTooShortToDetect() async throws {
        let recorder = Recorder()
        let controller = SelectionRewriteController(presentsPanel: false)
        defer { controller.cancel() }
        controller.start(using: dependencies(recorder, text: "Gracias.") { _, _, _ in .translated("Thanks.") })
        try await eventually { controller.phase == .choosing }
        #expect(controller.detectedLanguage == nil)

        let harness = DictationControllerHarness(text: "")
        defer { harness.controller.cancel() }
        let session = controller.instructionDependencies(harness.dependencies)
        session.sessionAdmitted()
        _ = await session.captureDestination().insert("Translate from Spanish to English.")

        try await eventually { controller.phase == .preview("Thanks.") }
        #expect(recorder.translateCalls.first?.1 == "es")
        #expect(recorder.translateCalls.first?.2 == "en")
    }

    @Test(arguments: [
        "Change the text in English to uppercase.", "Rewrite this in English without slang."
    ], [true, false])
    func anInstructionThatOnlyMentionsALanguageGoesToPolish(
        instruction: String, translationIsSupportedOS: Bool
    ) async throws {
        let recorder = Recorder()
        let controller = SelectionRewriteController(presentsPanel: false)
        defer { controller.cancel() }
        controller.start(using: dependencies(recorder, translationIsSupportedOS: translationIsSupportedOS))
        try await eventually { controller.phase == .choosing }

        let harness = DictationControllerHarness(text: "")
        defer { harness.controller.cancel() }
        let session = controller.instructionDependencies(harness.dependencies)
        session.sessionAdmitted()
        _ = await session.captureDestination().insert(instruction)

        try await eventually { controller.phase == .preview("POLISHED: Don't delete these notes.") }
        #expect(recorder.translateCalls.isEmpty)
    }

    @Test
    func translatingSpanishSelectionOffersEnglishAndRespectsWholeLineCopyOnly() async throws {
        let recorder = Recorder()
        let controller = SelectionRewriteController(presentsPanel: false)
        defer { controller.cancel() }
        controller.start(using: dependencies(
            recorder, text: "No borres estas notas.\n", requiresWholeLineConfirmation: true))
        try await eventually { controller.phase == .confirmWholeLine }
        #expect(controller.detectedLanguage == "es")
        #expect(controller.translationTarget == .english)

        controller.confirmWholeLine()
        controller.translate(to: .english)
        try await eventually { controller.phase == .preview("Don't delete these notes.") }
        #expect(!controller.canReplace)
        let copy = try #require(recorder.keys[UInt32(kVK_Return)])
        copy()
        try await eventually { controller.copied }
        #expect(recorder.copies == ["Don't delete these notes."])
        #expect(recorder.insertions.isEmpty)
    }

    @Test
    func escapeCancelsAnInFlightTranslationAndChangedSelectionNeverReplaces() async throws {
        let recorder = Recorder()
        let controller = SelectionRewriteController(presentsPanel: false)
        defer { controller.cancel() }
        controller.start(using: dependencies(recorder) { _, _, _ in
            try? await Task.sleep(for: .milliseconds(200))
            return .translated("Late.")
        })
        try await eventually { controller.phase == .choosing }
        controller.translate(to: .spanish)
        let escape = try #require(recorder.keys[UInt32(kVK_Escape)])
        escape()
        try await eventually { controller.phase == .idle }
        try await Task.sleep(for: .milliseconds(300))
        #expect(controller.result == nil)

        controller.start(using: dependencies(recorder))
        try await eventually { controller.phase == .choosing }
        controller.translate(to: .spanish)
        try await eventually { controller.phase == .preview("No borres estas notas.") }
        recorder.changed = true
        controller.replace()
        try await eventually {
            controller.phase == .failed(SelectionRewriteController.message(for: .selectionChanged))
        }
        #expect(recorder.insertions.isEmpty)
    }

    @Test
    func spokenTranslationInstructionsRouteToTranslatorInsteadOfPolish() async throws {
        let recorder = Recorder()
        let controller = SelectionRewriteController(presentsPanel: false)
        defer { controller.cancel() }
        controller.start(using: dependencies(recorder))
        try await eventually { controller.phase == .choosing }

        let harness = DictationControllerHarness(text: "")
        defer { harness.controller.cancel() }
        let session = controller.instructionDependencies(harness.dependencies)
        session.sessionAdmitted()
        #expect(controller.phase == .listening)
        _ = await session.captureDestination().insert("Translate this to Spanish.")

        try await eventually { controller.phase == .preview("No borres estas notas.") }
        #expect(recorder.polishCalls.isEmpty)
        #expect(recorder.translateCalls.count == 1)
        #expect(recorder.translateCalls[0].1 == "en" && recorder.translateCalls[0].2 == "es")
    }

    @Test
    func translateInSelectedTextStillRoutesNonTranslationInstructionToPolish() async throws {
        let recorder = Recorder()
        let controller = SelectionRewriteController(presentsPanel: false)
        defer { controller.cancel() }
        controller.start(using: dependencies(recorder, text: "Please translate this message tomorrow."))
        try await eventually { controller.phase == .choosing }

        let harness = DictationControllerHarness(text: "")
        defer { harness.controller.cancel() }
        let session = controller.instructionDependencies(harness.dependencies)
        session.sessionAdmitted()
        _ = await session.captureDestination().insert("Make it formal.")

        try await eventually { controller.phase == .preview("POLISHED: Please translate this message tomorrow.") }
        #expect(recorder.translateCalls.isEmpty)
        #expect(recorder.polishCalls.count == 1)
        #expect(recorder.polishCalls[0].1 == "Make it formal.")
    }

    @Test
    func thirdLanguageSelectionHidesButtonAndReportsUnknownLanguageOnSpokenRequest() async throws {
        let recorder = Recorder()
        let controller = SelectionRewriteController(presentsPanel: false)
        defer { controller.cancel() }
        controller.start(using: dependencies(
            recorder, text: "Bonjour, merci beaucoup pour votre aide aujourd'hui."))
        try await eventually { controller.phase == .choosing }
        #expect(controller.detectedLanguage == nil)
        #expect(controller.translationTarget == nil)

        let harness = DictationControllerHarness(text: "")
        defer { harness.controller.cancel() }
        let session = controller.instructionDependencies(harness.dependencies)
        session.sessionAdmitted()
        _ = await session.captureDestination().insert("Translate this to Spanish.")

        #expect(controller.phase == .choosing)
        #expect(controller.notice == SelectionRewriteController.translationMessage(for: .unknownLanguage))
        #expect(recorder.translateCalls.isEmpty)
        #expect(recorder.polishCalls.isEmpty)
    }

    @Test
    func missingLanguagePackShowsSettingsNoticeAndKeepsChoicesOpen() async throws {
        let recorder = Recorder()
        let controller = SelectionRewriteController(presentsPanel: false)
        defer { controller.cancel() }
        controller.start(using: dependencies(recorder) { _, _, _ in .kept(.notInstalled) })
        try await eventually { controller.phase == .choosing }

        controller.translate(to: .spanish)
        try await eventually { controller.phase == .choosing && controller.notice != nil }
        #expect(controller.notice == SelectionRewriteController.translationMessage(for: .notInstalled))
        #expect(controller.notice?.contains("System Settings") == true)
    }

    @Test(arguments: [
        "Translate this to Spanish.",
        "Translate to French.",
        "Translate it and make it formal."
    ])
    func beforeMacOS26HidesButtonAndExplainsOSRequirementForSpokenRequests(instruction: String) async throws {
        let recorder = Recorder()
        let controller = SelectionRewriteController(presentsPanel: false)
        defer { controller.cancel() }
        controller.start(using: dependencies(recorder, translationIsSupportedOS: false))
        try await eventually { controller.phase == .choosing }
        #expect(controller.translationTarget == nil)

        let harness = DictationControllerHarness(text: "")
        defer { harness.controller.cancel() }
        let session = controller.instructionDependencies(harness.dependencies)
        session.sessionAdmitted()
        _ = await session.captureDestination().insert(instruction)

        #expect(controller.phase == .choosing)
        #expect(controller.notice == "On-device translation requires macOS 26 or later.")
        #expect(recorder.translateCalls.isEmpty)
        #expect(recorder.polishCalls.isEmpty)
    }

    @Test
    func spokenSameLanguageUnsupportedLanguageAndMixedRequestsExplainWhy() async throws {
        let recorder = Recorder()
        let controller = SelectionRewriteController(presentsPanel: false)
        defer { controller.cancel() }
        controller.start(using: dependencies(recorder, text: "Don't delete these notes."))
        try await eventually { controller.phase == .choosing }

        let harness = DictationControllerHarness(text: "")
        defer { harness.controller.cancel() }
        let session = controller.instructionDependencies(harness.dependencies)

        session.sessionAdmitted()
        _ = await session.captureDestination().insert("Translate this to English.")
        #expect(controller.phase == .choosing)
        #expect(controller.notice == SelectionRewriteController.translationMessage(for: .sameLanguage))

        session.sessionAdmitted()
        _ = await session.captureDestination().insert("Translate to French.")
        #expect(controller.phase == .choosing)
        #expect(controller.notice == SelectionRewriteController.unsupportedLanguageMessage)

        session.sessionAdmitted()
        _ = await session.captureDestination().insert("Translate it and make it formal.")
        #expect(controller.phase == .choosing)
        #expect(controller.notice == SelectionRewriteController.unsupportedCombinationMessage)
        #expect(recorder.translateCalls.isEmpty)
        #expect(recorder.polishCalls.isEmpty)
    }

    @Test
    func selectionRewriteTranslateProtectsVocabularyAndNameLikeReplacementsOnly() async {
        let replacements = [
            DictationReplacement(trigger: "omw", replacement: "on my way"),
            DictationReplacement(trigger: "pv", replacement: "PortaVoz")
        ]
        let translate = DictationFeature.selectionRewriteTranslate(
            translator: StaticTranslator { text, _, _ in
                text.contains("on my way") ? "Voy en camino a PortaVoz." : "Envíalo a Portavoz."
            },
            replacements: { replacements },
            vocabulary: { ["Secreteo"] })

        let proseAllowed = await translate("I am on my way to PortaVoz.", "en", "es")
        #expect(proseAllowed == .translated("Voy en camino a PortaVoz."))

        let brandProtected = await translate("Send it to PortaVoz.", "en", "es")
        #expect(brandProtected == .kept(.changedMeaning(.protectedTerm)))
    }
}
