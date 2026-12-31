import AppKit
import Polish
import SwiftUI

/// The engine Polish and Rewrite use.
struct DictationPolishSettings: View {
    let dictation: DictationFeature
    @State private var appleIntelligenceRefresh = 0
    @State private var copiedCommand: String?
    @State private var serverToAccept: LocalOpenAIServerPreset?

    var body: some View {
        let capability = currentCapability()
        let engine = dictation.polishEngine(capability: capability)
        let preset = dictation.polishLocalServerPreset
        let resolvedEndpoint = DictationPolishEngine.localServerEndpoint(for: preset, in: dictation.defaults)
        let refreshKey = LocalServerRefreshKey(engine: engine, preset: preset, endpoint: resolvedEndpoint)
        SettingsRow(Text("Polish With"), hidesTitleFromAccessibility: true) {
            SettingsSegments(
                identifier: "settings-dictation-polish-engine", label: Text("Polish With"),
                selection: dictation.polishEngineBinding(capability: capability),
                options: [
                    .init(
                        value: DictationPolishEngine.appleOnDevice, title: Text("Apple Intelligence"), suffix: "apple"),
                    .init(value: .ollama, title: Text("Local Server"), suffix: "ollama")
                ])
        }
        // The window is kept when closed, so the local server may have started or changed models since.
        .onChange(of: dictation.settingsActivations) {
            if engine == .ollama { dictation.refreshLocalServerModels() }
        }
        .onChange(of: refreshKey, initial: true) { _, key in
            if key.engine == .ollama {
                dictation.refreshLocalServerModels()
            } else {
                dictation.localServerLibrary.cancel()
            }
        }
        switch engine {
        case .appleOnDevice:
            if case .unavailable(let reason) = capability {
                Text(L10n.format("Apple Intelligence is unavailable: %@.", reason))
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings-dictation-polish-unavailable")
                if capability.canOpenSystemSettings {
                    HStack(spacing: 12) {
                        Button("Open Apple Intelligence & Siri Settings") {
                            dictation.openAppleIntelligenceSettings()
                        }
                        .buttonStyle(SecreteoLinkStyle())
                        .settingsFocusRing(radius: 5, inset: -4)
                        .accessibilityIdentifier("settings-dictation-polish-apple-settings")
                        Spacer(minLength: 4)
                        Button("Check Again") { appleIntelligenceRefresh += 1 }
                            .accessibilityIdentifier("settings-dictation-polish-apple-retry")
                    }
                }
            }
        case .ollama:
            SettingsRow(Text("Server"), hidesTitleFromAccessibility: true) {
                SettingsMenu(
                    identifier: "settings-dictation-polish-local-server",
                    label: Text("Server"),
                    selection: Binding(
                        get: { preset },
                        set: { if !dictation.choosePolishLocalServer($0) { serverToAccept = $0 } }),
                    options: LocalOpenAIServerPreset.allCases.map {
                        .init(value: $0, title: $0.localizedTitle)
                    })
            }
            .confirmationDialog(
                Text("Use a server other than Ollama?"),
                isPresented: Binding(get: { serverToAccept != nil }, set: { if !$0 { serverToAccept = nil } }),
                titleVisibility: .visible,
                presenting: serverToAccept
            ) { server in
                Button("Use Server") { dictation.acceptPolishLocalServer(server) }
                    .accessibilityIdentifier("settings-dictation-polish-server-accept")
                Button("Cancel", role: .cancel) {}
                    .accessibilityIdentifier("settings-dictation-polish-server-decline")
            } message: { _ in
                Text("The server you choose decides where the model runs, so your text may leave this Mac.")
            }
            if preset == .ollama {
                ollamaRows
            } else {
                LocalServerPolishSettings(dictation: dictation, preset: preset)
            }
        }
    }

