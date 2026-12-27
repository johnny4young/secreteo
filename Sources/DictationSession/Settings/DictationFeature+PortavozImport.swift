import DictationKit
import Foundation

extension DictationFeature {
    /// A full list alone is offered only while dictation is on, because the Text tab that makes room needs it.
    var offersPortavozImport: Bool {
        guard let portavozImport else { return false }
        return !portavozImport.changes.isEmpty || isEnabled
    }

    func refreshPortavozImport() {
        let found = PortavozPreferenceImport(portavoz: environment.portavozPreferences(), current: defaults)
        portavozImport = found.changes.isEmpty && !found.skipped.hitsLimit ? nil : found
    }

    func importPortavozPreferences(selection: DictationDictionaryMerge.Selection? = nil) {
        guard let previewed = portavozImport else { return }
        // Re-evaluate against live defaults so edits made while the sheet was open are not overwritten,
        // and write only the settings the sheet listed.
        let latest = PortavozPreferenceImport(
            portavoz: environment.portavozPreferences(), current: defaults, selection: selection)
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
