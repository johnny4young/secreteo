import Carbon.HIToolbox
import DictationKit
import Foundation
import XCTest

@testable import DictationSession

@MainActor
final class SecondaryDictationShortcutTests: XCTestCase {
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

    func testRemovingTheShortcutKeepsUnrelatedOverridesAndPersistedValuesOfADisposableLaunch() {
        let suite = ScratchDefaults("secondary-shortcut-remove")
        defer { suite.remove() }
        let defaults = suite.defaults
        let keys = SecondaryDictationShortcut.keys
        let persisted = HotkeySetting(
            keyCode: UInt32(kVK_ANSI_P), modifiers: UInt32(controlKey | optionKey | cmdKey), label: "⌃⌥⌘P")
        defaults.set(Int(persisted.keyCode), forKey: keys.keyCode)
        defaults.set(Int(persisted.modifiers), forKey: keys.modifiers)
        defaults.set(persisted.label, forKey: keys.label)
        defaults.setVolatileDomain(
            [keys.keyCode: Int(kVK_ANSI_L), "unrelatedPreference": "kept"], forName: UserDefaults.argumentDomain)

        DictationFeature.remove(keys.all, in: defaults, temporary: true)
        XCTAssertEqual(SecondaryDictationShortcut.restore(from: defaults), persisted)
        XCTAssertEqual(defaults.string(forKey: "unrelatedPreference"), "kept")

        DictationFeature.remove(keys.all, in: defaults, temporary: false)
        XCTAssertNil(SecondaryDictationShortcut.restore(from: defaults))
        XCTAssertEqual(defaults.string(forKey: "unrelatedPreference"), "kept")
    }
}
