import Foundation

extension DictationFeature {
    func refreshPortavozImport() {
        let found = PortavozPreferenceImport(portavoz: environment.portavozPreferences(), current: defaults)
        portavozImport = found.changes.isEmpty ? nil : found
    }

    func importPortavozPreferences() {
        guard let previewed = portavozImport else { return }
        // Re-evaluate against live defaults so edits made while the sheet was open are not overwritten,
        // and write only the settings the sheet listed.
        let latest = PortavozPreferenceImport(portavoz: environment.portavozPreferences(), current: defaults)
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
