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
        _ = textSettings.globalMode
        return SecondaryDictationShortcut.mode(in: defaults)
    }

    var secondaryShortcutModeBinding: Binding<DictationTextMode> {
        Binding(
            get: { self.secondaryShortcutMode },
            set: {
                let sanitized = SecondaryDictationShortcut.allowedModes.contains($0) ? $0 : .polish
                self.store([SecondaryDictationShortcut.modeKey: sanitized.rawValue])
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
        SecondaryDictationShortcut.clear(in: defaults, temporary: usesTemporaryMeetingStore)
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
        secondaryShortcutRegistration = fixedShortcutRegistrar(
            setting,
            { [weak self] in
                guard let self else { return }
                self.controller.handleSecondaryHotkeyPress(
                    using: self.makeDictationSessionDependencies(capturesInstruction: false),
                    mode: SecondaryDictationShortcut.mode(in: self.defaults),
                    atUptime: ProcessInfo.processInfo.systemUptime)
            },
            { [weak self] in
                self?.controller.handleSecondaryHotkeyRelease(atUptime: ProcessInfo.processInfo.systemUptime)
            })
        secondaryShortcutIsUnavailable = secondaryShortcutRegistration == nil
    }
}
