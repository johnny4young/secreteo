import LiveSpeech
import LocalModelStore
import SwiftUI

extension DictationFeature {
    var speechEngine: LiveSpeechSelection {
        _ = preferenceRevision
        return LiveSpeechSelection.dictation(defaults: defaults)
    }

    var speechEngineBinding: Binding<LiveSpeechSelection> {
        Binding(
            get: { self.speechEngine },
            set: {
                self.store([LiveSpeechSelection.dictationKey: $0.rawValue])
                self.speechEngineChanged()
            })
    }

    var speechModelIsRequired: Bool { speechEngine != .appleSpeech }

    /// Apple Speech still runs the speech gate and auto-stop on the detector.
    var requiredModels: [DictationModels.Part] {
        speechModelIsRequired ? DictationModels.Part.required : [.speechDetector]
    }

    /// What dictation keeps a claim on: nothing while it is off, so a removal stays removed.
    var modelsInUse: [DictationModels.Part] {
        guard isEnabled else { return [] }
        return requiredModels + (speechEngine == .parakeetUltra ? [.speechUltra] : [])
    }

    /// Apple Speech requires a concrete locale rather than Auto.
    static func preferredConcreteLanguage(locale: Locale = AppLanguage.current.locale) -> String {
        locale.language.languageCode?.identifier == "es" ? "es" : "en"
    }

    var dictationLanguageBinding: Binding<String> {
        Binding(
            get: {
                _ = self.preferenceRevision
                let stored = self.defaults.string(forKey: DictationController.languageKey) ?? "auto"
                if self.speechEngine == .appleSpeech {
                    return LiveSpeechSelection.dictationLanguages.contains(stored)
                        ? stored : Self.preferredConcreteLanguage()
                }
                if stored == "auto" || LiveSpeechSelection.dictationLanguages.contains(stored) {
                    return stored
                }
                return "auto"
            },
            set: { self.store([DictationController.languageKey: $0, Self.languageBeforeAppleSpeechKey: ""]) })
    }

    /// The choice Apple Speech replaced, restored on the way back unless the person picked another.
    static let languageBeforeAppleSpeechKey = "dictationLanguageBeforeAppleSpeech"

    func coerceAppleSpeechLanguageIfNeeded() {
        let stored = defaults.string(forKey: DictationController.languageKey) ?? "auto"
        guard speechEngine == .appleSpeech else {
            let previous = defaults.string(forKey: Self.languageBeforeAppleSpeechKey) ?? ""
            if !previous.isEmpty {
                store([DictationController.languageKey: previous, Self.languageBeforeAppleSpeechKey: ""])
            }
            return
        }
        if !LiveSpeechSelection.dictationLanguages.contains(stored) {
            store([DictationController.languageKey: Self.preferredConcreteLanguage(),
                   Self.languageBeforeAppleSpeechKey: stored])
        }
    }

    /// The warm model may be the other checkpoint, so the next dictation loads afresh.
    /// A failure belonged to the other engine's parts, and Parakeet may not have been hashed.
    func speechEngineChanged() {
        warmEngine.release()
        adoptedParts.removeAll()
        coerceAppleSpeechLanguageIfNeeded()
        if speechEngine != .appleSpeech { appleSpeechAssets.clear() }
        if modelState == .failed { modelState = .missing }
        applyModelReadiness()
        if speechModelIsRequired { Task { await refreshReadiness() } }
        prewarmIfConfigured()
    }

    /// Settings asks only while Ultra is chosen, so nobody else hashes 632 MB they never use.
    func refreshUltra() async {
        guard speechEngine == .parakeetUltra, let models = environment.models else { return }
        await ultra.refresh(models, adopts: isEnabled)
    }

    func downloadUltra() {
        guard let models = environment.models else { return }
        ultra.download(models) { [weak self] in
            guard let self else { return }
            // Only a chosen Ultra replaces the warm model.
            if self.speechEngine == .parakeetUltra { self.speechEngineChanged() }
            Task { @MainActor in await self.modelList.refresh(models) }
        }
    }

    func refreshAppleSpeechAssets() async {
        guard speechEngine == .appleSpeech else {
            appleSpeechAssets.clear()
            return
        }
        await appleSpeechAssets.refresh(defaults: defaults, assets: environment.appleSpeechAssets)
    }

    func prepareAppleSpeechAsset(_ language: String) {
        guard speechEngine == .appleSpeech else { return }
        appleSpeechAssets.prepare(language, defaults: defaults, assets: environment.appleSpeechAssets)
    }

    func acquireLiveTranscriptionRuntime(
        for purpose: LiveSpeechPurpose, languageOverride: String? = nil
    ) async throws -> LiveTranscriptionRuntime {
        if purpose.selectedEngine(in: defaults) == .appleSpeech {
            let language = languageOverride ?? purpose.language(in: defaults)
            let engine = try await SpeechAnalyzerLiveEngine.acquireInstalled(
                language: language, prefersVocabulary: defaults.bool(forKey: LiveSpeechSelection.appleVocabularyKey))
            return LiveTranscriptionRuntime(engine: engine, lane: .appleSpeech) {}
        }
        let engine = try await warmEngine.acquire()
        let lane = LiveSpeechSelection(checkpoint: engine.checkpoint)
        return LiveTranscriptionRuntime(engine: engine, lane: lane) { [warmEngine] in warmEngine.releaseWhenIdle() }
    }

    /// Ultra loads only once chosen and installed; until then dictation keeps v3.
    nonisolated static func loadSpeechModel(
        store: LocalModelStore, defaults: UserDefaults
    ) async throws -> ParakeetEngine {
        try await loadSpeechModel(defaults: defaults) { try await ParakeetEngine.load(from: store, checkpoint: $0) }
    }

    nonisolated static func loadSpeechModel<Engine>(
        defaults: UserDefaults,
        physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory,
        load: (ParakeetCheckpoint) async throws -> Engine
    ) async throws -> Engine {
        // The lease verifies under its lock, so a separate check first would only race it.
        if LiveSpeechSelection.dictation(defaults: defaults, physicalMemory: physicalMemory) == .parakeetUltra {
            do {
                return try await load(.ultra)
            } catch LocalModelStore.LocalModelStoreError.notInstalled {}
        }
        do {
            return try await load(.v3)
        } catch LocalModelStore.LocalModelStoreError.notInstalled {
            throw DictationFeatureError.modelMissing
        }
    }
}
