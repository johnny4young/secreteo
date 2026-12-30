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
            set: { self.store([DictationPolishEngine.defaultsKey: $0.rawValue]) })
    }

    var polishOllamaModelBinding: Binding<String> {
        Binding(
            get: {
                _ = self.preferenceRevision
                return DictationPolishEngine.ollamaModel(in: self.defaults) ?? ""
            },
            set: { self.store([DictationPolishEngine.ollamaModelKey: $0]) })
    }

    var panelSurfaceBinding: Binding<DictationPanelSurface> {
        Binding(
            get: {
                _ = self.preferenceRevision
                return DictationPanelSurface.current(in: self.defaults)
            },
            set: { self.store([DictationPanelSurface.defaultsKey: $0.rawValue]) })
    }

    /// A disposable launch never asks a real Ollama, so its tests see the same Mac everywhere.
    func ollamaModels() async -> [OllamaService.Model]? {
        guard usesTemporaryMeetingStore else { return try? await OllamaService.models() }
        let pulled = disposablePulledOllamaModels.map {
            OllamaService.Model(name: $0, parameterSize: "", bytes: 0)
        }
        if launchArguments.contains("-seed-ollama-empty") { return pulled }
        if launchArguments.contains("-seed-ollama-embeddings-only") {
            let embeddings = [
                OllamaService.Model(
                    name: "embeddinggemma:latest", parameterSize: "308M", bytes: 621_000_000, isEmbeddingOnly: true),
                OllamaService.Model(
                    name: "qwen3-embedding:0.6b", parameterSize: "0.6B", bytes: 639_000_000, isEmbeddingOnly: true)
            ]
            return embeddings + pulled
        }
        let cloud = OllamaService.Model(name: "gemma4:cloud", parameterSize: "", bytes: 0, isRemote: true)
        if launchArguments.contains("-seed-ollama-cloud-only") { return [cloud] + pulled }
        let local = [
            OllamaService.Model(name: "llama3.2:3b", parameterSize: "3.2B", bytes: 2_019_393_189),
            OllamaService.Model(name: "qwen3:8b", parameterSize: "8.2B", bytes: 5_225_376_047)
        ]
        if launchArguments.contains("-seed-ollama-cloud-models") { return local + [cloud] + pulled }
        return launchArguments.contains("-seed-ollama-models") ? local + pulled : nil
    }

    var ollamaInstallationState: OllamaService.InstallationState {
        environment.ollamaInstallation()
    }

    func openOllama() {
        environment.openOllama()
    }

    func openOllamaDownload() {
        environment.openOllamaDownload()
    }

    func pullOllamaModel(
        _ model: String,
        onProgress: @escaping @Sendable (OllamaService.PullProgress) async -> Void
    ) async throws {
        if usesTemporaryMeetingStore {
            if launchArguments.contains("-seed-ollama-pull-fails") {
                throw PolishProviderError.providerFailed("pull failed")
            }
            await onProgress(OllamaService.PullProgress(status: "pulling", completedBytes: 50, totalBytes: 100))
            await onProgress(OllamaService.PullProgress(status: "success", completedBytes: 100, totalBytes: 100))
            if !disposablePulledOllamaModels.contains(model) {
                disposablePulledOllamaModels.append(model)
            }
            return
        }
        try await environment.pullOllamaModel(model, onProgress)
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
