import AppKit
import Carbon.HIToolbox
import DictationKit
import XCTest
@testable import DictationSession

@MainActor
final class DeliveryFixesTests: XCTestCase {
    private func makeBoard(holding text: String = "Original") -> NSPasteboard {
        let board = NSPasteboard(name: .init("com.johnny4young.secreteo.delivery-fixes.\(UUID().uuidString)"))
        board.clearContents()
        board.setString(text, forType: .string)
        return board
    }

    func testASentenceStartKeepsSpellingsACapitalWouldBreak() {
        let caretCase = DictationCaretCase(protectedWords: ["secreteo"])
        let kept = ["macOS is fine", "iPhone works", "secreteo runs", "www.example.com works", "www.example.com. Works",
                    "me@example.com works", "src/main.swift fails", "snake_case fails"]

        for text in kept {
            XCTAssertEqual(caretCase.adapt(text, after: "Done. ", atFieldStart: false), text)
        }
        XCTAssertEqual(caretCase.adapt("then we left.", after: "Done. ", atFieldStart: false), "Then we left.")
        XCTAssertEqual(caretCase.adapt("well... ok", after: "Done. ", atFieldStart: false), "Well... ok")
        XCTAssertEqual(caretCase.adapt("\"hello.\" ok", after: "Done. ", atFieldStart: false), "\"Hello.\" ok")
    }

    func testLiveProtectsReplacementWordsWithoutTheirPunctuation() throws {
        let suite = ScratchDefaults("com.johnny4young.secreteo.delivery-fixes")
        defer { suite.remove() }
        let defaults = suite.defaults
        defaults.set(true, forKey: DictationCaretCase.defaultsKey)
        defaults.set(
            DictationTextRules.encode([
                .init(trigger: "mac", replacement: "macOS,"),
                .init(trigger: "signoff", replacement: "Thanks for reaching out.\nBest regards,\nJohnny")
            ]),
            forKey: DictationController.replacementsKey)
        defaults.set("Secreteo, FastAPI, Node.js, Base64", forKey: DictationController.vocabularyKey)

        let caretCase = try XCTUnwrap(DictationCaretCase.live(defaults))

        XCTAssertEqual(caretCase.protectedWords, ["macOS", "Secreteo", "FastAPI", "Node.js", "Base64"])
        XCTAssertEqual(
            caretCase.adapt("for example", after: "Done. ", atFieldStart: false), "For example",
            "multiline snippet words must not block sentence-start capitalization")
        XCTAssertEqual(
            caretCase.adapt("Thanks for reaching out.\nBest regards,\nJohnny", after: "hi ", atFieldStart: false),
            "Thanks for reaching out.\nBest regards,\nJohnny")
        XCTAssertEqual(caretCase.adapt("Node.js works", after: "using ", atFieldStart: false), "Node.js works")
        XCTAssertEqual(caretCase.adapt("Base64 string", after: "a ", atFieldStart: false), "Base64 string")
        XCTAssertEqual(
            caretCase.adapt("--warnings-as-errors", after: "Done. ", atFieldStart: false), "--warnings-as-errors")
    }

    func testLiveLoadsCodeProfileBundleIdentifiersForCaretCase() throws {
        let suite = ScratchDefaults("com.johnny4young.secreteo.delivery-fixes")
        defer { suite.remove() }
        let defaults = suite.defaults
        defaults.set(true, forKey: DictationCaretCase.defaultsKey)
        let profiles = [
            DictationProfilePreset.code.makeProfile(bundleIdentifier: "com.apple.Terminal"),
            DictationProfilePreset.chat.makeProfile(bundleIdentifier: "com.apple.MobileSMS")
        ]
        defaults.set(try DictationTextPreferences.encodeProfiles(profiles), forKey: DictationTextPreferences.profilesKey)

        let caretCase = try XCTUnwrap(DictationCaretCase.live(defaults))
        XCTAssertEqual(caretCase.codeBundleIdentifiers, ["com.apple.Terminal"])
    }

    func testALateCopyAfterTheTimeoutStillGivesTheClipboardBack() async {
        let board = makeBoard()
        defer { board.releaseGlobally() }
        let clipboard = DictationClipboard()

        let copied = await clipboard.copySelection(on: board, timeout: .milliseconds(20), lateWindow: .seconds(30)) { true }
        board.clearContents()
        board.setString("Late selection", forType: .string)

        XCTAssertNil(copied)
        let restored = await TestPolling.until { board.string(forType: .string) == "Original" }
        XCTAssertTrue(restored)
    }

