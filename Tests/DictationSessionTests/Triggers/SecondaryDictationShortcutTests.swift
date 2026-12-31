import Carbon.HIToolbox
import DictationKit
import Foundation
import XCTest

@testable import DictationSession

@MainActor
final class SecondaryDictationShortcutTests: XCTestCase {
    private let validShortcut = HotkeySetting(
        keyCode: UInt32(kVK_ANSI_P),
        modifiers: UInt32(controlKey | optionKey | cmdKey),
        label: "⌃⌥⌘P")

    func testDefaultsOffAndReturnsNilWhenMalformedOrIncomplete() {
        let absent = scratchDefaults("secondary-shortcut-absent")
        absent.setVolatileDomain([:], forName: UserDefaults.argumentDomain)
        XCTAssertNil(SecondaryDictationShortcut.restore(from: absent))

        let invalid: [(String, Any)] = [
            (SecondaryDictationShortcut.keyCodeKey, -1),
            (SecondaryDictationShortcut.keyCodeKey, Int(UInt16.max) + 1),
            (SecondaryDictationShortcut.keyCodeKey, "46"),
            (SecondaryDictationShortcut.modifiersKey, 0),
            (SecondaryDictationShortcut.modifiersKey, Int(controlKey)),
            (SecondaryDictationShortcut.labelKey, ""),
            (SecondaryDictationShortcut.labelKey, "⌘\0P"),
        ]
        for (key, value) in invalid {
            let defaults = scratchDefaults("secondary-shortcut-invalid")
            var values: [String: Any] = [
                SecondaryDictationShortcut.keyCodeKey: Int(kVK_ANSI_P),
                SecondaryDictationShortcut.modifiersKey: Int(controlKey | optionKey | cmdKey),
                SecondaryDictationShortcut.labelKey: "⌃⌥⌘P",
            ]
            values[key] = value
            defaults.setVolatileDomain(values, forName: UserDefaults.argumentDomain)
            XCTAssertNil(SecondaryDictationShortcut.restore(from: defaults), "\(key): \(value)")
        }
    }

    func testDefaultModeFlipsBetweenPolishAndLiteral() {
        let defaults = scratchDefaults("secondary-shortcut-mode")

        defaults.setVolatileDomain([DictationTextPreferences.modeKey: DictationTextMode.clean.rawValue],
                                   forName: UserDefaults.argumentDomain)
        XCTAssertEqual(SecondaryDictationShortcut.defaultMode(in: defaults), .polish)
        XCTAssertEqual(SecondaryDictationShortcut.mode(in: defaults), .polish)

        defaults.setVolatileDomain([DictationTextPreferences.modeKey: DictationTextMode.literal.rawValue],
                                   forName: UserDefaults.argumentDomain)
        XCTAssertEqual(SecondaryDictationShortcut.defaultMode(in: defaults), .polish)
        XCTAssertEqual(SecondaryDictationShortcut.mode(in: defaults), .polish)

        defaults.setVolatileDomain([DictationTextPreferences.modeKey: DictationTextMode.polish.rawValue],
                                   forName: UserDefaults.argumentDomain)
        XCTAssertEqual(SecondaryDictationShortcut.defaultMode(in: defaults), .literal)
        XCTAssertEqual(SecondaryDictationShortcut.mode(in: defaults), .literal)

        // Invalid stored override falls back to the computed default.
        defaults.setVolatileDomain([
            DictationTextPreferences.modeKey: DictationTextMode.polish.rawValue,
            SecondaryDictationShortcut.modeKey: DictationTextMode.clean.rawValue,
        ], forName: UserDefaults.argumentDomain)
        XCTAssertEqual(SecondaryDictationShortcut.mode(in: defaults), .literal)
    }

    func testSaveAndClearPreserveUnrelatedArgumentDomainOverrides() {
        let suite = ScratchDefaults("secondary-shortcut-save")
        defer { suite.remove() }
        let defaults = suite.defaults
        defaults.setVolatileDomain([
            SecondaryDictationShortcut.keyCodeKey: -1,
            SecondaryDictationShortcut.modifiersKey: 0,
            SecondaryDictationShortcut.labelKey: "invalid",
            "unrelatedPreference": "kept",
        ], forName: UserDefaults.argumentDomain)

        SecondaryDictationShortcut.save(validShortcut, to: defaults)
        XCTAssertEqual(SecondaryDictationShortcut.restore(from: defaults), validShortcut)
        XCTAssertEqual(defaults.string(forKey: "unrelatedPreference"), "kept")
        XCTAssertEqual(defaults.volatileDomain(forName: UserDefaults.argumentDomain).count, 1)

        SecondaryDictationShortcut.saveMode(.literal, to: defaults)
        XCTAssertEqual(SecondaryDictationShortcut.mode(in: defaults), .literal)
        SecondaryDictationShortcut.saveMode(.clean, to: defaults)
        XCTAssertEqual(SecondaryDictationShortcut.mode(in: defaults), .polish)

        defaults.setVolatileDomain([
            SecondaryDictationShortcut.keyCodeKey: Int(validShortcut.keyCode),
            "unrelatedPreference": "kept",
        ], forName: UserDefaults.argumentDomain)
        SecondaryDictationShortcut.clear(in: defaults)
        XCTAssertNil(SecondaryDictationShortcut.restore(from: defaults))
        XCTAssertEqual(defaults.string(forKey: "unrelatedPreference"), "kept")
        XCTAssertEqual(defaults.volatileDomain(forName: UserDefaults.argumentDomain).count, 1)

        // Temporary clear drops volatile overrides without erasing persisted values.
        SecondaryDictationShortcut.save(validShortcut, to: defaults)
        defaults.setVolatileDomain([
            SecondaryDictationShortcut.keyCodeKey: Int(kVK_ANSI_L),
            "unrelatedPreference": "kept",
        ], forName: UserDefaults.argumentDomain)
        SecondaryDictationShortcut.clear(in: defaults, temporary: true)
        XCTAssertEqual(SecondaryDictationShortcut.restore(from: defaults), validShortcut)
        XCTAssertEqual(defaults.string(forKey: "unrelatedPreference"), "kept")
        XCTAssertEqual(defaults.volatileDomain(forName: UserDefaults.argumentDomain).count, 1)
    }

    func testConflictChecksIgnoreDisplayLabelAndDisabledFixedShortcuts() {
        let primary = HotkeySetting.default
        let pasteLast = PasteLastShortcut.setting
        let rewrite = RewriteSelectionShortcut.setting

        let relabeledPrimary = HotkeySetting(keyCode: primary.keyCode, modifiers: primary.modifiers, label: "Other")
        XCTAssertTrue(SecondaryDictationShortcut.conflicts(
            setting: relabeledPrimary, primary: primary, pasteLast: nil, rewriteSelection: nil))

        XCTAssertFalse(SecondaryDictationShortcut.conflicts(
            setting: pasteLast, primary: primary, pasteLast: nil, rewriteSelection: nil))
        XCTAssertTrue(SecondaryDictationShortcut.conflicts(
            setting: pasteLast, primary: primary, pasteLast: pasteLast, rewriteSelection: nil))

        XCTAssertFalse(SecondaryDictationShortcut.conflicts(
            setting: rewrite, primary: primary, pasteLast: nil, rewriteSelection: nil))
        XCTAssertTrue(SecondaryDictationShortcut.conflicts(
            setting: rewrite, primary: primary, pasteLast: nil, rewriteSelection: rewrite))

        XCTAssertFalse(SecondaryDictationShortcut.conflicts(
            setting: validShortcut, primary: primary, pasteLast: pasteLast, rewriteSelection: rewrite))
    }
}
