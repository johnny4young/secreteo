import AppKit
import DictationKit
import SwiftUI

/// What dictation shows in one Settings tab. The window owns the tabs.
public struct DictationSettingsPane: View {
    let dictation: DictationFeature
    let tab: SettingsTab

    public init(dictation: DictationFeature, tab: SettingsTab) {
        self.dictation = dictation
        self.tab = tab
    }

    /// Text and Polish only hold controls of a dictation that is on.
    public static func tabs(for dictation: DictationFeature) -> [SettingsTab] {
        dictation.isEnabled ? SettingsTab.allCases : [.dictation, .history, .general]
    }

    public var body: some View {
        switch tab {
        case .dictation:
            DictationReadinessHeader(dictation: dictation)
            if dictation.practiceIsShown {
                SettingsEyebrow(Text("Try It Here"))
                SettingsCard { DictationPracticeView(dictation: dictation) }
            }
            DictationSettingsControls(dictation: dictation)
        case .text:
            DictationTextTab(dictation: dictation)
        case .polish:
            DictationPolishTab(dictation: dictation)
        case .history:
            DictationHistorySettingsSection(dictation: dictation)
            DictationStatsSettingsSection(dictation: dictation)
        case .general:
            DictationModelListSection(dictation: dictation)
            if dictation.isEnabled {
                SettingsEyebrow(Text("Model Memory"))
                SettingsCard {
                    SettingsRow(Text("Keep Model in Memory"), hidesTitleFromAccessibility: true) {
                        SettingsSegments(
                            identifier: "settings-model-memory", label: Text("Keep Model in Memory"),
                            selection: dictation.modelMemoryChoice,
                            options: [
                                .init(value: .lightweight, title: Text("Lightweight"), suffix: "lightweight"),
                                .init(value: .balanced, title: Text("Balanced"), suffix: "balanced"),
                                .init(value: .alwaysReady, title: Text("Always Ready"), suffix: "always-ready")
                            ])
                    }
                }
            }
        }
    }
}

/// Everything that adds or removes a Settings row. One animation keyed on it eases the rows,
/// and the window follows the height they settle at.
public struct DictationSettingsArrangement: Equatable {
    let isEnabled: Bool
    let preferences: Int
    let history: DictationHistoryPolicy
    let countsStatistics: Bool
    let profiles: Int
    let recipes: Int
    let sharedDictionaryMessage: String?
}

extension DictationFeature {
    public var settingsArrangement: DictationSettingsArrangement {
        DictationSettingsArrangement(
            isEnabled: isEnabled, preferences: preferenceRevision, history: history.policy,
            countsStatistics: stats.isEnabled, profiles: textSettingsIfCreated?.profiles.count ?? 0,
            recipes: textSettingsIfCreated?.recipes.count ?? 0,
            sharedDictionaryMessage: sharedDictionaryStatusMessage)
    }
}

/// Lives on the window's root, so the sheet and the model list outlive the tab that opened them.
public struct DictationSettingsHost: ViewModifier {
    let dictation: DictationFeature
    @Binding var showsPortavozImport: Bool
    let openTab: (SettingsTab) -> Void

    public init(
        dictation: DictationFeature, showsPortavozImport: Binding<Bool>,
        openTab: @escaping (SettingsTab) -> Void
    ) {
        self.dictation = dictation
        _showsPortavozImport = showsPortavozImport
        self.openTab = openTab
    }

    public func body(content: Content) -> some View {
        content
            .modifier(DictationModelListHost(dictation: dictation))
            .sheet(isPresented: $showsPortavozImport) {
                PortavozImportSheet(
                    offer: dictation.portavozImport,
                    openTab: { tab in
                        showsPortavozImport = false
                        openTab(tab)
                    },
                    onImport: { entries in
                        showsPortavozImport = false
                        dictation.importPortavozPreferences(entries: entries)
                    })
            }
            .sheet(isPresented: Bindable(dictation.sharedDictionary).showsConsent) {
                DictationSharedDictionaryConsentSheet(
                    onConfirm: { dictation.confirmEnableSharedDictionary() },
                    onCancel: { dictation.cancelEnableSharedDictionary() })
            }
            // The Settings window is reused, and either app may have changed a value since.
            .onAppear {
                dictation.refreshPortavozImport()
                dictation.scheduleSharedDictionarySync()
            }
            .onChange(of: dictation.settingsActivations) {
                dictation.refreshPortavozImport()
                dictation.scheduleSharedDictionarySync()
            }
            .onChange(of: dictation.preferenceRevision) { dictation.refreshPortavozImport() }
    }
}

/// Shown while Portavoz has something to import, or something a full or unreadable list left out.
public struct DictationPortavozImportRow: View {
    let dictation: DictationFeature
    @Binding var showsPortavozImport: Bool

    public init(dictation: DictationFeature, showsPortavozImport: Binding<Bool>) {
        self.dictation = dictation
        _showsPortavozImport = showsPortavozImport
    }

