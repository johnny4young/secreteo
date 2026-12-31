import DictationKit
import Foundation
import Polish
import SwiftUI

/// Lets a view outside Settings, such as the open dictation panel, follow a saved value.
@MainActor
@Observable
final class DictationPreferenceSignal {
    static let shared = DictationPreferenceSignal()
    var revision = 0
}

extension DictationFeature {
    /// A disposable launch runs under the real bundle identifier, so it writes only to its volatile domain.
    /// A real edit supersedes a startup override, or the next session would not read it.
    static func store(_ values: [String: Any], in defaults: UserDefaults, temporary: Bool) {
        var domain = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        for (key, value) in values {
            if temporary {
                domain[key] = value
            } else {
                defaults.set(value, forKey: key)
                domain.removeValue(forKey: key)
            }
        }
        defaults.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
        DictationPreferenceSignal.shared.revision += 1
    }

    var textSettings: DictationTextSettingsModel {
        if let textSettingsIfCreated { return textSettingsIfCreated }
        let model = DictationTextSettingsModel(defaults: defaults, temporary: usesTemporaryMeetingStore)
        textSettingsIfCreated = model
        return model
    }

    func store(_ values: [String: Any]) {
        Self.store(values, in: defaults, temporary: usesTemporaryMeetingStore)
        if (values[DictationEditLearning.defaultsKey] as? Bool) == false {
            controller.cancelEditLearning()
        }
        preferenceRevision += 1
    }

    var customVocabularyTerms: [String] {
        _ = preferenceRevision
        var seen = Set<String>()
        return DictationVocabularyNormalizer
            .parse(defaults.string(forKey: DictationController.vocabularyKey) ?? "")
            .filter { seen.insert($0.lowercased()).inserted }
    }

    var storedReplacements: [DictationReplacement]? {
        _ = preferenceRevision
        _ = settingsActivations
        return DictationTextPreferences.storedReplacements(in: defaults)
    }

    @discardableResult
    func updateReplacements(
        _ transform: ([DictationReplacement]) -> [DictationReplacement]?
    ) -> Bool {
        guard let existing = storedReplacements else {
            preferenceRevision += 1
            return false
        }
        guard let updated = transform(existing) else { return false }
        store([DictationController.replacementsKey: DictationTextRules.encode(updated)])
        return true
    }

    func resetReplacements() {
        // A list repaired while the notice was showing is readable again, so show it instead of erasing it.
        guard storedReplacements == nil else {
            preferenceRevision += 1
            return
        }
        store([DictationController.replacementsKey: "[]"])
    }

    var replacementRuleCount: Int {
        storedReplacements?.count ?? 0
    }

    func canLearnReplacement(heard: String, as replacement: String) -> Bool {
        guard let existing = storedReplacements else { return false }
        return DictationTextRules.learning(heard, as: replacement, into: existing) != nil
    }

    @discardableResult
    func learnReplacement(heard: String, as replacement: String) -> Bool {
        guard let existing = storedReplacements,
              let updated = DictationTextRules.learning(heard, as: replacement, into: existing) else { return false }
        var values: [String: Any] = [DictationController.replacementsKey: DictationTextRules.encode(updated)]
        let currentVocabulary = defaults.string(forKey: DictationController.vocabularyKey) ?? ""
        if let updatedVocabulary = DictationVocabularyNormalizer.mergingLearnedTerm(
            trigger: heard, replacement: replacement, into: currentVocabulary) {
            values[DictationController.vocabularyKey] = updatedVocabulary
        }
        store(values)
        return true
    }

    func preference<Value>(_ key: String, default fallback: Value) -> Binding<Value> {
        Binding(
            get: {
                _ = self.preferenceRevision
                return self.defaults.object(forKey: key) as? Value ?? fallback
            },
            set: { self.store([key: $0]) })
    }

    var pasteLastShortcutBinding: Binding<Bool> {
        Binding(
            get: {
                _ = self.preferenceRevision
                return self.defaults.bool(forKey: PasteLastShortcut.defaultsKey)
            },
            set: {
                self.store([PasteLastShortcut.defaultsKey: $0])
                self.syncPasteLastShortcut()
            })
    }

    var modelMemoryChoice: Binding<DictationModelMemory> {
        Binding(
            get: {
                _ = self.preferenceRevision
                return DictationModelMemory.current(in: self.defaults)
            },
            set: {
                self.store([
                    DictationModelMemory.key: $0.rawValue,
                    DictationPrewarmPolicy.defaultsKey: $0 == .alwaysReady
                ])
                self.modelMemoryChanged()
            })
    }