    func testTextTheUserCopiesAfterAFailedReadStaysOnTheClipboard() async throws {
        let board = makeBoard()
        defer { board.releaseGlobally() }

        let copied = await DictationClipboard.shared.copySelection(
            on: board, timeout: .milliseconds(20), lateWindow: .seconds(30)) { true }
        XCTAssertNil(copied)
        XCTAssertTrue(TextInserter.copy("The rewrite", to: board))
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(board.string(forType: .string), "The rewrite")

        board.clearContents()
        board.setString("Late selection", forType: .string)
        let restored = await TestPolling.until { board.string(forType: .string) == "The rewrite" }
        XCTAssertTrue(restored)
    }

    func testALateCopyThatLandsWhileTheUserCopiesDoesNotReplaceTheirText() async {
        let board = makeBoard()
        defer { board.releaseGlobally() }

        _ = await DictationClipboard.shared.copySelection(
            on: board, timeout: .milliseconds(20), lateWindow: .seconds(30)) { true }
        let copied = TextInserter.copy("The rewrite", to: board) { board, text in
            defer {
                board.clearContents()
                board.setString("Late selection", forType: .string)
            }
            return board.setString(text, forType: .string)
        }

        XCTAssertTrue(copied)
        let restored = await TestPolling.until { board.string(forType: .string) == "The rewrite" }
        XCTAssertTrue(restored)
    }

    func testALaterOwnerDuringTheCopiedReadIsNotReplaced() async throws {
        let board = makeBoard()
        defer { board.releaseGlobally() }
        let clipboard = DictationClipboard()
        let provider = PublishingProvider(board: board)

        let copied = await clipboard.copySelection(on: board, timeout: .seconds(30)) {
            let item = NSPasteboardItem()
            item.setDataProvider(provider, forTypes: [.string])
            board.clearContents()
            return board.writeObjects([item])
        }

        XCTAssertEqual(board.string(forType: .string), "Later owner", "Read back: \(copied?.text ?? "nothing")")
    }

    func testABorrowIsRefusedWhileACopyIsOnItsWay() async {
        let board = makeBoard()
        defer { board.releaseGlobally() }
        let clipboard = DictationClipboard()

        let copied = await clipboard.copySelection(on: board, timeout: .milliseconds(20), lateWindow: .milliseconds(100)) { true }
        let refused = clipboard.borrow("Too early", on: board)
        let waited = await clipboard.waitForRestoration(on: board)
        let accepted = clipboard.borrow("Now", on: board)

        XCTAssertNil(copied)
        XCTAssertNil(refused)
        XCTAssertTrue(waited)
        XCTAssertNotNil(accepted)
        if let accepted { clipboard.restore(accepted, on: board) }
    }

    func testAnOverdueRestoreDuringAMutationStillRestores() async throws {
        let board = makeBoard()
        defer { board.releaseGlobally() }
        let clipboard = DictationClipboard(restorationMargin: .zero)
        let loan = try XCTUnwrap(clipboard.borrow("Own text", on: board))
        clipboard.restoreLater(loan, on: board, after: .zero)

        clipboard.isMutating = true
        var started = false
        let waiter = Task {
            started = true
            return await clipboard.waitForRestoration(on: board)
        }
        _ = await TestPolling.until { started }
        clipboard.isMutating = false
        _ = await waiter.value

        let restored = await TestPolling.until { board.string(forType: .string) == "Original" }
        XCTAssertTrue(restored)
        XCTAssertEqual(clipboard.pendingLoanCount, 0)
    }

    func testAWaiterOnALoanAlsoWaitsForACopyThatStartsMeanwhile() async throws {
        let board = makeBoard()
        defer { board.releaseGlobally() }
        let clipboard = DictationClipboard()
        let loan = try XCTUnwrap(clipboard.borrow("Own text", on: board))
        clipboard.restoreLater(loan, on: board, after: .seconds(30))
        var started = false
        let waiter = Task {
            started = true
            return await clipboard.waitForRestoration(on: board)
        }
        _ = await TestPolling.until { started }

        var posted = false
        // One main actor turn from the restore to the post, so the waiter cannot run between them.
        let copy = Task {
            clipboard.restore(loan, on: board)
            return await clipboard.copySelection(on: board, timeout: .milliseconds(20), lateWindow: .milliseconds(200)) {
                posted = true
                return true
            }
        }
        _ = await TestPolling.until { posted }
        _ = await waiter.value
        let accepted = clipboard.borrow("Next", on: board)

        XCTAssertNotNil(accepted)
        if let accepted { clipboard.restore(accepted, on: board) }
        _ = await copy.value
    }