    public var body: some View {
        if dictation.offersPortavozImport {
            SettingsRow(Text("Import Settings from Portavoz…"), hidesTitleFromAccessibility: true) {
                Button("Import") { showsPortavozImport = true }
                    .buttonStyle(SecreteoLinkStyle())
                    .settingsFocusRing(radius: 5, inset: -4)
                    .accessibilityLabel(L10n.text("Import Settings from Portavoz…"))
                    .accessibilityIdentifier("settings-portavoz-import")
            }
        }
    }
}

struct DictationTextTab: View {
    let dictation: DictationFeature
    @State private var dictionaryStatus: String?
    @State private var dictionaryStatusContent: [String]?
    @State private var isTransferringDictionary = false
    @State private var confirmingSharedReset = false
    @State private var packStatus: String?
    @State private var packStatusContent: PackContentState?
    @State private var isTransferringPack = false
    @State private var packExportItem: PackExportItem?
    @State private var packImportPreview: PackImportPreview?

    private struct PackContentState: Equatable {
        let dictionary: [String]
        let recipes: [DictationRecipe]
        let hasInvalidRecipes: Bool
    }

    private struct PackExportItem: Identifiable {
        let id = UUID()
        let snapshot: PackExportSnapshot
    }

    var body: some View {
        let text = dictation.textSettings
        SettingsCard {
            DictationTextModePicker(
                identifier: "settings-dictation-text-mode", label: Text("Text Mode"),
                selection: Binding(get: { text.globalChoice }, set: { text.setGlobalChoice($0) }),
                recipes: text.recipes)
                .labeledContentStyle(SettingsLabeledStyle())
            SettingsSwitch(
                Text("Filter Out Filler Words"), identifier: "settings-dictation-filler",
                isOn: dictation.preference(DictationController.fillerFilterKey, default: true))
                .disabled(!text.cleanModeInUse)
            SettingsSwitch(
                Text("Match Capitalization to the Cursor"), identifier: "settings-dictation-caret-case",
                isOn: dictation.preference(DictationCaretCase.defaultsKey, default: false))
            SettingsSwitch(
                Text("Correct the Last Dictation by Voice"), identifier: "settings-dictation-corrections",
                isOn: dictation.preference(DictationCorrections.defaultsKey, default: false))
                .help(L10n.text("Start a dictation with “change Friday to Monday”, “delete Friday” or “scratch that”."))
        }
        SettingsCard {
            DictationProfileSettings(model: text) { await dictation.selectDictationProfileApplication() }
        }
        SettingsEyebrow(Text("Vocabulary"))
        SettingsCard {
            DictationVocabularyEditor(stored: dictation.preference(DictationController.vocabularyKey, default: ""))
            SettingsSwitch(
                Text("Use Words From Active Window"),
                identifier: "settings-dictation-screen-vocabulary",
                isOn: dictation.preference(DictationScreenVocabularyReader.defaultsKey, default: false))
                .disabled(!text.cleanModeInUse)
        }
        // What replaces a word sits with what learns a replacement and what backs both lists up.
        SettingsCard {
            DictationDictionaryEditor(
                stored: dictation.storedReplacements,
                canAddRules: text.cleanModeInUse,
                onUpdate: dictation.updateReplacements,
                onReset: dictation.resetReplacements)
                .labeledContentStyle(SettingsLabeledStyle())
            SettingsSwitch(
                Text("Learn From Your Corrections"), identifier: "settings-dictation-edit-learning",
                isOn: dictation.preference(DictationEditLearning.defaultsKey, default: false))
                .help(L10n.text("Offers to save a replacement when you fix a word right after pasting."))
                .disabled(!text.cleanModeInUse)
            SettingsRow(Text("Dictionary Backup")) {
                HStack(spacing: 8) {
                    Button("Export…") {
                        runDictionaryTransfer { await dictation.exportDictionary() }
                    }
                    .disabled(!dictation.hasExportableDictionary || isTransferringDictionary)
                    .accessibilityLabel(L10n.text("Export Dictionary…"))
                    .accessibilityIdentifier("settings-dictation-dictionary-export")
                    Button("Import…") {
                        runDictionaryTransfer { await dictation.importDictionary() }
                    }
                    .disabled(isTransferringDictionary)
                    .accessibilityLabel(L10n.text("Import Dictionary…"))
                    .accessibilityIdentifier("settings-dictation-dictionary-import")
                }
            }
            if let dictionaryStatus {
                Text(dictionaryStatus)
                    .font(.secreteo(.micro))
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .accessibilityIdentifier("settings-dictation-dictionary-status")
            }
            SettingsSwitch(
                Text("Share Dictionary With Portavoz"),
                identifier: "settings-dictation-dictionary-sync-portavoz",
                isOn: dictation.sharedDictionaryBinding)
            if let syncStatus = dictation.sharedDictionaryStatusMessage {
                Text(syncStatus)
                    .font(.secreteo(.micro))
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings-dictation-dictionary-sync-status")
            }
            if dictation.canResetSharedDictionary {
                Button("Reset Shared Dictionary…") { confirmingSharedReset = true }
                    .accessibilityIdentifier("settings-dictation-dictionary-sync-reset")
                    .confirmationDialog(
                        Text("Reset the shared dictionary?"), isPresented: $confirmingSharedReset,
                        titleVisibility: .visible
                    ) {
                        Button("Reset", role: .destructive) { Task { await dictation.resetSharedDictionary() } }
                            .accessibilityIdentifier("settings-dictation-dictionary-sync-reset-confirm")
                    } message: {
                        Text("Your dictionary in Secreteo stays and is shared again. The damaged file is set aside.")
                    }
            }
            SettingsRow(Text("Packs")) {
                HStack(spacing: 8) {
                    Button("Export Pack…") {
                        packExportItem = PackExportItem(snapshot: dictation.currentPackExportSnapshot())
                    }
                    .disabled(!dictation.hasExportablePack || isTransferringPack)
                    .accessibilityLabel(L10n.text("Export Pack…"))
                    .accessibilityIdentifier("settings-dictation-pack-export")
                    Button("Import Pack…") {
                        runPackImport()
                    }
                    .disabled(isTransferringPack)
                    .accessibilityLabel(L10n.text("Import Pack…"))
                    .accessibilityIdentifier("settings-dictation-pack-import")
                }
            }
            if let packStatus {
                Text(packStatus)
                    .font(.secreteo(.micro))
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .accessibilityIdentifier("settings-dictation-pack-status")
            }
        }
        // Tied to the dictionary itself: the revision also moves on every other defaults write.
        .onChange(of: dictionaryContent) { _, content in
            if dictionaryStatus != nil, content != dictionaryStatusContent {
                dictionaryStatus = nil
                dictionaryStatusContent = nil
            }
        }
        .onChange(of: packContent) { _, content in
            if packStatus != nil, content != packStatusContent {
                packStatus = nil
                packStatusContent = nil
            }
        }
        .sheet(item: $packExportItem) { item in
            DictationPackExportSheet(
                snapshot: item.snapshot,
                onSave: { metadata, selection, window in
                    await dictation.presentPackSavePanel(
                        metadata: metadata, selection: selection, from: item.snapshot, for: window)
                },
                onExported: { message in
                    packStatusContent = packContent
                    packStatus = message
                })
        }
        .sheet(item: $packImportPreview) { preview in
            DictationPackImportSheet(preview: preview) { selection in
                let message = dictation.applyPackImport(preview: preview, selection: selection)
                packStatusContent = packContent
                packStatus = message
            }
        }
    }

