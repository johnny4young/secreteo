import Foundation
import XCTest

@testable import DictationSession

final class SystemDictationShortcutTests: XCTestCase {
    /// Real `AppleSymbolicHotKeys.164` XML dumps captured from macOS Keyboard › Dictation.
    private static let offXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>enabled</key><false/>
            <key>value</key>
            <dict>
                <key>parameters</key>
                <array><integer>65535</integer><integer>65535</integer><integer>0</integer></array>
                <key>type</key><string>standard</string>
            </dict>
        </dict>
        </plist>
        """

    private static let globeTwiceXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>enabled</key><true/>
            <key>value</key>
            <dict>
                <key>parameters</key>
                <array><integer>8388608</integer><integer>4286578687</integer></array>
                <key>type</key><string>modifier</string>
            </dict>
        </dict>
        </plist>
        """

    private static let controlTwiceXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>enabled</key><true/>
            <key>value</key>
            <dict>
                <key>parameters</key>
                <array><integer>262144</integer><integer>18446744073709289471</integer></array>
                <key>type</key><string>modifier</string>
            </dict>
        </dict>
        </plist>
        """

    private static let rightCommandTwiceXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>enabled</key><true/>
            <key>value</key>
            <dict>
                <key>parameters</key>
                <array><integer>1048592</integer><integer>18446744073708503023</integer></array>
                <key>type</key><string>modifier</string>
            </dict>
        </dict>
        </plist>
        """

    private static let leftCommandTwiceXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>enabled</key><true/>
            <key>value</key>
            <dict>
                <key>parameters</key>
                <array><integer>1048584</integer><integer>18446744073708503031</integer></array>
                <key>type</key><string>modifier</string>
            </dict>
        </dict>
        </plist>
        """

    private static let eitherCommandTwiceXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>enabled</key><true/>
            <key>value</key>
            <dict>
                <key>parameters</key>
                <array><integer>1048576</integer><integer>18446744073708503039</integer></array>
                <key>type</key><string>modifier</string>
            </dict>
        </dict>
        </plist>
        """