    func testAnEditOutsideTheInsertionIsRefused() {
        let text = "No borres"
        let length = text.utf16.count

        XCTAssertEqual(DictationInsertion.editedText(text, replacing: NSRange(location: 3, length: length - 3), with: "x"), "No x")
        XCTAssertEqual(DictationInsertion.editedText(text, replacing: NSRange(location: length, length: 0), with: "!"), text + "!")
        for range in [NSRange(location: length, length: 1), NSRange(location: length + 1, length: 0),
                      NSRange(location: NSNotFound, length: 0), NSRange(location: -1, length: 1)] {
            XCTAssertNil(DictationInsertion.editedText(text, replacing: range, with: "x"))
        }
    }

    func testCommandKeyCodeResolvesShortcutsViaCommandModifierTable() throws {
        // Synthetic uchr fixture: plain layer puts 'v' at 0x2F, Command layer puts 'v' at kVK_ANSI_V (0x09).
        let syntheticCommandQwerty = makeSyntheticCommandQwertyLayout(
            plainVKey: UInt16(kVK_ANSI_Period), commandVKey: UInt16(kVK_ANSI_V))
        XCTAssertEqual(
            TextInserter.commandKeyCode(for: "v", in: syntheticCommandQwerty),
            CGKeyCode(kVK_ANSI_V))
        XCTAssertEqual(
            TextInserter.commandKeyCode(for: "V", in: syntheticCommandQwerty),
            CGKeyCode(kVK_ANSI_V))

        // Empty, truncated, zeroed, and multi-scalar inputs return nil so callers fall back safely.
        XCTAssertNil(TextInserter.commandKeyCode(for: "v", in: Data() as CFData))
        XCTAssertNil(TextInserter.commandKeyCode(for: "v", in: Data([0x01, 0x02]) as CFData))
        XCTAssertNil(TextInserter.commandKeyCode(
            for: "v", in: Data(count: MemoryLayout<UCKeyboardLayout>.size) as CFData))
        XCTAssertNil(TextInserter.commandKeyCode(for: "\r\n", in: syntheticCommandQwerty))

        let layouts = installedKeyboardLayouts()
        guard !layouts.isEmpty else {
            throw XCTSkip("No system keyboard layouts exposed in this environment")
        }
        let required: [(id: String, vKey: CGKeyCode, cKey: CGKeyCode)] = [
            ("com.apple.keylayout.US", CGKeyCode(kVK_ANSI_V), CGKeyCode(kVK_ANSI_C)),
            ("com.apple.keylayout.Dvorak", CGKeyCode(kVK_ANSI_Period), CGKeyCode(kVK_ANSI_I)),
            ("com.apple.keylayout.DVORAK-QWERTYCMD", CGKeyCode(kVK_ANSI_V), CGKeyCode(kVK_ANSI_C)),
            ("com.apple.keylayout.Russian", CGKeyCode(kVK_ANSI_V), CGKeyCode(kVK_ANSI_C)),
        ]
        for expected in required {
            let data = try XCTUnwrap(layouts[expected.id], "Missing system layout \(expected.id)")
            XCTAssertEqual(TextInserter.commandKeyCode(for: "v", in: data), expected.vKey, expected.id)
            XCTAssertEqual(TextInserter.commandKeyCode(for: "V", in: data), expected.vKey, expected.id)
            XCTAssertEqual(TextInserter.commandKeyCode(for: "c", in: data), expected.cKey, expected.id)
            XCTAssertEqual(TextInserter.commandKeyCode(for: "C", in: data), expected.cKey, expected.id)
        }
        for optionalID in ["com.apple.keylayout.Spanish-ISO", "com.apple.keylayout.LatinAmerican"] {
            guard let data = layouts[optionalID] else { continue }
            XCTAssertEqual(TextInserter.commandKeyCode(for: "v", in: data), CGKeyCode(kVK_ANSI_V), optionalID)
            XCTAssertEqual(TextInserter.commandKeyCode(for: "c", in: data), CGKeyCode(kVK_ANSI_C), optionalID)
        }
    }

