import SwiftUI

/// The switch for dictation and what it still needs. A missing item is its own fix.
struct DictationReadinessHeader: View {
    let dictation: DictationFeature
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 13) {
            mark
            VStack(alignment: .leading, spacing: 3) {
                Text("Dictate Anywhere")
                    .font(.secreteoSerif(24))
                    .accessibilityHidden(true)
                SettingsFlow {
                    if isReady { check(Text("Ready"), id: "ready") }
                    if dictation.microphoneIsAuthorized {
                        check(Text("Microphone"), id: "microphone", isAllowed: true)
                    } else {
                        Button("Allow Microphone") { dictation.requestMicrophone() }
                            .buttonStyle(stepStyle(.allowMicrophone))
                            .settingsFocusRing(radius: 10, inset: -3)
                            .accessibilityIdentifier("settings-dictation-microphone")
                    }
                    if dictation.accessibilityIsGranted {
                        check(Text("Accessibility"), id: "accessibility", isAllowed: true)
                    } else {
                        Button("Allow Accessibility…") { dictation.requestAccessibility() }
                            .buttonStyle(stepStyle(.allowAccessibility))
                            .settingsFocusRing(radius: 10, inset: -3)
                            .accessibilityIdentifier("settings-dictation-accessibility")
                    }
                    model
                    if dictation.practiceIsShown { practice }
                }
                .font(.secreteo(.caption))
                .foregroundStyle(SecreteoDesign.secondaryText)
                .buttonStyle(SecreteoLinkStyle())
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle(isOn: Binding(get: { dictation.isEnabled }, set: { dictation.setEnabled($0) })) {
                Text("Dictate Anywhere")
            }
            .labelsHidden()
            .toggleStyle(.switch)
            .accessibilityIdentifier("settings-dictation-enabled")
        }
        .padding(.leading, 15)
        .padding(.trailing, 20)
        .padding(.vertical, 12)
        .frame(minHeight: 74)
        .background(SecreteoDesign.card, in: shape)
        .overlay(
            shape.strokeBorder(SecreteoDesign.hairline, lineWidth: SecreteoDesign.borderWidth(contrast))
                .allowsHitTesting(false))
        if hasStatus {
            SettingsCard { status }
        }
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 37) }

    private var mark: some View {
        SecreteoGlyph(.listening, ink: SecreteoPalette.capsuleText.color)
            .frame(width: 28, height: 26)
            .frame(width: 46, height: 46)
            .background(
                LinearGradient(
                    colors: [SecreteoPalette.capsuleHighlight.color, SecreteoPalette.lacquer.color],
                    startPoint: .top, endPoint: .bottom),
                in: RoundedRectangle(cornerRadius: 11))
    }

    private var isReady: Bool {
        dictation.isEnabled && dictation.canDictate && dictation.modelState == .ready
            && dictation.microphoneIsAuthorized && dictation.accessibilityIsGranted
    }

    private func check(_ title: Text, id: String, isAllowed: Bool = false) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(SecreteoDesign.verified)
                .accessibilityHidden(true)
            title
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(isAllowed ? L10n.text("Allowed") : "")
        .accessibilityIdentifier("settings-dictation-check-" + id)
    }

    @ViewBuilder private var model: some View {
        switch dictation.modelState {
        case .ready:
            check(Text("Speech model on this Mac"), id: "model")
        case .downloading:
            HStack(spacing: 6) {
                Text("Downloading Speech Model…")
                    .accessibilityHidden(true)
                ProgressView(value: dictation.modelDownloadFraction)
                    .frame(width: 70)
                    .controlSize(.small)
                    .accessibilityLabel(L10n.text("Downloading Speech Model…"))
                    .accessibilityIdentifier("settings-dictation-model-progress")
            }
        case .missing, .failed:
            Button("Download Speech Model") { dictation.downloadModel() }
                .buttonStyle(stepStyle(.downloadModel))
                .settingsFocusRing(radius: 10, inset: -3)
                .accessibilityIdentifier("settings-dictation-model-download")
        }
    }

    /// Practice happens in the card right below, so the item only names it.
    @ViewBuilder private var practice: some View {
        if dictation.practiceIsComplete {
            check(Text("Practice"), id: "practice")
        } else {
            let isNext = dictation.setupStep == .practice
            Text("Dictate once below")
                .fontWeight(isNext ? .semibold : .regular)
                .foregroundStyle(isNext ? SecreteoDesign.accent : SecreteoDesign.secondaryText)
                .accessibilityLabel(L10n.text("Practice: Dictate once below"))
                .accessibilityIdentifier("settings-dictation-practice-missing")
        }
    }

    private func stepStyle(_ step: DictationSetupStep) -> SecreteoLinkStyle {
        SecreteoLinkStyle(isProminent: dictation.setupStep == step)
    }

    private var hasStatus: Bool {
        dictation.modelState == .failed || (dictation.isEnabled && dictation.canTakeOwnership)
            || dictation.unavailableMessage != nil || dictation.canResetOwnership || dictation.lastHandoffFailed
    }

    @ViewBuilder private var status: some View {
        if dictation.modelState == .failed {
            Text("The download failed.")
                .foregroundStyle(SecreteoDesign.notSent)
                .accessibilityIdentifier("settings-dictation-model-failed")
        }
        if dictation.isEnabled, dictation.canTakeOwnership {
            Button("Use Secreteo for Dictation") { dictation.takeOwnership() }
                .accessibilityIdentifier("settings-dictation-take-ownership")
        }
        if let message = dictation.unavailableMessage {
            Text(message)
                .accessibilityIdentifier("settings-dictation-unavailable")
        }
        if dictation.canResetOwnership {
            Button("Reset Dictation State") { dictation.resetOwnership() }
                .accessibilityIdentifier("settings-dictation-reset")
            if dictation.lastResetFailed {
                Text("Could not reset dictation. Try again.")
                    .foregroundStyle(SecreteoDesign.notSent)
                    .accessibilityIdentifier("settings-dictation-reset-failed")
            }
        }
        if dictation.lastHandoffFailed {
            Text("Could not take over dictation. Try again.")
                .foregroundStyle(SecreteoDesign.notSent)
                .accessibilityIdentifier("settings-dictation-handoff-failed")
        }
    }
}
