import Foundation

extension DictationFeature {
    func refreshPortavozImport() {
        let found = PortavozPreferenceImport(portavoz: environment.portavozPreferences(), current: defaults)
        portavozImport = found.changes.isEmpty ? nil : found
    }

    func importPortavozPreferences() {
        // Re-evaluate against live defaults so edits made while the sheet was open are not overwritten.
        let latest = PortavozPreferenceImport(portavoz: environment.portavozPreferences(), current: defaults)
        guard !latest.changes.isEmpty else {
            portavozImport = nil
            return
        }
        store(latest.values)
        textSettingsIfCreated?.reload()
        if latest.values[LiveSpeechSelection.dictationKey] != nil { speechEngineChanged() }
        modelMemoryChanged()
        refreshPortavozImport()
    }
}
