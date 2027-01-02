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
            set: { self.store([SecondaryDictationShortcut.modeKey: $0.rawValue]) })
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
        Self.remove(SecondaryDictationShortcut.keys.all, in: defaults, temporary: usesTemporaryMeetingStore)
        preferenceRevision += 1
        triggersChanged()
    }

    private func secondaryShortcutConflicts(with setting: HotkeySetting) -> Bool {
        var taken = [HotkeySetting.restore(from: defaults).setting]
        if defaults.bool(forKey: PasteLastShortcut.defaultsKey) { taken.append(PasteLastShortcut.setting) }
        if defaults.bool(forKey: RewriteSelectionShortcut.defaultsKey) {
            taken.append(RewriteSelectionShortcut.setting)
        }
        return taken.contains { $0.keyCode == setting.keyCode && $0.modifiers == setting.modifiers }
    }

    func syncSecondaryShortcut() {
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
