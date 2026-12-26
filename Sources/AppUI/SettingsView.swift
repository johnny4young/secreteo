import DictationSession
import SwiftUI

public struct SettingsView: View {
    /// The most the tab content takes before it scrolls.
    static let maximumContentHeight: CGFloat = 600

    private let model: AppModel
    private let heightChanged: (CGFloat) -> Void
    private let practiceShown: (Bool) -> Void
    @State private var contentHeight: CGFloat = 480
    @State private var showsPortavozImport = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        model: AppModel, tab: SettingsTab? = nil,
        heightChanged: @escaping (CGFloat) -> Void = { _ in },
        practiceShown: @escaping (Bool) -> Void = { _ in }
    ) {
        self.model = model
        if let tab { model.selectedSettingsTab = tab }
        self.heightChanged = heightChanged
        self.practiceShown = practiceShown
    }

    public var body: some View {
        VStack(spacing: 0) {
            SettingsTabBar(tabs: tabs, selection: tabBinding)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if model.dictationFailedToStart {
                        SettingsCard {
                            Text("Dictation could not start.")
                                .foregroundStyle(SecreteoDesign.notSent)
                                .accessibilityIdentifier("settings-dictation-failed-to-start")
                        }
                    }
                    if let dictation = model.dictation {
                        DictationSettingsPane(dictation: dictation, tab: tab)
                    }
                    if tab == .general { general }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                .animation(SecreteoMotion.standard.animation(reduceMotion: reduceMotion), value: arrangement)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
        }
        .frame(width: SettingsMetrics.width)
        .foregroundStyle(SecreteoDesign.text)
        .background(SecreteoDesign.windowBackground)
        .ignoresSafeArea()
        .onChange(of: height, initial: true) { heightChanged(height) }
        .onChange(of: tabs, initial: true) {
            if !tabs.contains(model.selectedSettingsTab) {
                model.selectedSettingsTab = tabs[0]
            }
        }
        .onChange(of: tab, initial: true) { _, active in
            practiceShown(active == .dictation)
        }
        .modifier(DictationHost(dictation: model.dictation, showsPortavozImport: $showsPortavozImport) {
            model.selectedSettingsTab = .text
        })
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-root")
        .tint(SecreteoDesign.tint)
    }

    private var tabs: [SettingsTab] {
        model.dictation.map(DictationSettingsPane.tabs) ?? [.general]
    }

    /// A tab that went away with dictation falls back to the first one.
    private var tab: SettingsTab {
        tabs.contains(model.selectedSettingsTab) ? model.selectedSettingsTab : tabs[0]
    }

    private var tabBinding: Binding<SettingsTab> {
        Binding(get: { tab }, set: { model.selectedSettingsTab = $0 })
    }

    /// The tab and what dictation shows in it: a change eases the rows in and out.
    private var arrangement: Arrangement {
        Arrangement(
            tab: tab, dictation: model.dictation?.settingsArrangement,
            failed: model.dictationFailedToStart || model.launchAtLoginFailed)
    }

    private struct Arrangement: Equatable {
        let tab: SettingsTab
        let dictation: DictationSettingsArrangement?
        let failed: Bool
    }

    private var height: CGFloat {
        SettingsMetrics.barHeight + min(contentHeight, Self.maximumContentHeight)
    }

    @ViewBuilder private var general: some View {
        SettingsEyebrow(Text(verbatim: "Secreteo"))
        SettingsCard {
            SettingsSwitch(Text("Open at Login"), identifier: "settings-launch-at-login", isOn: launchBinding)
            if model.launchAtLoginFailed {
                Text("Could not change this setting.")
                    .foregroundStyle(SecreteoDesign.notSent)
                    .accessibilityIdentifier("settings-launch-at-login-error")
            }
            if let dictation = model.dictation {
                DictationPortavozImportRow(dictation: dictation, showsPortavozImport: $showsPortavozImport)
            }
        }
        SettingsEyebrow(Text("About"))
        SettingsCard {
            SettingsRow(Text("Version")) {
                Text(verbatim: model.versionDescription)
                    .foregroundStyle(SecreteoDesign.secondaryText)
                if model.canCheckForUpdates {
                    Button("Check for Updates…") { model.checkForUpdates() }
                        .accessibilityIdentifier("settings-check-updates")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("settings-version")
            credit(Text("License"), Text(verbatim: "MIT"))
                .accessibilityIdentifier("settings-license")
            // CC BY 4.0 requires naming the authors wherever the models are used.
            credit(Text("Speech Recognition"), Text("Parakeet by NVIDIA, CC BY 4.0"))
                .accessibilityIdentifier("settings-credit-parakeet")
            credit(Text("Voice Detection"), Text("Silero VAD by Silero Team, MIT"))
                .accessibilityIdentifier("settings-credit-silero")
            HStack(spacing: 18) {
                Link(destination: AppModel.sourceCode) { Text("Source Code") }
                    .settingsFocusRing(radius: 5, inset: -4)
                    .accessibilityIdentifier("settings-source-code")
                Button("Third-Party Notices") { model.openNotices() }
                    .buttonStyle(.plain)
                    .settingsFocusRing(radius: 5, inset: -4)
                    .accessibilityIdentifier("settings-open-notices")
            }
            .fontWeight(.semibold)
            .underline()
            .foregroundStyle(SecreteoDesign.accent)
        }
    }

    private func credit(_ title: Text, _ value: Text) -> some View {
        SettingsRow(title) { value.foregroundStyle(SecreteoDesign.secondaryText) }
            // One element, so the name and its value are read together.
            .accessibilityElement(children: .combine)
    }

    private var launchBinding: Binding<Bool> {
        Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) })
    }
}

/// Dictation's sheets and refreshes, for a build that has dictation.
private struct DictationHost: ViewModifier {
    let dictation: DictationFeature?
    @Binding var showsPortavozImport: Bool
    let openTextTab: () -> Void

    func body(content: Content) -> some View {
        if let dictation {
            content.modifier(DictationSettingsHost(
                dictation: dictation, showsPortavozImport: $showsPortavozImport, openTextTab: openTextTab))
        } else {
            content
        }
    }
}
