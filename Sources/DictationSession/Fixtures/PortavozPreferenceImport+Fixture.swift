import DictationKit
import Foundation

extension PortavozPreferenceImport {
    /// Synthetic Portavoz settings for UI tests: three to import, a mode and an engine Secreteo already uses,
    /// and a shortcut that never imports.
    static var fixture: [String: Any] {
        [
            DictationController.languageKey: "es",
            DictationSoundCue.defaultsKey: true,
            DictationCompactIndicator.defaultsKey: true,
            DictationTextPreferences.modeKey: "clean",
            "dictationHotkeyKeyCode": 2,
            "dictationLiveSpeechEngine": LiveSpeechSelection.defaultEngine().rawValue
        ]
    }

    /// Synthetic Portavoz dictionary fixture for verifying non-destructive merge and limit notice in UI tests.
    static var vocabularyMergeFixture: [String: Any] {
        [
            DictationController.vocabularyKey: "Secreteo, Portavoz, Herdr, Gancho",
            DictationController.replacementsKey: DictationTextRules.encode([
                DictationReplacement(trigger: "kognosus", replacement: "Cognosos")
            ])
        ]
    }

    /// Synthetic Portavoz replacements fixture for verifying replacement overflow selection in UI tests.
    static var replacementsMergeFixture: [String: Any] {
        [
            DictationController.replacementsKey: DictationTextRules.encode([
                DictationReplacement(trigger: "kognosus", replacement: "Cognosos"),
                DictationReplacement(trigger: "portavos", replacement: "Portavoz"),
                DictationReplacement(trigger: "sekreteo", replacement: "Secreteo")
            ])
        ]
    }
}
