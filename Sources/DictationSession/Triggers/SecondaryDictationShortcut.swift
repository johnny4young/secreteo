import DictationKit
import Foundation

/// Optional secondary shortcut that forces one dictation into Polish or Literal mode.
enum SecondaryDictationShortcut {
    static let keyCodeKey = "secondaryDictationHotkeyKeyCode"
    static let modifiersKey = "secondaryDictationHotkeyModifiers"
    static let labelKey = "secondaryDictationHotkeyLabel"
    static let modeKey = "secondaryDictationModeOverride"
    static let keys = HotkeySetting.KeySet(keyCode: keyCodeKey, modifiers: modifiersKey, label: labelKey)
    static let allowedModes: [DictationTextMode] = [.polish, .literal]

    @MainActor
    static func defaultMode(in defaults: UserDefaults) -> DictationTextMode {
        DictationTextPreferences.globalMode(in: defaults) == .polish ? .literal : .polish
    }

    @MainActor
    static func mode(in defaults: UserDefaults) -> DictationTextMode {
        guard let raw = defaults.string(forKey: modeKey),
              let stored = DictationTextMode(rawValue: raw),
              allowedModes.contains(stored)
        else { return defaultMode(in: defaults) }
        return stored
    }

    static func restore(from defaults: UserDefaults) -> HotkeySetting? {
        HotkeySetting.restoreStored(from: defaults, keys: keys).setting
    }
}