    @ViewBuilder private var ollamaRows: some View {
        let model = dictation.polishOllamaModelBinding
        let library = dictation.ollamaLibrary
        if let ollamaModels = library.models {
            let localModels = ollamaModels.filter { !$0.isRemote && !$0.isEmbeddingOnly }
            let savedIsRemote = Self.isRemote(model.wrappedValue, in: ollamaModels)
            if !localModels.isEmpty || !model.wrappedValue.isEmpty {
                ollamaModelPicker(
                    model: model, localModels: localModels,
                    savedTitle: Self.title(ofSaved: model.wrappedValue, in: ollamaModels))
            }
            if savedIsRemote {
                Text("Polish only uses models on this Mac.")
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings-dictation-polish-ollama-remote-selected")
            }
            if localModels.isEmpty {
                Text("Ollama has no Polish models yet.")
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
            OllamaRecommendedModelsSection(
                recommendations: OllamaService.recommendedModels(),
                localModels: localModels,
                selectedModel: model.wrappedValue,
                library: library,
                copiedCommand: copiedCommand,
                onUse: { model.wrappedValue = $0 },
                onInstall: dictation.installOllamaModel,
                onCancel: library.cancelPull,
                onCopy: copyCommand)
            if localModels.isEmpty {
                checkAgain
            }
        } else if library.hasChecked {
            ollamaUnavailableRows
        } else {
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel(Text("Ollama"))
                .accessibilityIdentifier("settings-dictation-polish-ollama-checking")
        }
    }

    private func ollamaModelPicker(
        model: Binding<String>,
        localModels: [OllamaService.Model],
        savedTitle: String
    ) -> some View {
        SettingsRow(Text("Ollama Model"), hidesTitleFromAccessibility: true) {
            let saved = model.wrappedValue
            let isListed = localModels.contains { $0.name == saved }
            SettingsMenu(
                identifier: "settings-dictation-polish-ollama-model", label: Text("Ollama Model"),
                selection: model,
                options: (saved.isEmpty ? [.init(value: "", title: L10n.text("None"))] : [])
                    + localModels.map { .init(value: $0.name, title: $0.name) }
                    + (saved.isEmpty || isListed ? [] : [.init(value: saved, title: savedTitle)]))
        }
    }

    nonisolated static func isRemote(_ saved: String, in models: [OllamaService.Model]) -> Bool {
        OllamaService.isRemoteModelName(saved) || OllamaService.model(named: saved, in: models)?.isRemote == true
    }

    /// Says why a saved model is not among the ones offered.
    nonisolated static func title(ofSaved saved: String, in models: [OllamaService.Model]) -> String {
        if isRemote(saved, in: models) { return L10n.format("%@ (Cloud)", saved) }
        guard let installed = OllamaService.model(named: saved, in: models) else {
            return L10n.format("%@ (Not Installed)", saved)
        }
        return installed.isEmbeddingOnly ? L10n.format("%@ (Embeddings Only)", saved) : saved
    }

    @ViewBuilder private var ollamaUnavailableRows: some View {
        switch dictation.environment.ollama.installation() {
        case .notInstalled:
            Text("Ollama is not installed on this Mac.")
                .foregroundStyle(SecreteoDesign.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settings-dictation-polish-ollama-not-installed")
            HStack(spacing: 12) {
                Button("Download Ollama") { dictation.environment.openURL(OllamaService.downloadURL) }
                    .buttonStyle(SecreteoLinkStyle())
                    .settingsFocusRing(radius: 5, inset: -4)
                    .accessibilityIdentifier("settings-dictation-polish-ollama-download")
                let brewCommand = OllamaService.homebrewInstallCommand
                Button(copiedCommand == brewCommand ? L10n.text("Copied") : L10n.text("Copy Homebrew Command")) {
                    copyCommand(brewCommand)
                }
                .buttonStyle(SecreteoLinkStyle())
                .settingsFocusRing(radius: 5, inset: -4)
                .accessibilityIdentifier("settings-dictation-polish-ollama-copy-brew")
                Spacer(minLength: 4)
                checkAgain
            }
        case .installedNotRunning(let app):
            Text("Ollama is not running on this Mac.")
                .foregroundStyle(SecreteoDesign.secondaryText)
                .accessibilityIdentifier("settings-dictation-polish-ollama-missing")
            HStack(spacing: 12) {
                if let app {
                    Button("Open Ollama") { dictation.environment.openURL(app) }
                        .buttonStyle(SecreteoLinkStyle())
                        .settingsFocusRing(radius: 5, inset: -4)
                        .accessibilityIdentifier("settings-dictation-polish-ollama-open")
                }
                Spacer(minLength: 4)
                checkAgain
            }
        }
    }

    private var checkAgain: some View {
        HStack(spacing: 8) {
            Button("Check Again") { dictation.refreshOllamaModels() }
                .disabled(dictation.ollamaLibrary.isChecking)
                .accessibilityIdentifier("settings-dictation-polish-ollama-retry")
            if dictation.ollamaLibrary.isChecking {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityHidden(true)
            }
        }
    }

    private func currentCapability() -> FoundationModelsCapability {
        // Reading the counter lets Check Again re-read availability.
        _ = appleIntelligenceRefresh
        return dictation.foundationModelsCapability
    }

    private func copyCommand(_ command: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(command, forType: .string)
        copiedCommand = command
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            if copiedCommand == command { copiedCommand = nil }
        }
    }
}

private struct LocalServerRefreshKey: Equatable {
    let engine: DictationPolishEngine
    let preset: LocalOpenAIServerPreset
    let endpoint: URL?
}

private struct OllamaRecommendedModelsSection: View {
    let recommendations: [OllamaService.RecommendedModel]
    let localModels: [OllamaService.Model]
    let selectedModel: String
    let library: OllamaModelLibrary
    let copiedCommand: String?
    let onUse: (String) -> Void
    let onInstall: (OllamaService.RecommendedModel) -> Void
    let onCancel: () -> Void
    let onCopy: (String) -> Void

