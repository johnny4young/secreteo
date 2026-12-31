import AppKit
import Carbon.HIToolbox

/// The dictation hotkey as stored settings: Carbon key code + Carbon
/// modifier mask + a display label. Pure and testable; the recorder UI writes it,
/// `DictationController` reads it.
struct HotkeySetting: Equatable {
    struct KeySet: Equatable {
        let keyCode: String
        let modifiers: String
        let label: String

        var all: [String] { [keyCode, modifiers, label] }

        static let primary = KeySet(
            keyCode: HotkeySetting.keyCodeKey,
            modifiers: HotkeySetting.modifiersKey,
            label: HotkeySetting.labelKey)
    }

    static let keyCodeKey = "dictationHotkeyKeyCode"
    static let modifiersKey = "dictationHotkeyModifiers"
    static let labelKey = "dictationHotkeyLabel"

    var keyCode: UInt32
    /// Carbon mask (cmdKey/optionKey/controlKey/shiftKey).
    var modifiers: UInt32
    var label: String

    static let `default` = HotkeySetting(
        keyCode: UInt32(kVK_ANSI_D),
        modifiers: UInt32(controlKey | optionKey | cmdKey),
        label: "⌃⌥⌘D")

    static func load(from defaults: UserDefaults = .standard) -> HotkeySetting {
        restore(from: defaults).setting
    }

    static func restore(from defaults: UserDefaults = .standard) -> (setting: HotkeySetting, usedFallback: Bool) {
        let restored = restoreStored(from: defaults, keys: .primary)
        return (restored.setting ?? .default, restored.usedFallback)
    }

    static func restoreStored(
        from defaults: UserDefaults, keys: KeySet
    ) -> (setting: HotkeySetting?, usedFallback: Bool) {
        guard keys.all.contains(where: { defaults.object(forKey: $0) != nil }) else {
            return (nil, false)
        }
        let allowedModifiers = UInt32(cmdKey | optionKey | controlKey | shiftKey)
        guard let code = storedUInt32(defaults.object(forKey: keys.keyCode)),
              code <= UInt32(UInt16.max),
              let modifiers = storedUInt32(defaults.object(forKey: keys.modifiers)),
              modifiers & ~allowedModifiers == 0,
              modifiers & UInt32(cmdKey | optionKey) != 0,
              let storedLabel = defaults.object(forKey: keys.label) as? String, storedLabel.count <= 64,
              let label = displayLabel(keyCode: code, modifiers: modifiers, storedLabel: storedLabel)
        else { return (nil, true) }
        return (HotkeySetting(keyCode: code, modifiers: modifiers, label: label), false)
    }

    private static func storedUInt32(_ value: Any?) -> UInt32? {
        // UserDefaults.integer coerces malformed types and truncates fractions;
        // UInt32(integer) then traps for negative or oversized persisted values.
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID()
        else { return nil }
        return UInt32(number.stringValue)
    }

    func save(to defaults: UserDefaults = .standard, keys: KeySet = .primary) {
        defaults.set(Int(keyCode), forKey: keys.keyCode)
        defaults.set(Int(modifiers), forKey: keys.modifiers)
        defaults.set(label, forKey: keys.label)
        // A deliberate edit supersedes startup overrides for this setting.
        // Keep unrelated command-line/volatile values and their precedence.
        var overrides = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        for key in keys.all {
            overrides.removeValue(forKey: key)
        }
        defaults.setVolatileDomain(overrides, forName: UserDefaults.argumentDomain)
    }

    static func clear(in defaults: UserDefaults = .standard, keys: KeySet, temporary: Bool = false) {
        if !temporary {
            for key in keys.all {
                defaults.removeObject(forKey: key)
            }
        }
        var overrides = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        for key in keys.all {
            overrides.removeValue(forKey: key)
        }
        defaults.setVolatileDomain(overrides, forName: UserDefaults.argumentDomain)
    }

    /// Builds a setting from a captured key event. nil when the combo has
    /// no command/option modifier — a bare letter as a GLOBAL hotkey would
    /// hijack normal typing everywhere.
    static func from(event: NSEvent) -> HotkeySetting? {
        let flags = event.modifierFlags
        guard flags.contains(.command) || flags.contains(.option) else { return nil }
        var carbon: UInt32 = 0
        if flags.contains(.control) { carbon |= UInt32(controlKey) }
        if flags.contains(.option) { carbon |= UInt32(optionKey) }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }
        let code = UInt32(event.keyCode)
        let key = specialKeyLabel(code) ?? event.charactersIgnoringModifiers?.uppercased() ?? "?"
        let candidate = modifierLabel(carbon) + key
        guard let label = displayLabel(keyCode: code, modifiers: carbon, storedLabel: candidate) else { return nil }
        return HotkeySetting(keyCode: code, modifiers: carbon, label: label)
    }
}
