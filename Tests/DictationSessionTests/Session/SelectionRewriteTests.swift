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
        admission: DictationAdmission = .open,
        capture: Result<String, SelectionRewriteFailure> = .success("so we ship it tomorrow"),
        requiresWholeLineConfirmation: Bool = false,
        revalidate: (@MainActor () async -> SelectionRewriteFailure?)? = nil,
        polish: @escaping (String, String?) async -> DictationPolishOutcome
    ) -> SelectionRewriteController.Dependencies {
        SelectionRewriteController.Dependencies(
            admission: admission,
            capture: {
                capture.map { text in
                    CapturedSelection(
                        text: text, applicationName: "Receiver",
                        revalidate: revalidate ?? { recorder.changed ? .selectionChanged : nil },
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

    @MainActor
    private final class TrackingPort {
        var held = 0
        var settle: () async -> Void = {}

        var admission: DictationAdmission {
            DictationAdmission(
                acquire: { [weak self] _ in
                    guard let self else { return .failure(.busy) }
                    self.held += 1
                    return .success(DictationLease(
                        settle: { [weak self] in await self?.settle() },
                        end: { [weak self] in self?.held -= 1 }))
                },
                isEligible: { true })
        }
    }

    @MainActor
    private final class AsyncGate {
        private var continuation: CheckedContinuation<Void, Never>?
        private var isOpen = false
        private(set) var isWaiting = false

        func wait() async {
            guard !isOpen else { return }
            isWaiting = true
            await withCheckedContinuation { continuation in
                self.continuation = continuation
            }
            isWaiting = false
        }

        func open() {
            isOpen = true
            continuation?.resume()
            continuation = nil
        }
    }

    @Test
    func aDoubtfulWholeLineConfirmsBeforeChoosingAndStaysCopyOnly() async throws {
        let recorder = Recorder()
        let controller = SelectionRewriteController(presentsPanel: false)
        defer { controller.cancel() }
        controller.start(using: dependencies(
            recorder,
            capture: .success("so we ship it tomorrow\n"),
            requiresWholeLineConfirmation: true
        ) { _, _ in .polished("So we ship it tomorrow.") })
        try await eventually { controller.phase == .confirmWholeLine }
        #expect(recorder.keys[UInt32(kVK_Escape)] != nil)
        #expect(recorder.keys[UInt32(kVK_Return)] == nil)
        #expect(!controller.canReplace)

        controller.choose(nil)
        #expect(controller.phase == .confirmWholeLine, "recipes stay blocked until the line is confirmed")
        #expect(recorder.recipes.isEmpty)

        controller.confirmWholeLine()
        #expect(controller.phase == .choosing)
        #expect(recorder.keys[UInt32(kVK_Return)] == nil)

        controller.choose(nil)
        try await eventually { controller.phase == .preview("So we ship it tomorrow.") }
        #expect(!controller.canReplace)
        #expect(recorder.keys[UInt32(kVK_Return)] == nil, "copy-only previews never arm global Return")

        controller.replace()
        #expect(controller.phase == .preview("So we ship it tomorrow."))
        #expect(recorder.insertions.isEmpty)

        controller.copyResult()
        #expect(recorder.copies == ["So we ship it tomorrow."])
        #expect(controller.copied)
    }

    @Test
    func asyncRevalidationFailureReleasesTheLeaseAndKeepsCopy() async throws {
        let recorder = Recorder()
        let port = TrackingPort()
        let controller = SelectionRewriteController(presentsPanel: false)
        defer { controller.cancel() }
        controller.start(using: dependencies(
            recorder,
            admission: port.admission,
            revalidate: {
                await Task.yield()
                return .selectionChanged
            }
        ) { _, _ in .polished("So we ship it tomorrow.") })
        try await eventually { controller.phase == .choosing }
        #expect(port.held == 0)

        controller.choose(nil)
        try await eventually { controller.phase == .preview("So we ship it tomorrow.") }
        controller.replace()
        #expect(controller.phase == .replacing)
        try await eventually {
            controller.phase == .failed(SelectionRewriteController.message(for: .selectionChanged))
                && port.held == 0
        }
        #expect(recorder.insertions.isEmpty)
        controller.copyResult()
        #expect(recorder.copies == ["So we ship it tomorrow."])
    }

    @Test
    func restartingDuringSuspendedRevalidateNeverOverwritesTheNewSessionAndReleasesTheLease() async throws {
        let recorder = Recorder()
        let port = TrackingPort()
        let gate = AsyncGate()
        let controller = SelectionRewriteController(presentsPanel: false)
        defer { controller.cancel() }
        controller.start(using: dependencies(
            recorder,
            admission: port.admission,
            revalidate: {
                await gate.wait()
                return .selectionChanged
            }
        ) { _, _ in .polished("First rewrite.") })
        try await eventually { controller.phase == .choosing }
        controller.choose(nil)
        try await eventually { controller.phase == .preview("First rewrite.") }

        controller.replace()
        try await eventually { gate.isWaiting }
        #expect(port.held == 1)

        controller.start(using: dependencies(
            recorder,
            admission: port.admission,
            capture: .success("second selection")
        ) { _, _ in .polished("Second rewrite.") })
        try await eventually { controller.phase == .choosing && controller.original == "second selection" }

        gate.open()
        try await eventually { port.held == 0 }
        #expect(controller.phase == .choosing)
        #expect(controller.original == "second selection")
        #expect(recorder.insertions.isEmpty)
    }

    @Test
    func restartingDuringSuspendedLeaseSettleNeverOverwritesTheNewSession() async throws {
        let recorder = Recorder()
        let port = TrackingPort()
        let settleGate = AsyncGate()
        var holdNextSettle = false
        port.settle = {
            if holdNextSettle {
                holdNextSettle = false
                await settleGate.wait()
            }
        }
        let controller = SelectionRewriteController(presentsPanel: false)
        defer { controller.cancel() }
        controller.start(using: dependencies(
            recorder,
            admission: port.admission,
            revalidate: { .selectionChanged }
        ) { _, _ in .polished("First rewrite.") })
        try await eventually { controller.phase == .choosing }
        controller.choose(nil)
        try await eventually { controller.phase == .preview("First rewrite.") }

        holdNextSettle = true
        controller.replace()
        try await eventually { settleGate.isWaiting }
        #expect(controller.phase == .failed(SelectionRewriteController.message(for: .selectionChanged)))

        controller.start(using: dependencies(
            recorder,
            admission: port.admission,
            capture: .success("second selection")
        ) { _, _ in .polished("Second rewrite.") })
        try await eventually { controller.phase == .choosing && controller.original == "second selection" }

        settleGate.open()
        try await eventually { port.held == 0 }
        #expect(controller.phase == .choosing)
        #expect(controller.original == "second selection")
    }

    @Test
    func deallocatingMidRevalidateStillReleasesTheAdmissionLease() async throws {
        let recorder = Recorder()
        let port = TrackingPort()
        let gate = AsyncGate()
        var controller: SelectionRewriteController? = SelectionRewriteController(presentsPanel: false)
        controller?.start(using: dependencies(
            recorder,
            admission: port.admission,
            revalidate: {
                await gate.wait()
                return nil
            }
        ) { _, _ in .polished("First rewrite.") })
        try await eventually { controller?.phase == .choosing }
        controller?.choose(nil)
        try await eventually { controller?.phase == .preview("First rewrite.") }

        controller?.replace()
        try await eventually { gate.isWaiting }
        #expect(port.held == 1)

        controller = nil
        gate.open()
        try await eventually { port.held == 0 }
        #expect(recorder.insertions.isEmpty)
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
        #expect(copied == "the selected words")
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

    @Test
    func directVSCodeEditorDataMarksEmptySelectionCopies() async {
        for expected in [true, false] {
            let board = board()
            defer { board.releaseGlobally() }
            let json = #"{"version":1,"isFromEmptySelection":\#(expected),"mode":"swift"}"#
            let copied = await DictationClipboard.shared.copySelectionMetadata(on: board) {
                board.declareTypes([.string, ClipboardSelectionMetadata.vsCodeEditorDataType], owner: nil)
                let wroteText = board.setString("let x = 1\n", forType: .string)
                let wroteMeta = board.setData(Data(json.utf8), forType: ClipboardSelectionMetadata.vsCodeEditorDataType)
                return wroteText && wroteMeta
            }
            #expect(copied == CopiedSelection(text: "let x = 1\n", isFromEmptySelection: expected))
            #expect(board.string(forType: .string) == "The user's clipboard")
        }
    }

    @Test
    func chromiumWebCustomDataPickleDetectsVSCodeEmptySelectionAndHandlesPadding() async {
        // Chromium base::Pickle wire bytes: payloadSize=208, entryCount=1,
        // key="vscode-editor-data" (18 UTF-16LE units = 36 bytes),
        // value={"version":1,"isFromEmptySelection":true,"multicursorText":null,"mode":"swift"}
        // (79 UTF-16LE units = 158 bytes + 2 bytes 4-byte alignment padding = 160 bytes).
        let capturedBytes: [UInt8] = [
            0xd0, 0x00, 0x00, 0x00,
            0x01, 0x00, 0x00, 0x00,
            0x12, 0x00, 0x00, 0x00,
            0x76, 0x00, 0x73, 0x00, 0x63, 0x00, 0x6f, 0x00, 0x64, 0x00, 0x65, 0x00,
            0x2d, 0x00, 0x65, 0x00, 0x64, 0x00, 0x69, 0x00, 0x74, 0x00, 0x6f, 0x00,
            0x72, 0x00, 0x2d, 0x00, 0x64, 0x00, 0x61, 0x00, 0x74, 0x00, 0x61, 0x00,
            0x4f, 0x00, 0x00, 0x00,
            0x7b, 0x00, 0x22, 0x00, 0x76, 0x00, 0x65, 0x00, 0x72, 0x00, 0x73, 0x00,
            0x69, 0x00, 0x6f, 0x00, 0x6e, 0x00, 0x22, 0x00, 0x3a, 0x00, 0x31, 0x00,
            0x2c, 0x00, 0x22, 0x00, 0x69, 0x00, 0x73, 0x00, 0x46, 0x00, 0x72, 0x00,
            0x6f, 0x00, 0x6d, 0x00, 0x45, 0x00, 0x6d, 0x00, 0x70, 0x00, 0x74, 0x00,
            0x79, 0x00, 0x53, 0x00, 0x65, 0x00, 0x6c, 0x00, 0x65, 0x00, 0x63, 0x00,
            0x74, 0x00, 0x69, 0x00, 0x6f, 0x00, 0x6e, 0x00, 0x22, 0x00, 0x3a, 0x00,
            0x74, 0x00, 0x72, 0x00, 0x75, 0x00, 0x65, 0x00, 0x2c, 0x00, 0x22, 0x00,
            0x6d, 0x00, 0x75, 0x00, 0x6c, 0x00, 0x74, 0x00, 0x69, 0x00, 0x63, 0x00,
            0x75, 0x00, 0x72, 0x00, 0x73, 0x00, 0x6f, 0x00, 0x72, 0x00, 0x54, 0x00,
            0x65, 0x00, 0x78, 0x00, 0x74, 0x00, 0x22, 0x00, 0x3a, 0x00, 0x6e, 0x00,
            0x75, 0x00, 0x6c, 0x00, 0x6c, 0x00, 0x2c, 0x00, 0x22, 0x00, 0x6d, 0x00,
            0x6f, 0x00, 0x64, 0x00, 0x65, 0x00, 0x22, 0x00, 0x3a, 0x00, 0x22, 0x00,
            0x73, 0x00, 0x77, 0x00, 0x69, 0x00, 0x66, 0x00, 0x74, 0x00, 0x22, 0x00,
            0x7d, 0x00, 0x00, 0x00
        ]
        #expect(ClipboardSelectionMetadata.isEmptySelectionChromiumCustomData(Data(capturedBytes)))

        // Odd-length UTF-16LE entries require 4-byte alignment padding between entries.
        let padded = Self.chromiumPickle([
            ("a", "123"),
            ("vscode-editor-data", #"{"isFromEmptySelection":true}"#)
        ])
        #expect(ClipboardSelectionMetadata.isEmptySelectionChromiumCustomData(padded))

        let falseEntry = Self.chromiumPickle([
            ("vscode-editor-data", #"{"isFromEmptySelection":false}"#)
        ])
        #expect(!ClipboardSelectionMetadata.isEmptySelectionChromiumCustomData(falseEntry))

        let board = board()
        defer { board.releaseGlobally() }
        let copied = await DictationClipboard.shared.copySelectionMetadata(on: board) {
            board.clearContents()
            let item = NSPasteboardItem()
            item.setString("let line = 1\n", forType: .string)
            item.setData(Data(capturedBytes), forType: ClipboardSelectionMetadata.chromiumWebCustomDataType)
            return board.writeObjects([item])
        }
        #expect(copied == CopiedSelection(text: "let line = 1\n", isFromEmptySelection: true))
        #expect(board.string(forType: .string) == "The user's clipboard")
    }

    @Test
    func malformedChromiumPicklesReturnFalseWithoutCrashing() {
        let invalidPayloads: [Data] = [
            Data(),
            Data([0x04, 0x00, 0x00]),
            Data([0xFF, 0xFF, 0xFF, 0xFF, 0x01, 0x00, 0x00, 0x00]),
            Data([0x04, 0x00, 0x00, 0x00, 0xFF, 0xFF, 0xFF, 0xFF]),
            Data([0x08, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0xFF, 0xFF, 0xFF, 0x7F]),
            Self.chromiumPickle([("vscode-editor-data", "{not json")]),
            Self.chromiumPickle([("vscode-editor-data", #"{"isFromEmptySelection":1}"#)])
        ]
        for payload in invalidPayloads {
            #expect(!ClipboardSelectionMetadata.isEmptySelectionChromiumCustomData(payload))
        }
    }

    @Test
    func aBoardMutationDuringLazyMetadataReadReturnsNil() async {
        final class MutatingProvider: NSObject, NSPasteboardItemDataProvider {
            let board: NSPasteboard
            init(board: NSPasteboard) { self.board = board }
            func pasteboard(
                _ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType
            ) {
                if type == .string {
                    item.setString("let x = 1", forType: .string)
                } else {
                    board.clearContents()
                    board.setString("foreign write", forType: .string)
                }
            }
        }

        let board = board()
        defer { board.releaseGlobally() }
        let provider = MutatingProvider(board: board)
        let copied = await DictationClipboard.shared.copySelectionMetadata(on: board) {
            board.clearContents()
            let item = NSPasteboardItem()
            item.setDataProvider(
                provider, forTypes: [.string, ClipboardSelectionMetadata.chromiumWebCustomDataType])
            return board.writeObjects([item])
        }
        #expect(copied == nil)
        #expect(board.string(forType: .string) == "foreign write")
    }

    private static func chromiumPickle(_ entries: [(String, String)]) -> Data {
        var payload = Data()
        appendUInt32(UInt32(entries.count), to: &payload)
        for (key, value) in entries {
            appendString16(key, to: &payload)
            appendString16(value, to: &payload)
        }
        var data = Data()
        appendUInt32(UInt32(payload.count), to: &data)
        data.append(payload)
        return data
    }

    private static func appendString16(_ value: String, to data: inout Data) {
        let units = Array(value.utf16)
        appendUInt32(UInt32(units.count), to: &data)
        for unit in units {
            data.append(UInt8(unit & 0xFF))
            data.append(UInt8((unit >> 8) & 0xFF))
        }
        let remainder = (units.count * 2) % 4
        if remainder != 0 {
            data.append(contentsOf: repeatElement(UInt8(0), count: 4 - remainder))
        }
    }

    private static func appendUInt32(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }
}

@MainActor
struct SelectionCaptureClipboardTests {
    private func destination() -> CapturedDictationDestination {
        CapturedDictationDestination(name: "Editor", canRetry: false) { _ in .verified }
    }

    @Test
    func wholeLineHeuristicFlagsOnlySingleLineCopiesEndingWithALineBreak() {
        #expect(TextInserter.looksLikeUnselectedWholeLine("let x = 1\n"))
        #expect(TextInserter.looksLikeUnselectedWholeLine("let x = 1\r\n"))
        #expect(TextInserter.looksLikeUnselectedWholeLine("let x = 1\r"))
        #expect(TextInserter.looksLikeUnselectedWholeLine("    let x = 1\n"))
        #expect(!TextInserter.looksLikeUnselectedWholeLine("let x = 1"))
        #expect(!TextInserter.looksLikeUnselectedWholeLine("a\nb\n"))
        #expect(!TextInserter.looksLikeUnselectedWholeLine("a\r\nb\r\n"))
        #expect(!TextInserter.looksLikeUnselectedWholeLine("a\n\n"))
        #expect(!TextInserter.looksLikeUnselectedWholeLine("\n"))
        #expect(!TextInserter.looksLikeUnselectedWholeLine("   \r\n"))
    }

    @Test
    func clipboardCaptureRejectsEmptySelectionMetadata() async {
        let probe = TextInserter.ClipboardSelectionProbe(
            hasPinnedElement: false,
            focusIsUnchanged: { true },
            focusedFieldSecurity: { .regular },
            waitForModifiers: { true },
            copySelection: { CopiedSelection(text: "let x = 1\n", isFromEmptySelection: true) })
        let captured = await TextInserter.captureClipboardSelection(
            applicationName: "Code", destination: destination(), probe: probe)
        guard case .failure(.nothingSelected) = captured else {
            Issue.record("Expected .nothingSelected for empty-selection copy")
            return
        }
    }

    @Test
    func clipboardCaptureFlagsTrailingNewlineSingleLineAndRevalidatesViaSecondCopy() async throws {
        var copies: [CopiedSelection?] = [
            CopiedSelection(text: "let x = 1\r\n", isFromEmptySelection: false),
            CopiedSelection(text: "let x = 1\r\n", isFromEmptySelection: false)
        ]
        var focusOK = true
        var security: TextInserter.FocusedFieldSecurity = .unavailable
        let probe = TextInserter.ClipboardSelectionProbe(
            hasPinnedElement: false,
            focusIsUnchanged: { focusOK },
            focusedFieldSecurity: { security },
            waitForModifiers: { true },
            copySelection: { copies.isEmpty ? nil : copies.removeFirst() })
        let captured = try await TextInserter.captureClipboardSelection(
            applicationName: "Editor", destination: destination(), probe: probe).get()
        #expect(captured.requiresWholeLineConfirmation)
        #expect(!captured.allowsReplace)
        #expect(await captured.revalidate() == nil)

        // Second copy returns different text -> selectionChanged.
        copies = [CopiedSelection(text: "something else", isFromEmptySelection: false)]
        #expect(await captured.revalidate() == .selectionChanged)

        // Second copy returns nil -> selectionChanged.
        copies = [nil]
        #expect(await captured.revalidate() == .selectionChanged)

        // Second copy comes from empty selection -> selectionChanged.
        copies = [CopiedSelection(text: "let x = 1\r\n", isFromEmptySelection: true)]
        #expect(await captured.revalidate() == .selectionChanged)

        // Focus moves into a secure field when element is nil -> secureField without posting Command-C.
        security = .secure
        var copiedAfterSecure = false
        let secureProbe = TextInserter.ClipboardSelectionProbe(
            hasPinnedElement: false,
            focusIsUnchanged: { focusOK },
            focusedFieldSecurity: { security },
            waitForModifiers: { true },
            copySelection: {
                if security == .secure { copiedAfterSecure = true }
                return CopiedSelection(text: "inline text", isFromEmptySelection: false)
            })
        security = .regular
        let inline = try await TextInserter.captureClipboardSelection(
            applicationName: "Editor", destination: destination(), probe: secureProbe).get()
        #expect(!inline.requiresWholeLineConfirmation)
        #expect(inline.allowsReplace)
        security = .secure
        #expect(await inline.revalidate() == .secureField)
        #expect(!copiedAfterSecure)

        // Focus moves away -> selectionChanged without copying.
        security = .regular
        focusOK = false
        #expect(await inline.revalidate() == .selectionChanged)
    }

    @Test
    func clipboardRevalidationRejectsUnavailablePinnedSecurityAndPostCopyFocusLoss() async throws {
        var security: TextInserter.FocusedFieldSecurity = .regular
        var focusChecks = [true, false]
        let probe = TextInserter.ClipboardSelectionProbe(
            hasPinnedElement: true,
            focusIsUnchanged: { focusChecks.isEmpty ? true : focusChecks.removeFirst() },
            focusedFieldSecurity: { security },
            waitForModifiers: { true },
            copySelection: { CopiedSelection(text: "selected", isFromEmptySelection: false) })
        let captured = try await TextInserter.captureClipboardSelection(
            applicationName: "Editor", destination: destination(), probe: probe).get()
        // Focus was unchanged before copy, then changed during copy.
        #expect(await captured.revalidate() == .selectionChanged)

        // Pinned element becomes unavailable -> selectionChanged.
        focusChecks = [true, true]
        security = .unavailable
        #expect(await captured.revalidate() == .selectionChanged)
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

    private func dependencies(_ recorder: Recorder) -> SelectionRewriteController.Dependencies {
        var dependencies = SelectionRewriteController.Dependencies(
            admission: DictationAdmission.open,
            capture: {
                .success(CapturedSelection(
                    text: "so we ship it tomorrow", applicationName: "Receiver",
                    revalidate: { nil },
                    destination: CapturedDictationDestination(name: "Receiver", canRetry: false) { text in
                        recorder.insertions.append(text)
                        return .verified
                    }))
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