    var body: some View {
        let memoryGB = max(1, Int(ProcessInfo.processInfo.physicalMemory / (1_024 * 1_024 * 1_024)))
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.format("Recommended for this Mac (%@)", "\(memoryGB) GB"))
                .font(.secreteo(.micro))
                .foregroundStyle(SecreteoDesign.secondaryText)
                .accessibilityIdentifier("settings-dictation-polish-ollama-recommended-header")
            ForEach(Array(recommendations.enumerated()), id: \.element.id) { index, rec in
                row(rec, index: index)
            }
            if let failedPull = library.failedPull {
                Text(L10n.format("Could not download %@.", failedPull))
                    .foregroundStyle(SecreteoDesign.notSent)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings-dictation-polish-ollama-pull-failed")
            }
        }
    }

    private func row(_ rec: OllamaService.RecommendedModel, index: Int) -> some View {
        let installed = OllamaService.model(named: rec.name, in: localModels)
        let isSelected = installed.map { $0.name == selectedModel } ?? (selectedModel == rec.name)
        let pullCommand = "ollama pull \(rec.name)"
        return HStack(spacing: 8) {
            HStack(spacing: 6) {
                Text(verbatim: rec.name)
                    .fontWeight(index == 0 ? .medium : .regular)
                Text(verbatim: rec.approximateSize)
                    .font(.secreteo(.micro))
                    .foregroundStyle(SecreteoDesign.secondaryText)
            }
            Spacer(minLength: 8)
            action(for: rec, index: index, installed: installed, isSelected: isSelected, pullCommand: pullCommand)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-dictation-polish-ollama-rec-\(index)")
    }

    @ViewBuilder
    private func action(
        for rec: OllamaService.RecommendedModel,
        index: Int,
        installed: OllamaService.Model?,
        isSelected: Bool,
        pullCommand: String
    ) -> some View {
        if let installed {
            if isSelected {
                Text("Selected")
                    .font(.secreteo(.micro))
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .accessibilityIdentifier("settings-dictation-polish-ollama-rec-selected-\(index)")
            } else {
                Button("Use") { onUse(installed.name) }
                    .buttonStyle(SecreteoLinkStyle())
                    .settingsFocusRing(radius: 5, inset: -4)
                    .accessibilityLabel(L10n.format("Use %@", rec.name))
                    .accessibilityIdentifier("settings-dictation-polish-ollama-rec-use-\(index)")
            }
        } else if library.pullingModel == rec.name {
            HStack(spacing: 6) {
                ProgressView(value: library.pullFraction)
                    .frame(width: 80)
                    .accessibilityLabel(L10n.format("Downloading %@…", rec.name))
                    .accessibilityIdentifier("settings-dictation-polish-ollama-pull-progress")
                if let pullFraction = library.pullFraction {
                    Text(verbatim: pullFraction.formatted(.percent.precision(.fractionLength(0))))
                        .font(.secreteo(.micro))
                        .monospacedDigit()
                        .foregroundStyle(SecreteoDesign.secondaryText)
                        .accessibilityHidden(true)
                }
                Button("Cancel", action: onCancel)
                    .buttonStyle(SecreteoLinkStyle())
                    .settingsFocusRing(radius: 5, inset: -4)
                    .accessibilityIdentifier("settings-dictation-polish-ollama-pull-cancel")
            }
        } else {
            Button(copiedCommand == pullCommand ? L10n.text("Copied") : L10n.text("Copy")) {
                onCopy(pullCommand)
            }
            .buttonStyle(SecreteoLinkStyle())
            .settingsFocusRing(radius: 5, inset: -4)
            .help(L10n.format("Copy “ollama pull %@”", rec.name))
            .accessibilityLabel(L10n.format("Copy “ollama pull %@”", rec.name))
            .accessibilityIdentifier("settings-dictation-polish-ollama-rec-copy-\(index)")
            Button("Install") { onInstall(rec) }
                .buttonStyle(SecreteoLinkStyle())
                .settingsFocusRing(radius: 5, inset: -4)
                .disabled(library.pullingModel != nil)
                .accessibilityLabel(L10n.format("Install %@", rec.name))
                .accessibilityIdentifier("settings-dictation-polish-ollama-rec-install-\(index)")
        }
    }
}