    /// Minimal valid `UCKeyboardLayout` (`uchr`) blob with two key-to-char tables:
    /// table 0 (unmodified) maps `plainVKey` -> `'v'`; table 1 (Command held) maps `commandVKey` -> `'v'`.
    private func makeSyntheticCommandQwertyLayout(plainVKey: UInt16, commandVKey: UInt16) -> CFData {
        let cmdBit = Int(cmdKey >> 8)
        let tableEntryCount = 128
        let headerSize = MemoryLayout<UCKeyboardLayout>.size
        let modHeaderSize = MemoryLayout<UCKeyModifiersToTableNum>.size
        let modTableCount = cmdBit + 1
        let modBlockSize = modHeaderSize + modTableCount
        let modOffset = UInt32(headerSize)
        let alignedCharOffset = UInt32((headerSize + modBlockSize + 3) & ~3)
        let charHeaderSize = MemoryLayout<UCKeyToCharTableIndex>.size
        let table0Offset = alignedCharOffset + UInt32(charHeaderSize + MemoryLayout<UInt32>.size)
        let table1Offset = table0Offset + UInt32(tableEntryCount * MemoryLayout<UCKeyOutput>.size)
        let totalSize = Int(table1Offset) + tableEntryCount * MemoryLayout<UCKeyOutput>.size

        var bytes = Data(count: totalSize)
        bytes.withUnsafeMutableBytes { raw in
            let header = raw.baseAddress!.assumingMemoryBound(to: UCKeyboardLayout.self)
            header.pointee.keyLayoutHeaderFormat = UInt16(kUCKeyLayoutHeaderFormat)
            header.pointee.keyLayoutDataVersion = 0
            header.pointee.keyLayoutFeatureInfoOffset = 0
            header.pointee.keyboardTypeCount = 1
            header.pointee.keyboardTypeList = UCKeyboardTypeHeader(
                keyboardTypeFirst: 0,
                keyboardTypeLast: 255,
                keyModifiersToTableNumOffset: modOffset,
                keyToCharTableIndexOffset: alignedCharOffset,
                keyStateRecordsIndexOffset: 0,
                keyStateTerminatorsOffset: 0,
                keySequenceDataIndexOffset: 0)

            let modPtr = raw.baseAddress!.advanced(by: Int(modOffset))
                .assumingMemoryBound(to: UCKeyModifiersToTableNum.self)
            modPtr.pointee.keyModifiersToTableNumFormat = UInt16(kUCKeyModifiersToTableNumFormat)
            modPtr.pointee.defaultTableNum = 0
            modPtr.pointee.modifiersCount = UInt32(modTableCount)
            raw.storeBytes(of: UInt8(1), toByteOffset: Int(modOffset) + 8 + cmdBit, as: UInt8.self)

            let charIdxOffset = Int(alignedCharOffset)
            raw.storeBytes(of: UInt16(kUCKeyToCharTableIndexFormat), toByteOffset: charIdxOffset, as: UInt16.self)
            raw.storeBytes(of: UInt16(tableEntryCount), toByteOffset: charIdxOffset + 2, as: UInt16.self)
            raw.storeBytes(of: UInt32(2), toByteOffset: charIdxOffset + 4, as: UInt32.self)
            raw.storeBytes(of: table0Offset, toByteOffset: charIdxOffset + 8, as: UInt32.self)
            raw.storeBytes(of: table1Offset, toByteOffset: charIdxOffset + 12, as: UInt32.self)

            for idx in 0..<tableEntryCount {
                raw.storeBytes(
                    of: UInt16(0xFFFF),
                    toByteOffset: Int(table0Offset) + idx * 2, as: UInt16.self)
                raw.storeBytes(
                    of: UInt16(0xFFFF),
                    toByteOffset: Int(table1Offset) + idx * 2, as: UInt16.self)
            }
            raw.storeBytes(
                of: UInt16(0x0076),
                toByteOffset: Int(table0Offset) + Int(plainVKey) * 2, as: UInt16.self)
            raw.storeBytes(
                of: UInt16(0x0076),
                toByteOffset: Int(table1Offset) + Int(commandVKey) * 2, as: UInt16.self)
        }
        return bytes as CFData
    }

    private func installedKeyboardLayouts() -> [String: CFData] {
        let filter = [
            kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as String
        ] as CFDictionary
        guard let rawList = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource] else {
            return [:]
        }
        var layouts: [String: CFData] = [:]
        for source in rawList {
            guard let id = TextInserter.typedUnretainedCFProperty(
                TISGetInputSourceProperty(source, kTISPropertyInputSourceID), as: .string),
                  let data = TextInserter.typedUnretainedCFProperty(
                TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData), as: .data)
            else { continue }
            layouts[id as String] = data
        }
        return layouts
    }
}

/// Publishes another owner's text from inside the read of the copied string.
private final class PublishingProvider: NSObject, NSPasteboardItemDataProvider {
    private let board: NSPasteboard

    init(board: NSPasteboard) {
        self.board = board
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {
        item.setString("Selection", forType: type)
        board.clearContents()
        board.setString("Later owner", forType: .string)
    }
}
