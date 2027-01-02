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

    private var wantedSecondaryShortcut: HotkeySetting? {
        guard !isRecordingShortcut, dictationTriggersMayArm, defaults.bool(forKey: DictationController.defaultsKey)
        else { return nil }
        return SecondaryDictationShortcut.restore(from: defaults)
    }

    /// A shortcut that stays the same is left alone, so a held key keeps its release.
    func releaseStaleSecondaryShortcut() {
        guard let current = secondaryShortcutRegistration else { return }
        if let wanted = wantedSecondaryShortcut, wanted == current.setting,
           !secondaryShortcutConflicts(with: wanted) { return }
        current.hotkey.unregister()
        secondaryShortcutRegistration = nil
        controller.retireOneShotTrigger()
    }

    func syncSecondaryShortcut() {
        guard let setting = wantedSecondaryShortcut else {
            secondaryShortcutIsUnavailable = false
            return
        }
        // Check local shortcut conflicts before the Carbon registrar so disposable runs report them too.
        guard !secondaryShortcutConflicts(with: setting) else {
            secondaryShortcutIsUnavailable = true
            return
        }
        guard secondaryShortcutRegistration == nil, let fixedShortcutRegistrar else {
            secondaryShortcutIsUnavailable = false
            return
        }
        secondaryShortcutRegistration = fixedShortcutRegistrar(
            setting,
            { [weak self] in self?.secondaryShortcutPressed() },
            { [weak self] in
                self?.controller.handleSecondaryHotkeyRelease(atUptime: ProcessInfo.processInfo.systemUptime)
            }
        ).map { (setting, $0) }
        secondaryShortcutIsUnavailable = secondaryShortcutRegistration == nil
    }

    private func secondaryShortcutPressed() {
        // A rewrite waiting for "Say how" takes dictation as its instruction, which has no mode to force.
        guard controller.isActive || !selectionRewrite.capturesInstruction else { return }
        controller.handleSecondaryHotkeyPress(
            using: makeDictationSessionDependencies(),
            mode: SecondaryDictationShortcut.mode(in: defaults),
            atUptime: ProcessInfo.processInfo.systemUptime)
    }
}
