import Polish
import SwiftUI

extension LocalOpenAIServerPreset {
    var localizedTitle: String {
        switch self {
        case .ollama: "Ollama"
        case .lmStudio: "LM Studio"
        case .llamaOrMLX: "llama-server / mlx_lm"
        case .custom: L10n.text("Custom")
        }
    }
}

/// Settings rows for non-Ollama loopback OpenAI-compatible servers.
struct LocalServerPolishSettings: View {
    let dictation: DictationFeature
    let preset: LocalOpenAIServerPreset
    @State private var customURLDraft = ""
    /// The text last committed. Only it can show an error, so typing shows none before the URL is finished.
    @State private var committedDraft: String?
    @FocusState private var urlFieldFocused: Bool

    private var draftError: LocalOpenAIServerCatalog.EndpointValidationError? {
        guard preset == .custom, committedDraft == customURLDraft,
              case .failure(let error) = LocalOpenAIServerCatalog.validateEndpoint(customURLDraft),
              error != .empty
        else { return nil }
        return error
    }

    /// The models belong to the saved server, so an edited URL hides them until it is saved.
    private var showsModels: Bool {
        guard let resolvedEndpoint else { return false }
        return preset != .custom
            || (try? LocalOpenAIServerCatalog.validateEndpoint(customURLDraft).get()) == resolvedEndpoint
    }

    private var resolvedEndpoint: URL? {
        DictationPolishEngine.localServerEndpoint(for: preset, in: dictation.defaults)
    }

    var body: some View {
        if preset == .custom {
            customURLRow
        }
        if let draftError {
            Text(Self.message(for: draftError))
                .foregroundStyle(SecreteoDesign.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settings-dictation-polish-custom-url-error")
        } else if showsModels {
            serverModelRows
        }
    }

    private var customURLRow: some View {
        SettingsRow(Text("Server URL"), hidesTitleFromAccessibility: true) {
            TextField(
                L10n.text("Server URL"),
                text: $customURLDraft,
                prompt: Text(verbatim: "http://127.0.0.1:8080/v1"))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .frame(maxWidth: 260)
                .focused($urlFieldFocused)
                .onSubmit(commitCustomURL)
                .onChange(of: urlFieldFocused) { wasFocused, isFocused in
                    if wasFocused && !isFocused { leaveCustomURL() }
                }
                // Picking another server, closing the window or quitting reports no focus change.
                .onDisappear(perform: leaveCustomURL)
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in
                    leaveCustomURL()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    leaveCustomURL()
                }
                .onChange(of: preset, initial: true) {
                    if preset == .custom { customURLDraft = dictation.polishLocalServerCustomURL }
                }
                .onChange(of: dictation.polishLocalServerCustomURL) { _, saved in
                    if preset == .custom && !urlFieldFocused && !saved.isEmpty { customURLDraft = saved }
                }
                .accessibilityLabel(Text("Server URL"))
                .accessibilityIdentifier("settings-dictation-polish-custom-url")
        }
    }

    @ViewBuilder private var serverModelRows: some View {
        let model = dictation.polishLocalServerModelBinding(for: preset)
        let library = dictation.localServerLibrary
        if let listedModels = library.models {
            let localModels = listedModels.filter { !$0.isRemote && !$0.isEmbeddingOnly }
            let savedIsRemote = DictationPolishSettings.isRemote(model.wrappedValue, in: listedModels)
            if !localModels.isEmpty || !model.wrappedValue.isEmpty {
                modelPicker(
                    model: model,
                    localModels: localModels,
                    savedTitle: DictationPolishSettings.title(ofSaved: model.wrappedValue, in: listedModels))
            }
            if savedIsRemote {
                Text("This model runs outside this Mac.")
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings-dictation-polish-local-remote-selected")
            }
            if localModels.isEmpty {
                Text("The local server has no Polish models yet.")
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings-dictation-polish-local-empty")
            }
            if listedModels.contains(where: \.isRemote) {
                Text("Cloud models are not listed.")
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings-dictation-polish-local-cloud-hidden")
            }
            if localModels.isEmpty {
                checkAgain
            }
        } else if library.hasChecked {
            Text("The local server is not responding on this Mac.")
                .foregroundStyle(SecreteoDesign.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settings-dictation-polish-local-missing")
            checkAgain
        } else {
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel(Text(verbatim: preset.localizedTitle))
                .accessibilityIdentifier("settings-dictation-polish-local-checking")
        }
    }

    private func modelPicker(
        model: Binding<String>,
        localModels: [OllamaService.Model],
        savedTitle: String
    ) -> some View {
        SettingsRow(Text("Model"), hidesTitleFromAccessibility: true) {
            let saved = model.wrappedValue
            let isListed = localModels.contains { $0.name == saved }
            SettingsMenu(
                identifier: "settings-dictation-polish-local-model",
                label: Text("Model"),
                selection: model,
                options: (saved.isEmpty ? [.init(value: "", title: L10n.text("None"))] : [])
                    + localModels.map { .init(value: $0.name, title: $0.name) }
                    + (saved.isEmpty || isListed ? [] : [.init(value: saved, title: savedTitle)]))
        }
    }

    private var checkAgain: some View {
        HStack(spacing: 8) {
            Button("Check Again") { dictation.refreshLocalServerModels() }
                .disabled(dictation.localServerLibrary.isChecking)
                .accessibilityIdentifier("settings-dictation-polish-local-retry")
            if dictation.localServerLibrary.isChecking {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityHidden(true)
            }
        }
    }

    private func leaveCustomURL() {
        customURLDraft = dictation.leaveCustomLocalServerURL(draft: customURLDraft)
        committedDraft = customURLDraft
    }

    private func commitCustomURL() {
        if let url = try? LocalOpenAIServerCatalog.validateEndpoint(customURLDraft).get() {
            customURLDraft = url.absoluteString
        }
        committedDraft = customURLDraft
        dictation.commitCustomLocalServerURL(customURLDraft)
    }

    private static func message(for error: LocalOpenAIServerCatalog.EndpointValidationError) -> String {
        switch error {
        case .empty, .invalidURL, .unsupportedScheme, .missingHost, .invalidPort:
            L10n.text("Enter a valid http:// or https:// URL.")
        case .disallowedURLComponents:
            L10n.text("Remove credentials, query parameters, and fragments from the URL.")
        case .notLoopback:
            L10n.text("Use a loopback address on this Mac.")
        }
    }
}
