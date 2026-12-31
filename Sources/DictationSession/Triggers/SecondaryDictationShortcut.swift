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

    static func saveMode(_ mode: DictationTextMode, to defaults: UserDefaults) {
        let sanitized: DictationTextMode = allowedModes.contains(mode) ? mode : .polish
        defaults.set(sanitized.rawValue, forKey: modeKey)
        var overrides = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        overrides.removeValue(forKey: modeKey)
        defaults.setVolatileDomain(overrides, forName: UserDefaults.argumentDomain)
    }

    static func restore(from defaults: UserDefaults) -> HotkeySetting? {
        HotkeySetting.restoreStored(from: defaults, keys: keys).setting
    }

    static func save(_ setting: HotkeySetting, to defaults: UserDefaults) {
        setting.save(to: defaults, keys: keys)
    }

    static func clear(in defaults: UserDefaults, temporary: Bool = false) {
        HotkeySetting.clear(in: defaults, keys: keys, temporary: temporary)
    }

    static func conflicts(
        setting: HotkeySetting,
        primary: HotkeySetting,
        pasteLast: HotkeySetting?,
        rewriteSelection: HotkeySetting?
    ) -> Bool {
        let active = [primary, pasteLast, rewriteSelection].compactMap { $0 }
        return active.contains { $0.keyCode == setting.keyCode && $0.modifiers == setting.modifiers }
    }
}
