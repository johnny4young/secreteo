import AppKit
import Polish
import SwiftUI

/// The engine Polish and Rewrite use. Both run on this Mac.
struct DictationPolishSettings: View {
    let dictation: DictationFeature
    /// Nil while checking or when Ollama does not answer.
    @State private var ollamaModels: [OllamaService.Model]?
    @State private var checkedOllama = false
    @State private var isCheckingOllama = false
    @State private var appleIntelligenceRefresh = 0

    var body: some View {
        let capability = currentCapability()
        SettingsRow(Text("Polish With"), hidesTitleFromAccessibility: true) {
            SettingsSegments(
                identifier: "settings-dictation-polish-engine", label: Text("Polish With"),
                selection: dictation.polishEngineBinding(capability: capability),
                options: [
                    .init(
                        value: DictationPolishEngine.appleOnDevice, title: Text("Apple Intelligence"), suffix: "apple"),
                    .init(value: .ollama, title: Text("Ollama"), suffix: "ollama")
                ])
        }
        // The window is kept when closed, so Ollama may have started or pulled a model since.
        .onChange(of: dictation.settingsActivations) {
            guard checkedOllama, dictation.polishEngine(capability: capability) == .ollama else { return }
            Task { @MainActor in await refresh() }
        }
        switch dictation.polishEngine(capability: capability) {
        case .appleOnDevice:
            if case .unavailable(let reason) = capability {
                Text(L10n.format("Apple Intelligence is unavailable: %@.", reason))
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings-dictation-polish-unavailable")
                HStack(spacing: 12) {
                    if capability.canOpenSystemSettings {
                        Button("Open Apple Intelligence & Siri Settings") {
                            dictation.openAppleIntelligenceSettings()
                        }
                        .buttonStyle(SecreteoLinkStyle())
                        .settingsFocusRing(radius: 5, inset: -4)
                        .accessibilityIdentifier("settings-dictation-polish-apple-settings")
                    }
                    Spacer(minLength: 4)
                    Button("Check Again") { appleIntelligenceRefresh += 1 }
                        .accessibilityIdentifier("settings-dictation-polish-apple-retry")
                }
            }
        case .ollama:
            ollamaRows
        }
    }

    @ViewBuilder private var ollamaRows: some View {
        let model = dictation.polishOllamaModelBinding
        if let ollamaModels {
            let localModels = ollamaModels.filter { !$0.isRemote }
            let savedIsRemote = OllamaService.isRemoteModelName(model.wrappedValue)
                || OllamaService.model(named: model.wrappedValue, in: ollamaModels)?.isRemote == true
            if !localModels.isEmpty || !model.wrappedValue.isEmpty {
                SettingsRow(Text("Ollama Model"), hidesTitleFromAccessibility: true) {
                    let saved = model.wrappedValue
                    let isListed = localModels.contains { $0.name == saved }
                    SettingsMenu(
                        identifier: "settings-dictation-polish-ollama-model", label: Text("Ollama Model"),
                        selection: model,
                        options: (saved.isEmpty ? [.init(value: "", title: L10n.text("None"))] : [])
                            + localModels.map { .init(value: $0.name, title: $0.name) }
                            + (saved.isEmpty || isListed ? [] : [.init(
                                value: saved,
                                title: savedIsRemote
                                    ? L10n.format("%@ (Cloud)", saved) : L10n.format("%@ (Not Installed)", saved))]))
                }
            }
            if savedIsRemote {
                Text("Polish only uses models on this Mac.")
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings-dictation-polish-ollama-remote-selected")
            }
            if localModels.isEmpty {
                Text(L10n.format(
                    "Ollama has no models yet. Pull one with “ollama pull %@”.",
                    Self.recommendedOllamaModel()))
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings-dictation-polish-ollama-empty")
            }
            if ollamaModels.contains(where: \.isRemote) {
                Text("Cloud models are not listed.")
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings-dictation-polish-ollama-cloud-hidden")
            }
            if localModels.isEmpty {
                checkAgain
            }
        } else if checkedOllama {
            Text("Ollama is not running on this Mac.")
                .foregroundStyle(SecreteoDesign.secondaryText)
                .accessibilityIdentifier("settings-dictation-polish-ollama-missing")
            checkAgain
        } else {
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel(Text("Ollama"))
                .accessibilityIdentifier("settings-dictation-polish-ollama-checking")
                .task { await refresh() }
        }
    }

    private var checkAgain: some View {
        HStack(spacing: 8) {
            Button("Check Again") { Task { await refresh() } }
                .disabled(isCheckingOllama)
                .accessibilityIdentifier("settings-dictation-polish-ollama-retry")
            if isCheckingOllama {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityHidden(true)
            }
        }
    }

    private func currentCapability() -> FoundationModelsCapability {
        // Read both values so SwiftUI re-checks availability on reactivation or retry.
        _ = dictation.settingsActivations
        _ = appleIntelligenceRefresh
        return dictation.foundationModelsCapability
    }

    private func refresh() async {
        guard !isCheckingOllama else { return }
        isCheckingOllama = true
        defer { isCheckingOllama = false }
        ollamaModels = await dictation.ollamaModels()
        checkedOllama = true
    }

    nonisolated static func recommendedOllamaModel(
        physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) -> String {
        physicalMemory <= DictationModelMemory.lightweightMemoryFloorBytes ? "qwen3:1.7b" : "qwen3:4b"
    }
}
