import DictationKit
import Foundation

extension DictationFeature {
    /// A full or unreadable list alone is offered only while dictation is on, because the Text tab needs it.
    var offersPortavozImport: Bool {
        guard let portavozImport else { return false }
        return !portavozImport.changes.isEmpty || isEnabled
    }

    func refreshPortavozImport() {
        let found = PortavozPreferenceImport(portavoz: environment.portavozPreferences(), current: defaults)
        portavozImport = found.changes.isEmpty && !found.skipped.needsDictionaryEdit ? nil : found
    }

    /// Without `entries`, takes every new dictionary entry of the offer that fits.
    func importPortavozPreferences(entries: PortavozPreferenceImport.DictionaryEntries? = nil) {
        guard let previewed = portavozImport else { return }
        // Re-evaluate against live defaults so edits made while the sheet was open are not overwritten,
        // and write only the settings the sheet listed. Portavoz may have changed its dictionary since.
        let entries = entries ?? .init(
            vocabulary: previewed.dictionary.newVocabulary, replacements: previewed.dictionary.newReplacements)
        var portavoz = environment.portavozPreferences()
        portavoz[DictationController.vocabularyKey] = entries.vocabulary.joined(separator: ", ")
        portavoz[DictationController.replacementsKey] = DictationTextRules.encode(entries.replacements)
        let latest = PortavozPreferenceImport(portavoz: portavoz, current: defaults)
        var values = latest.values.filter { previewed.values[$0.key] != nil }
        guard !values.isEmpty else {
            refreshPortavozImport()
            return
        }
        if values[DictationController.languageKey] != nil {
            values[Self.languageBeforeAppleSpeechKey] = ""
        }
        store(values)
        textSettingsIfCreated?.reload()
        if values[LiveSpeechSelection.dictationKey] != nil { speechEngineChanged() }
        modelMemoryChanged()
        refreshPortavozImport()
    }
}
