import DictationKit
import Foundation
import SwiftUI

extension DictationFeature {
    var secondaryShortcut: HotkeySetting? {
        _ = preferenceRevision
        return SecondaryDictationShortcut.restore(from: defaults)
    }

    var secondaryShortcutMode: DictationTextMode {
        _ = preferenceRevision
        return SecondaryDictationShortcut.mode(in: defaults)
    }

    var secondaryShortcutModeBinding: Binding<DictationTextMode> {
        Binding(
            get: { self.secondaryShortcutMode },
            set: {
                let sanitized = SecondaryDictationShortcut.allowedModes.contains($0) ? $0 : .polish
                self.store([SecondaryDictationShortcut.modeKey: sanitized.rawValue])
                self.triggersChanged()
            })
    }

    func recordSecondaryShortcut(_ setting: HotkeySetting) {
        store([
            SecondaryDictationShortcut.keyCodeKey: Int(setting.keyCode),
            SecondaryDictationShortcut.modifiersKey: Int(setting.modifiers),
            SecondaryDictationShortcut.labelKey: setting.label
        ])
        triggersChanged()
    }

    func clearSecondaryShortcut() {
        var domain = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        for key in SecondaryDictationShortcut.keys.all {
            if !usesTemporaryMeetingStore { defaults.removeObject(forKey: key) }
            domain.removeValue(forKey: key)
        }
        defaults.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
        DictationPreferenceSignal.shared.revision += 1
        preferenceRevision += 1
        triggersChanged()
    }

    func secondaryShortcutConflicts(with setting: HotkeySetting) -> Bool {
        let primary = HotkeySetting.restore(from: defaults).setting
        let pasteLast = defaults.bool(forKey: PasteLastShortcut.defaultsKey) ? PasteLastShortcut.setting : nil
        let rewrite = defaults.bool(forKey: RewriteSelectionShortcut.defaultsKey)
            ? RewriteSelectionShortcut.setting : nil
        return SecondaryDictationShortcut.conflicts(
            setting: setting, primary: primary, pasteLast: pasteLast, rewriteSelection: rewrite)
    }

    func syncSecondaryShortcut() {
        secondaryShortcutRegistration?.unregister()
        secondaryShortcutRegistration = nil
        let wanted = !isRecordingShortcut && dictationTriggersMayArm
            && defaults.bool(forKey: DictationController.defaultsKey)
        guard wanted, let setting = SecondaryDictationShortcut.restore(from: defaults) else {
            secondaryShortcutIsUnavailable = false
            return
        }
        // Check local shortcut conflicts before the Carbon registrar so disposable runs report them too.
        guard !secondaryShortcutConflicts(with: setting) else {
            secondaryShortcutIsUnavailable = true
            return
        }
        guard let fixedShortcutRegistrar else {
            secondaryShortcutIsUnavailable = false
            return
        }
        let mode = SecondaryDictationShortcut.mode(in: defaults)
        secondaryShortcutRegistration = fixedShortcutRegistrar(
            setting,
            { [weak self] in
                guard let self else { return }
                self.controller.handleSecondaryHotkeyPress(
                    using: self.makeDictationSessionDependencies(capturesInstruction: false),
                    mode: mode,
                    atUptime: ProcessInfo.processInfo.systemUptime)
            },
            { [weak self] in
                self?.controller.handleSecondaryHotkeyRelease(atUptime: ProcessInfo.processInfo.systemUptime)
            })
        secondaryShortcutIsUnavailable = secondaryShortcutRegistration == nil
    }
}
