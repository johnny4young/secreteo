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
    @State private var pullingModel: String?
    @State private var pullFraction: Double?
    @State private var failedPullModel: String?
    @State private var copiedCommand: String?

    var body: some View {
        let capability = dictation.foundationModelsCapability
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
            }
        case .ollama:
            ollamaRows
        }
    }

    @ViewBuilder private var ollamaRows: some View {
        let model = dictation.polishOllamaModelBinding
        if let ollamaModels {
            let localModels = ollamaModels.filter { !$0.isRemote && !$0.isEmbeddingOnly }
            let savedIsRemote = OllamaService.isRemoteModelName(model.wrappedValue)
                || OllamaService.model(named: model.wrappedValue, in: ollamaModels)?.isRemote == true
            if !localModels.isEmpty || !model.wrappedValue.isEmpty {
                ollamaModelPicker(model: model, localModels: localModels, savedIsRemote: savedIsRemote)
            }
            if savedIsRemote {
                Text("Polish only uses models on this Mac.")
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings-dictation-polish-ollama-remote-selected")
            }
            if localModels.isEmpty {
                Text(L10n.format(
                    "Ollama has no Polish models yet. Install one below or run “ollama pull %@”.",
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
            OllamaRecommendedModelsSection(
                recommendations: OllamaService.recommendedModels(),
                localModels: localModels,
                selectedModel: model.wrappedValue,
                pullingModel: pullingModel,
                pullFraction: pullFraction,
                failedPullModel: failedPullModel,
                copiedCommand: copiedCommand,
                onUse: { model.wrappedValue = $0 },
                onInstall: { startPull($0, selection: model) },
                onCopy: copyCommand)
            if localModels.isEmpty {
                checkAgain
            }
        } else if checkedOllama {
            ollamaUnavailableRows
        } else {
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel(Text("Ollama"))
                .accessibilityIdentifier("settings-dictation-polish-ollama-checking")
                .task { await refresh() }
        }
    }

    private func ollamaModelPicker(
        model: Binding<String>,
        localModels: [OllamaService.Model],
        savedIsRemote: Bool
    ) -> some View {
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

    @ViewBuilder private var ollamaUnavailableRows: some View {
        switch dictation.ollamaInstallationState {
        case .notInstalled:
            Text("Ollama is not installed on this Mac.")
                .foregroundStyle(SecreteoDesign.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settings-dictation-polish-ollama-not-installed")
            HStack(spacing: 12) {
                Button("Download Ollama") { dictation.openOllamaDownload() }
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
        case .installedNotRunning:
            Text("Ollama is not running on this Mac.")
                .foregroundStyle(SecreteoDesign.secondaryText)
                .accessibilityIdentifier("settings-dictation-polish-ollama-missing")
            HStack(spacing: 12) {
                Button("Open Ollama") { dictation.openOllama() }
                    .buttonStyle(SecreteoLinkStyle())
                    .settingsFocusRing(radius: 5, inset: -4)
                    .accessibilityIdentifier("settings-dictation-polish-ollama-open")
                Spacer(minLength: 4)
                checkAgain
            }
        }
    }

    private var checkAgain: some View {
        HStack(spacing: 8) {
            Button("Check Again") { Task { @MainActor in await refresh() } }
                .disabled(isCheckingOllama)
                .accessibilityIdentifier("settings-dictation-polish-ollama-retry")
            if isCheckingOllama {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityHidden(true)
            }
        }
    }

    private func refresh() async {
        guard !isCheckingOllama else { return }
        isCheckingOllama = true
        defer { isCheckingOllama = false }
        ollamaModels = await dictation.ollamaModels()
        checkedOllama = true
    }

    private func startPull(_ name: String, selection: Binding<String>) {
        guard pullingModel == nil else { return }
        pullingModel = name
        pullFraction = nil
        failedPullModel = nil
        Task { @MainActor in
            do {
                try await dictation.pullOllamaModel(name) { progress in
                    Task { @MainActor in
                        guard pullingModel == name else { return }
                        if let fraction = progress.fraction {
                            pullFraction = max(pullFraction ?? 0, fraction)
                        }
                    }
                }
                let updated = await dictation.ollamaModels()
                if let updated {
                    ollamaModels = updated
                    if let installed = OllamaService.model(named: name, in: updated), !installed.isRemote {
                        selection.wrappedValue = installed.name
                    } else {
                        selection.wrappedValue = name
                    }
                }
                pullingModel = nil
                pullFraction = nil
            } catch {
                pullingModel = nil
                pullFraction = nil
                failedPullModel = name
            }
        }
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

    nonisolated static func recommendedOllamaModel(
        physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) -> String {
        OllamaService.recommendedModels(physicalMemory: physicalMemory).first?.name ?? "qwen3.5:4b"
    }
}

private struct OllamaRecommendedModelsSection: View {
    let recommendations: [OllamaService.RecommendedModel]
    let localModels: [OllamaService.Model]
    let selectedModel: String
    let pullingModel: String?
    let pullFraction: Double?
    let failedPullModel: String?
    let copiedCommand: String?
    let onUse: (String) -> Void
    let onInstall: (String) -> Void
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
            if let failedPullModel {
                Text(L10n.format("Could not download %@.", failedPullModel))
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
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(verbatim: rec.name)
                        .fontWeight(rec.role == .primary ? .medium : .regular)
                    Text(verbatim: rec.approximateSize)
                        .font(.secreteo(.micro))
                        .foregroundStyle(SecreteoDesign.secondaryText)
                }
                Text(roleLabel(rec.role))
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
        } else if pullingModel == rec.name {
            HStack(spacing: 6) {
                ProgressView(value: pullFraction)
                    .frame(width: 80)
                    .accessibilityLabel(L10n.format("Downloading %@…", rec.name))
                    .accessibilityIdentifier("settings-dictation-polish-ollama-pull-progress")
                if let pullFraction {
                    Text(verbatim: pullFraction.formatted(.percent.precision(.fractionLength(0))))
                        .font(.secreteo(.micro))
                        .monospacedDigit()
                        .foregroundStyle(SecreteoDesign.secondaryText)
                        .accessibilityHidden(true)
                }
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
            Button("Install") { onInstall(rec.name) }
                .buttonStyle(SecreteoLinkStyle())
                .settingsFocusRing(radius: 5, inset: -4)
                .disabled(pullingModel != nil)
                .accessibilityLabel(L10n.format("Install %@", rec.name))
                .accessibilityIdentifier("settings-dictation-polish-ollama-rec-install-\(index)")
        }
    }

    private func roleLabel(_ role: OllamaService.RecommendationRole) -> String {
        switch role {
        case .primary: L10n.text("Recommended")
        case .faster: L10n.text("Faster")
        case .alternative: L10n.text("Alternative")
        }
    }
}
