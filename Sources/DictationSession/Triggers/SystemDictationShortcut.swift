import CoreFoundation
import CoreGraphics
import Foundation

/// macOS Dictation's configured shortcut when it is active and uses a double-pressed modifier.
enum SystemDictationShortcut: Equatable, Sendable {
    case off
    case globeTwice
    case rightCommandTwice
    case eitherCommandTwice
    case other

    private static let symbolicHotKeysDomain = "com.apple.symbolichotkeys"
    private static let symbolicHotKeysKey = "AppleSymbolicHotKeys"
    private static let dictationDomain = "com.apple.assistant.support"
    private static let dictationEnabledKey = "Dictation Enabled"
    private static let dictationHotKeyID = "164"
    private static let dictationFnUsage = 3
    private static let noKeyEquivalent: UInt64 = 65_535
    private static let rightCommandDeviceBit: UInt64 = 0x10
    private static let commandSideBits: UInt64 = 0x18

    static func current() -> Self {
        let assistantDomain = dictationDomain as CFString
        CFPreferencesAppSynchronize(assistantDomain)
        let rawEnabled = CFPreferencesCopyAppValue(dictationEnabledKey as CFString, assistantDomain)
        let enabled = boolValue(of: rawEnabled) ?? false
        guard enabled else { return .off }
        let hotKeysDomain = symbolicHotKeysDomain as CFString
        CFPreferencesAppSynchronize(hotKeysDomain)
        let hotKeys = CFPreferencesCopyAppValue(symbolicHotKeysKey as CFString, hotKeysDomain) as? [String: Any]
        return parse(
            symbolicHotKeys: hotKeys,
            dictationEnabled: true,
            fnUsage: ModifierKeySetting.systemFnUsage())
    }

    static func parse(symbolicHotKeys: [String: Any]?, dictationEnabled: Bool, fnUsage: Int? = nil) -> Self {
        guard dictationEnabled else { return .off }
        // macOS can leave hotkey 164 absent or disabled when 🌐 starts Dictation via AppleFnUsageType.
        guard let entry = symbolicHotKeys?[dictationHotKeyID] as? [String: Any],
              boolValue(of: entry["enabled"]) == true
        else { return fnUsage == dictationFnUsage ? .globeTwice : .off }
        guard let value = entry["value"] as? [String: Any],
              // Second parameter in modifier entries is a UInt64 mask above Int.max, so keep `[Any]`.
              let parameters = value["parameters"] as? [Any]
        else { return .off }

        guard let type = value["type"] as? String else { return .off }
        switch type {
        case "modifier":
            guard let first = parameters.first, let mask = uint64Value(of: first), mask != 0 else { return .off }
            return classify(mask: mask)
        case "standard":
            guard parameters.count >= 3, let keyCode = uint64Value(of: parameters[1]) else { return .off }
            guard keyCode == noKeyEquivalent else { return .other }
            guard let mask = uint64Value(of: parameters[2]), mask != 0 else { return .off }
            return classify(mask: mask)
        default:
            return .other
        }
    }

    func collides(with key: ModifierKeySetting) -> Bool {
        switch self {
        case .globeTwice: key == .function
        case .rightCommandTwice, .eitherCommandTwice: key == .rightCommand
        case .off, .other: false
        }
    }

    private static func classify(mask: UInt64) -> Self {
        let modifierClasses = CGEventFlags([
            .maskCommand, .maskAlternate, .maskControl, .maskShift, .maskSecondaryFn, .maskAlphaShift
        ]).rawValue
        let classes = mask & modifierClasses
        if classes == CGEventFlags.maskSecondaryFn.rawValue { return .globeTwice }
        if classes == CGEventFlags.maskCommand.rawValue {
            let side = mask & commandSideBits
            if side == rightCommandDeviceBit { return .rightCommandTwice }
            if side == 0 { return .eitherCommandTwice }
            return .other
        }
        if mask == rightCommandDeviceBit { return .rightCommandTwice }
        return .other
    }

    private static func boolValue(of raw: Any?) -> Bool? {
        guard let number = raw as? NSNumber else { return nil }
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue }
        guard !CFNumberIsFloatType(number) else { return nil }
        return number.boolValue
    }

    private static func uint64Value(of raw: Any) -> UInt64? {
        guard let number = raw as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              !CFNumberIsFloatType(number)
        else { return nil }
        return UInt64(number.stringValue)
    }
}