    var foundationModelsCapability: FoundationModelsCapability {
        .current(arguments: launchArguments)
    }

    func polishEngine(capability: FoundationModelsCapability) -> DictationPolishEngine {
        _ = preferenceRevision
        return DictationPolishEngine.current(in: defaults, capability: capability)
    }

    func polishEngineBinding(capability: FoundationModelsCapability) -> Binding<DictationPolishEngine> {
        Binding(
            get: { self.polishEngine(capability: capability) },
            set: {
                if $0 != .ollama { self.localServerLibrary.cancel() }
                self.store([DictationPolishEngine.defaultsKey: $0.rawValue])
            })
    }

    var polishOllamaModelBinding: Binding<String> {
        polishLocalServerModelBinding(for: .ollama)
    }

    var polishLocalServerPreset: LocalOpenAIServerPreset {
        _ = preferenceRevision
        return DictationPolishEngine.localServerPreset(in: defaults)
    }

    var polishLocalServerPresetBinding: Binding<LocalOpenAIServerPreset> {
        Binding(
            get: { self.polishLocalServerPreset },
            set: {
                if $0 == .ollama { self.localServerLibrary.cancel() }
                self.store([DictationPolishEngine.localServerPresetKey: $0.rawValue])
            })
    }

    var polishLocalServerCustomURL: String {
        _ = preferenceRevision
        return DictationPolishEngine.customLocalServerURLString(in: defaults)
    }

    func commitCustomLocalServerURL(_ raw: String) {
        let previous = DictationPolishEngine.customLocalServerURLString(in: defaults)
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            store([DictationPolishEngine.localServerCustomURLKey: ""])
            if previous.isEmpty {
                localServerLibrary.refresh(preset: .custom, endpoint: nil, using: environment.localServer)
            }
            return
        }
        // Clear any prior saved URL on rejected input so runtime routing matches the inline error state.
        guard case .success(let normalized) = LocalOpenAIServerCatalog.validateEndpoint(trimmed) else {
            store([DictationPolishEngine.localServerCustomURLKey: ""])
            if previous.isEmpty {
                localServerLibrary.refresh(preset: .custom, endpoint: nil, using: environment.localServer)
            }
            return
        }
        let normalizedString = normalized.absoluteString
        store([DictationPolishEngine.localServerCustomURLKey: normalizedString])
        if previous == normalizedString { refreshLocalServerModels() }
    }

    func polishLocalServerModelBinding(for preset: LocalOpenAIServerPreset) -> Binding<String> {
        let key = DictationPolishEngine.localServerModelKey(for: preset)
        return Binding(
            get: {
                _ = self.preferenceRevision
                return DictationPolishEngine.localServerModel(for: preset, in: self.defaults) ?? ""
            },
            set: { self.store([key: $0]) })
    }

    func refreshLocalServerModels() {
        let preset = polishLocalServerPreset
        guard preset != .ollama else {
            localServerLibrary.cancel()
            refreshOllamaModels()
            return
        }
        let endpoint = DictationPolishEngine.localServerEndpoint(for: preset, in: defaults)
        localServerLibrary.refresh(preset: preset, endpoint: endpoint, using: environment.localServer)
    }

    var panelSurfaceBinding: Binding<DictationPanelSurface> {
        Binding(
            get: {
                _ = self.preferenceRevision
                return DictationPanelSurface.current(in: self.defaults)
            },
            set: { self.store([DictationPanelSurface.defaultsKey: $0.rawValue]) })
    }

    func refreshOllamaModels() {
        ollamaLibrary.refresh(environment.ollama)
    }

    /// Selects the model once it is installed, unless another one was chosen during the download.
    func installOllamaModel(_ model: OllamaService.RecommendedModel) {
        let selection = polishOllamaModelBinding
        let previous = selection.wrappedValue
        ollamaLibrary.pull(model, from: environment.ollama) {
            if selection.wrappedValue == previous { selection.wrappedValue = model.name }
        }
    }

    var mouseButton: Int {
        _ = preferenceRevision
        return MouseButtonSetting.load(from: defaults)
    }

    func recordMouseButton(_ button: Int) {
        store([MouseButtonSetting.buttonKey: MouseButtonSetting.isEligible(button) ? button : MouseButtonSetting.off])
        triggersChanged(promptIfNeeded: true)
    }

    func recordShortcut(_ setting: HotkeySetting) {
        store([
            HotkeySetting.keyCodeKey: Int(setting.keyCode),
            HotkeySetting.modifiersKey: Int(setting.modifiers),
            HotkeySetting.labelKey: setting.label
        ])
        triggersChanged()
    }
}