    private static let customComboXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>enabled</key><true/>
            <key>value</key>
            <dict>
                <key>parameters</key>
                <array><integer>32</integer><integer>49</integer><integer>786432</integer></array>
                <key>type</key><string>standard</string>
            </dict>
        </dict>
        </plist>
        """

    private func symbolicHotKeys(entry164XML xml: String) throws -> [String: Any] {
        let data = Data(xml.utf8)
        let entry = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        return ["164": entry]
    }

    func testRealPlistDumpsParseAndCollideWithMatchingModifiersOnly() throws {
        let globe = SystemDictationShortcut.parse(
            symbolicHotKeys: try symbolicHotKeys(entry164XML: Self.globeTwiceXML), dictationEnabled: true)
        XCTAssertEqual(globe, .globeTwice)
        XCTAssertTrue(globe.collides(with: .function))
        XCTAssertFalse(globe.collides(with: .rightCommand))
        XCTAssertFalse(globe.collides(with: .rightOption))
        XCTAssertFalse(globe.collides(with: .off))

        let rightCommand = SystemDictationShortcut.parse(
            symbolicHotKeys: try symbolicHotKeys(entry164XML: Self.rightCommandTwiceXML), dictationEnabled: true)
        XCTAssertEqual(rightCommand, .rightCommandTwice)
        XCTAssertTrue(rightCommand.collides(with: .rightCommand))
        XCTAssertFalse(rightCommand.collides(with: .function))
        XCTAssertFalse(rightCommand.collides(with: .rightOption))

        let eitherCommand = SystemDictationShortcut.parse(
            symbolicHotKeys: try symbolicHotKeys(entry164XML: Self.eitherCommandTwiceXML), dictationEnabled: true)
        XCTAssertEqual(eitherCommand, .eitherCommandTwice)
        XCTAssertTrue(eitherCommand.collides(with: .rightCommand))
        XCTAssertFalse(eitherCommand.collides(with: .function))
        XCTAssertFalse(eitherCommand.collides(with: .rightOption))

        for nonCollidingXML in [Self.leftCommandTwiceXML, Self.controlTwiceXML, Self.customComboXML] {
            let parsed = SystemDictationShortcut.parse(
                symbolicHotKeys: try symbolicHotKeys(entry164XML: nonCollidingXML), dictationEnabled: true)
            XCTAssertEqual(parsed, .other)
            for key in ModifierKeySetting.allCases {
                XCTAssertFalse(parsed.collides(with: key), "\(key)")
            }
        }
    }

    func testDisabledDictationMissingEntryAndIntegerEnabledFlag() throws {
        let disabledShortcut = SystemDictationShortcut.parse(
            symbolicHotKeys: try symbolicHotKeys(entry164XML: Self.offXML), dictationEnabled: true)
        XCTAssertEqual(disabledShortcut, .off)

        let dictationOff = SystemDictationShortcut.parse(
            symbolicHotKeys: try symbolicHotKeys(entry164XML: Self.rightCommandTwiceXML), dictationEnabled: false)
        XCTAssertEqual(dictationOff, .off, "active shortcut with macOS Dictation disabled must not warn")

        XCTAssertEqual(SystemDictationShortcut.parse(symbolicHotKeys: nil, dictationEnabled: true), .off)
        XCTAssertEqual(SystemDictationShortcut.parse(symbolicHotKeys: [:], dictationEnabled: true), .off)

        let integerEnabled: [String: Any] = [
            "164": [
                "enabled": NSNumber(value: 1),
                "value": [
                    "type": "modifier",
                    "parameters": [NSNumber(value: 1_048_592), NSNumber(value: UInt64(18_446_744_073_708_503_023))]
                ]
            ]
        ]
        XCTAssertEqual(
            SystemDictationShortcut.parse(symbolicHotKeys: integerEnabled, dictationEnabled: true),
            .rightCommandTwice)

        let standardModifierOnly: [String: Any] = [
            "164": [
                "enabled": true,
                "value": [
                    "type": "standard",
                    "parameters": [65_535, 65_535, 1_048_592]
                ]
            ]
        ]
        XCTAssertEqual(
            SystemDictationShortcut.parse(symbolicHotKeys: standardModifierOnly, dictationEnabled: true),
            .rightCommandTwice)

        for malformed in [
            ["type": "modifier", "parameters": [true, 0]],
            ["type": "modifier", "parameters": [8_388_608.5, 0]],
            ["type": "modifier", "parameters": [-1, 0]],
            ["type": "standard", "parameters": [65_535, 65_535.9, 1_048_592]],
            ["parameters": [8_388_608, 0]]
        ] as [[String: Any]] {
            let hotKeys: [String: Any] = ["164": ["enabled": true, "value": malformed]]
            XCTAssertEqual(SystemDictationShortcut.parse(symbolicHotKeys: hotKeys, dictationEnabled: true), .off)
        }

        let bothCommandSideBits: [String: Any] = [
            "164": [
                "enabled": true,
                "value": ["type": "modifier", "parameters": [0x10_0018, 0]]
            ]
        ]
        XCTAssertEqual(
            SystemDictationShortcut.parse(symbolicHotKeys: bothCommandSideBits, dictationEnabled: true),
            .other)
    }

    func testDictationFnUsageFallbackWhenHotKey164IsInactive() throws {
        let offEntry = try symbolicHotKeys(entry164XML: Self.offXML)
        let disabledWithFnDictation = SystemDictationShortcut.parse(
            symbolicHotKeys: offEntry, dictationEnabled: true, fnUsage: 3)
        XCTAssertEqual(disabledWithFnDictation, .globeTwice)
        XCTAssertTrue(disabledWithFnDictation.collides(with: .function))
        XCTAssertFalse(disabledWithFnDictation.collides(with: .rightCommand))
        XCTAssertFalse(disabledWithFnDictation.collides(with: .rightOption))
        XCTAssertFalse(disabledWithFnDictation.collides(with: .off))

        for missingHotKeys in [nil, [:] as [String: Any]] {
            XCTAssertEqual(
                SystemDictationShortcut.parse(
                    symbolicHotKeys: missingHotKeys, dictationEnabled: true, fnUsage: 3),
                .globeTwice)
            XCTAssertEqual(
                SystemDictationShortcut.parse(
                    symbolicHotKeys: missingHotKeys, dictationEnabled: false, fnUsage: 3),
                .off)
        }
        XCTAssertEqual(
            SystemDictationShortcut.parse(symbolicHotKeys: offEntry, dictationEnabled: false, fnUsage: 3),
            .off)

        for nonDictationFnUsage in [nil, 0, 1, 2, 4] as [Int?] {
            XCTAssertEqual(
                SystemDictationShortcut.parse(
                    symbolicHotKeys: offEntry, dictationEnabled: true, fnUsage: nonDictationFnUsage),
                .off)
            XCTAssertEqual(
                SystemDictationShortcut.parse(
                    symbolicHotKeys: nil, dictationEnabled: true, fnUsage: nonDictationFnUsage),
                .off)
        }

        let explicitRightCommand = SystemDictationShortcut.parse(
            symbolicHotKeys: try symbolicHotKeys(entry164XML: Self.rightCommandTwiceXML),
            dictationEnabled: true,
            fnUsage: 3)
        XCTAssertEqual(explicitRightCommand, .rightCommandTwice)

        let explicitEitherCommand = SystemDictationShortcut.parse(
            symbolicHotKeys: try symbolicHotKeys(entry164XML: Self.eitherCommandTwiceXML),
            dictationEnabled: true,
            fnUsage: 3)
        XCTAssertEqual(explicitEitherCommand, .eitherCommandTwice)

        let explicitCombo = SystemDictationShortcut.parse(
            symbolicHotKeys: try symbolicHotKeys(entry164XML: Self.customComboXML),
            dictationEnabled: true,
            fnUsage: 3)
        XCTAssertEqual(explicitCombo, .other)

        let enabledMalformed: [String: Any] = [
            "164": ["enabled": true, "value": ["type": "modifier", "parameters": [true, 0]]]
        ]
        XCTAssertEqual(
            SystemDictationShortcut.parse(
                symbolicHotKeys: enabledMalformed, dictationEnabled: true, fnUsage: 3),
            .off)
    }
}
