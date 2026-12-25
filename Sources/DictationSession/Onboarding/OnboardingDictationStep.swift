import SwiftUI

/// Onboarding step for system-wide dictation. It starts off and only its own button
/// turns it on, so continuing past the step never registers a global shortcut.
struct OnboardingDictationStep: View {
    let dictation: DictationFeature

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            OnboardingTitle(title: L10n.text("Dictate Anywhere"), identifier: "onboarding-dictation")
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    rows
                    if dictation.isEnabled {
                        DictationShortcutSettings(
                            shortcut: dictation.controller.shortcut,
                            isUnavailable: dictation.shortcutIsUnavailable,
                            record: { dictation.recordShortcut($0) },
                            recordingChanged: { dictation.shortcutRecording($0) },
                            retry: { dictation.triggersChanged() })
                            .font(.secreteo(.body))
                    }
                }
                .padding(.top, 24)
                .padding(.bottom, 8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // macOS posts no change notification for Accessibility, so the rows check once a second.
        .task {
            while !Task.isCancelled {
                await dictation.refreshPermissionsIfChanged()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            row(title: Text("Microphone")) {
                Image(systemName: "mic")
            } status: {
                permission(
                    isGranted: dictation.microphoneIsAuthorized,
                    allowed: "onboarding-microphone-allowed",
                    allowedLabel: L10n.text("Microphone Allowed"),
                    allow: "onboarding-microphone-allow",
                    allowLabel: L10n.text("Allow Microphone")
                ) { dictation.requestMicrophone() }
            }
            Rectangle().fill(SecreteoDesign.hairline).frame(height: 1)
            row(title: Text("Accessibility")) {
                Image(systemName: "accessibility")
            } status: {
                permission(
                    isGranted: dictation.accessibilityIsGranted,
                    allowed: "onboarding-accessibility-allowed",
                    allowedLabel: L10n.text("Accessibility Allowed"),
                    allow: "onboarding-accessibility-allow",
                    allowLabel: L10n.text("Allow Accessibility")
                ) { dictation.requestAccessibility() }
            }
            // Held Fn also runs the system's own action for the key until that is set to Do Nothing.
            if dictation.fnKeyConflicts {
                Rectangle().fill(SecreteoDesign.hairline).frame(height: 1)
                row(title: Text("Globe Key")) {
                    Image(systemName: "globe")
                } status: {
                    Button("Set to Do Nothing…") { dictation.openKeyboardSettings() }
                        .buttonStyle(.secreteo())
                        .settingsFocusRing(radius: 10)
                        .accessibilityLabel(L10n.text("Set 🌐 Key to Do Nothing…"))
                        .accessibilityIdentifier("onboarding-dictation-modifier-fn-settings")
                }
            }
        }
        .onboardingCard()
    }

    @ViewBuilder
    private func permission(
        isGranted: Bool, allowed: String, allowedLabel: String, allow: String, allowLabel: String,
        request: @escaping () -> Void
    ) -> some View {
        if isGranted {
            Label("Allowed", systemImage: "checkmark")
                .font(.secreteo(.callout, .semibold))
                .foregroundStyle(SecreteoDesign.verified)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(allowedLabel)
                .accessibilityIdentifier(allowed)
        } else {
            Button("Allow", action: request)
                .buttonStyle(.secreteo(.primary))
                .settingsFocusRing(radius: 10)
                .accessibilityLabel(allowLabel)
                .accessibilityIdentifier(allow)
        }
    }

    private func row(
        title: Text, @ViewBuilder icon: () -> some View, @ViewBuilder status: () -> some View
    ) -> some View {
        HStack(spacing: 14) {
            icon()
                .font(.secreteo(.reading, .medium))
                .foregroundStyle(SecreteoDesign.accent)
                .frame(width: 38, height: 38)
                .background(SecreteoDesign.control, in: RoundedRectangle(cornerRadius: 11))
                .accessibilityHidden(true)
            title.font(.secreteo(.headline, .semibold)).foregroundStyle(SecreteoDesign.text)
            Spacer()
            status()
        }
        .padding(.horizontal, 16)
        .frame(height: 64)
    }
}