    private var dictionaryContent: [String] {
        [DictationController.vocabularyKey, DictationController.replacementsKey].map {
            dictation.preference($0, default: "").wrappedValue
        }
    }

    private var packContent: PackContentState {
        let text = dictation.textSettings
        return PackContentState(
            dictionary: dictionaryContent,
            recipes: text.customRecipes,
            hasInvalidRecipes: text.hasInvalidRecipes)
    }

    private func runDictionaryTransfer(_ operation: @escaping @MainActor () async -> String?) {
        guard !isTransferringDictionary else { return }
        isTransferringDictionary = true
        Task {
            defer { isTransferringDictionary = false }
            let status = await operation()
            if let status {
                dictionaryStatusContent = dictionaryContent
                dictionaryStatus = status
            }
        }
    }

    private func runPackImport() {
        guard !isTransferringPack else { return }
        isTransferringPack = true
        Task {
            defer { isTransferringPack = false }
            guard let outcome = await dictation.choosePackImportFile(), !Task.isCancelled else { return }
            if let preview = outcome.preview {
                packImportPreview = preview
            } else if let error = outcome.errorMessage {
                packStatusContent = packContent
                packStatus = error
            }
        }
    }
}

struct DictationPolishTab: View {
    let dictation: DictationFeature

    var body: some View {
        let text = dictation.textSettings
        SettingsCard { DictationPolishSettings(dictation: dictation) }
        SettingsCard { DictationPolishPreview() }
        SettingsEyebrow(Text("Polish Recipes"))
        SettingsCard { DictationRecipeSettings(model: text) }
            .onChange(of: text.hasInvalidRecipes) { dictation.refreshPortavozImport() }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("settings-dictation-recipes")
        SettingsEyebrow(Text("Translate and Rewrite"))
        SettingsCard {
            DictationTranslationSettings(model: text, activations: dictation.settingsActivations)
            SettingsSwitch(
                Text("Rewrite the Selection"), identifier: "settings-dictation-rewrite-hotkey",
                shortcut: "⌃⌥⌘R", isOn: dictation.rewriteSelectionShortcutBinding)
            if dictation.rewriteSelectionShortcutIsUnavailable {
                Text("Another shortcut already uses ⌃⌥⌘R.")
                    .foregroundStyle(SecreteoDesign.notSent)
                    .accessibilityIdentifier("settings-dictation-rewrite-taken")
            }
        }
    }
}
