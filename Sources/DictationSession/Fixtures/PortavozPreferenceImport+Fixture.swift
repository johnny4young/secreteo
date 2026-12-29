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
                DictationReplacement(trigger: "kognosus", replacement: "Cognosos"),
                DictationReplacement(trigger: "portavos", replacement: "Portavoz"),
                DictationReplacement(trigger: "sekreteo", replacement: "Secreteo")
            ])
        ]
    }

    /// One synthetic Polish recipe.
    static var recipesFixture: [String: Any] {
        let recipe = DictationRecipe(id: "custom-1", name: "Standup", instruction: "Write it as a standup note.")
        return [DictationTextPreferences.recipesKey: (try? DictationTextPreferences.encodeRecipes([recipe])) ?? "[]"]
    }
}
