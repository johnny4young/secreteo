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

        init(_ copies: CopiedSelection?...) { self.copies = copies }

        func capture() async -> Result<CapturedSelection, SelectionRewriteFailure> {
            await TextInserter.captureClipboardSelection(
                applicationName: "Editor",
                destination: CapturedDictationDestination(name: "Editor", canRetry: false) { _ in .verified },
                probe: TextInserter.ClipboardSelectionProbe(
                    focusIsUnchanged: { self.isFocused },
                    fieldIsSecure: { self.isSecure },
                    waitForModifiers: { self.duringWait(); return true },
                    copySelection: { self.copies.removeFirst() },
                    isProcessLive: { self.isLive }))
        }
    }

    enum Interruption: CaseIterable {
        case focusMoved, turnedSecure, processExited

        var failure: SelectionRewriteFailure {
            switch self {
            case .focusMoved: .selectionChanged
            case .turnedSecure: .secureField
            case .processExited: .unavailable
            }
        }
    }

    private func interrupt(_ editor: Editor, with interruption: Interruption) {
        switch interruption {
        case .focusMoved: editor.isFocused = false
        case .turnedSecure: editor.isSecure = true
        case .processExited: editor.isLive = false
        }
    }

    @Test(arguments: Interruption.allCases)
    func nothingIsCopiedWhenTheTargetChangesWhileModifiersAreHeld(_ interruption: Interruption) async {
        let editor = Editor(CopiedSelection(text: "selected"))
        editor.duringWait = { self.interrupt(editor, with: interruption) }
        guard case .failure(let failure) = await editor.capture() else {
            Issue.record("A changed target was copied")
            return
        }
        #expect(failure == interruption.failure)
        #expect(editor.copies.count == 1)
    }

    @Test(arguments: Interruption.allCases)
    func revalidationDoesNotCopyWhenTheTargetChangesWhileModifiersAreHeld(
        _ interruption: Interruption
    ) async throws {
        let editor = Editor(CopiedSelection(text: "selected"), CopiedSelection(text: "selected"))
        let captured = try await editor.capture().get()
        editor.duringWait = { self.interrupt(editor, with: interruption) }
        #expect(await captured.revalidate() == interruption.failure)
        #expect(editor.copies.count == 1)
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
