import AppKit
import DictationKit
import Foundation
import LiveSpeech
import MicCapture
import SwiftUI

/// How a dictation starts, what hears it and what shows meanwhile. Off, only the shortcut shows.
struct DictationSettingsControls: View {
    let dictation: DictationFeature
    @State private var microphones: [AudioInputDevice] = []

    var body: some View {
        SettingsEyebrow(Text("Triggers"))
        SettingsCard {
            if dictation.isEnabled { modifierKeyControls }
            DictationShortcutSettings(
                shortcut: dictation.controller.shortcut,
                isUnavailable: dictation.shortcutIsUnavailable,
                record: { dictation.recordShortcut($0) },
                recordingChanged: { dictation.shortcutRecording($0) },
                retry: { dictation.triggersChanged() })
            if dictation.isEnabled {
                secondaryShortcutControls
                SettingsSwitch(
                    Text("Paste the Last Dictation"), identifier: "settings-dictation-paste-last-hotkey",
                    shortcut: PasteLastShortcut.setting.label, isOn: dictation.pasteLastShortcutBinding)
                if dictation.pasteLastShortcutIsUnavailable {
                    Text("Another shortcut already uses ⌃⌥⌘V.")
                        .foregroundStyle(SecreteoDesign.notSent)
                        .accessibilityIdentifier("settings-dictation-paste-last-taken")
                }
                MouseButtonRecorder(
                    button: dictation.mouseButton,
                    onRecord: { dictation.recordMouseButton($0) },
                    onRecordingChange: { dictation.shortcutRecording($0) })
                spaceMuteControls
                autoStopControls
            }
        }
        if dictation.isEnabled { whileOn }
    }

    @ViewBuilder private var whileOn: some View {
        SettingsEyebrow(Text("Speech"))
        SettingsCard {
            SettingsRow(Text("Speech Engine"), hidesTitleFromAccessibility: true) {
                SettingsSegments(
                    identifier: "settings-dictation-engine", label: Text("Speech Engine"),
                    selection: dictation.speechEngineBinding,
                    options: LiveSpeechSelection.selectable().map(speechEngineOption))
            }
            .task(id: dictation.speechEngine) { await dictation.refreshUltra() }
            if dictation.speechEngine == .parakeetUltra, dictation.environment.models != nil {
                ultraRow
            }
            SettingsRow(Text("Language"), hidesTitleFromAccessibility: true) {
                SettingsMenu(
                    identifier: "settings-dictation-language", label: Text("Language"),
                    selection: dictation.dictationLanguageBinding,
                    options: (dictation.speechEngine == .appleSpeech
                        ? [] : [.init(value: "auto", title: L10n.text("Automatic"))]) + [
                            .init(value: "es", title: L10n.text("Spanish")),
                            .init(value: "en", title: L10n.text("English"))
                        ])
            }
            .task(id: "\(dictation.preferenceRevision)-\(dictation.settingsActivations)") {
                await dictation.refreshAppleSpeechAssets()
            }
            if dictation.speechEngine == .appleSpeech {
                SettingsSwitch(
                    Text("Prioritize Vocabulary Over Punctuation"),
                    identifier: "settings-dictation-apple-speech-vocabulary",
                    isOn: dictation.preference(LiveSpeechSelection.appleVocabularyKey, default: false))
                appleSpeechAssetRows
            }
            SettingsRow(Text("Microphone"), hidesTitleFromAccessibility: true) {
                DictationMicrophoneMeter(controller: dictation.controller)
                microphonePicker
            }
            SettingsSwitch(
                Text("Skip Dictations Without Speech"), identifier: "settings-dictation-speech-gate",
                isOn: dictation.preference(
                    DictationSpeechGate.defaultsKey, default: DictationSpeechGate.enabledByDefault))
        }
        SettingsEyebrow(Text("While Dictating"))
        SettingsCard {
            let isCompact = dictation.preference(DictationCompactIndicator.defaultsKey, default: false)
            DictationIndicatorChoice(isCompact: isCompact)
                .padding(.vertical, 3)
            DictationIndicatorOption(
                Text("Show Elapsed Time"), identifier: "settings-dictation-compact-elapsed",
                isOn: dictation.preference(DictationCompactIndicator.elapsedTimeKey, default: false),
                isAvailable: isCompact.wrappedValue
            ) {
                DictationAsideBody(face: .listening, fixedOpenness: 0.5, time: "0:07", bead: true, ring: false)
            }
            DictationIndicatorOption(
                Text("Show a Backdrop"), identifier: "settings-dictation-compact-backdrop",
                isOn: dictation.preference(DictationCompactIndicator.backdropKey, default: false),
                isAvailable: isCompact.wrappedValue
            ) {
                DictationAsideBody(face: .listening, fixedOpenness: 0.5, bead: true)
            }
            SettingsRow(Text("Capsule Appearance"), hidesTitleFromAccessibility: true) {
                SettingsSegments(
                    identifier: "settings-dictation-panel-surface", label: Text("Capsule Appearance"),
                    selection: dictation.panelSurfaceBinding,
                    options: [
                        .init(value: .glass, title: Text("Glass"), suffix: "glass"),
                        .init(value: .solid, title: Text("Solid"), suffix: "solid")
                    ])
            }
            SettingsSwitch(
                Text("Play Start and Stop Sounds"), identifier: "settings-dictation-sounds",
                isOn: dictation.preference(DictationSoundCue.defaultsKey, default: false))
        }
    }

    /// Until Ultra is downloaded, dictation keeps using Parakeet.
    @ViewBuilder private var ultraRow: some View {
        switch dictation.ultra.state {
        case .ready:
            EmptyView()
        case .downloading:
            HStack(spacing: 10) {
                Text("Downloading Parakeet Ultra…")
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .accessibilityHidden(true)
                Spacer(minLength: 8)
                ProgressView(value: dictation.ultra.fraction)
                    .frame(width: 160)
                    .accessibilityLabel(L10n.text("Downloading Parakeet Ultra…"))
                    .accessibilityIdentifier("settings-dictation-ultra-progress")
                if let fraction = dictation.ultra.fraction {
                    Text(verbatim: fraction.formatted(.percent.precision(.fractionLength(0))))
                        .monospacedDigit()
                        .foregroundStyle(SecreteoDesign.secondaryText)
                        .accessibilityHidden(true)
                }
            }
        case .missing, .failed:
            Button("Download Parakeet Ultra") { dictation.downloadUltra() }
                .accessibilityIdentifier("settings-dictation-ultra-download")
            if dictation.ultra.state == .failed {
                Text("The download failed.")
                    .foregroundStyle(SecreteoDesign.notSent)
                    .accessibilityIdentifier("settings-dictation-ultra-failed")
            }
        }
    }

    @ViewBuilder private var appleSpeechAssetRows: some View {
        if dictation.appleSpeechAssets.isUnavailable {
            Text("Apple Speech is unavailable on this Mac.")
                .foregroundStyle(SecreteoDesign.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settings-dictation-apple-speech-unavailable")
        }
        if let preparing = dictation.appleSpeechAssets.preparingLanguage {
            HStack(spacing: 8) {
                Text(appleSpeechPreparingTitle(for: preparing))
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .accessibilityHidden(true)
                Spacer(minLength: 8)
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(appleSpeechPreparingTitle(for: preparing))
                    .accessibilityIdentifier("settings-dictation-apple-speech-progress")
            }
        }
        ForEach(dictation.appleSpeechAssets.missingLanguages, id: \.self) { language in
            if language != dictation.appleSpeechAssets.preparingLanguage {
                Button(appleSpeechPrepareTitle(for: language)) {
                    dictation.prepareAppleSpeechAsset(language)
                }
                .disabled(dictation.appleSpeechAssets.preparingLanguage != nil)
                .accessibilityIdentifier(
                    language == "es"
                        ? "settings-dictation-apple-speech-prepare-es"
                        : "settings-dictation-apple-speech-prepare-en")
            }
        }
        if let failed = dictation.appleSpeechAssets.failedLanguage {
            Text(appleSpeechFailedTitle(for: failed))
                .foregroundStyle(SecreteoDesign.notSent)
                .accessibilityIdentifier("settings-dictation-apple-speech-failed")
        }
    }

    private func speechEngineOption(_ engine: LiveSpeechSelection) -> SettingsSegments<LiveSpeechSelection>.Option {
        switch engine {
        case .parakeet: .init(value: engine, title: Text("Parakeet"), suffix: "parakeet")
        case .parakeetUltra: .init(value: engine, title: Text("Parakeet Ultra"), suffix: "ultra")
        case .appleSpeech: .init(value: engine, title: Text("Apple Speech"), suffix: "apple")
        }
    }

    private func appleSpeechPrepareTitle(for language: String) -> String {
        language == "es"
            ? L10n.text("Prepare Spanish for Apple Speech")
            : L10n.text("Prepare English for Apple Speech")
    }

    private func appleSpeechPreparingTitle(for language: String) -> String {
        language == "es"
            ? L10n.text("Preparing Spanish for Apple Speech…")
            : L10n.text("Preparing English for Apple Speech…")
    }

    private func appleSpeechFailedTitle(for language: String) -> String {
        language == "es"
            ? L10n.text("Could not prepare Spanish for Apple Speech.")
            : L10n.text("Could not prepare English for Apple Speech.")
    }

    @ViewBuilder private var secondaryShortcutControls: some View {
        let secondary = dictation.secondaryShortcut
        HotkeyRecorder(
            setting: secondary,
            onRecord: { dictation.recordSecondaryShortcut($0) },
            onRecordingChange: { dictation.shortcutRecording($0) },
            labels: .init(
                title: Text("One-Shot Mode Shortcut"),
                identifier: "settings-dictation-secondary-hotkey-recorder",
                clearIdentifier: "settings-dictation-secondary-hotkey-clear",
                clearLabel: L10n.text("Remove the One-Shot Mode Shortcut")),
            onClear: { dictation.clearSecondaryShortcut() })
        if let secondary, dictation.secondaryShortcutIsUnavailable {
            Text(L10n.format("Another shortcut already uses %@.", secondary.label))
                .foregroundStyle(SecreteoDesign.notSent)
                .accessibilityIdentifier("settings-dictation-secondary-shortcut-unavailable")
        }
        SettingsRow(Text("One-Shot Mode"), hidesTitleFromAccessibility: true) {
            SettingsMenu(
                identifier: "settings-dictation-secondary-mode", label: Text("One-Shot Mode"),
                selection: dictation.secondaryShortcutModeBinding,
                options: SecondaryDictationShortcut.allowedModes.map {
                    .init(value: $0, title: $0 == .polish ? L10n.text("Polish") : L10n.text("Literal"))
                })
        }
    }

    @ViewBuilder private var modifierKeyControls: some View {
        let key = dictation.preference(ModifierKeySetting.defaultsKey, default: ModifierKeySetting.standard.rawValue)
        let resolved = ModifierKeySetting.stored(key.wrappedValue)
        let picker = SettingsMenu(
            identifier: "settings-dictation-modifier-key", label: Text("Hold a Key to Dictate"),
            selection: Binding(
                get: { resolved.rawValue },
                set: {
                    key.wrappedValue = $0
                    dictation.triggersChanged(promptIfNeeded: true)
                }),
            options: [
                .init(value: ModifierKeySetting.off.rawValue, title: L10n.text("Off")),
                .init(value: ModifierKeySetting.function.rawValue, title: L10n.text("Fn (🌐)")),
                .init(value: ModifierKeySetting.rightOption.rawValue, title: L10n.text("Right Option")),
                .init(value: ModifierKeySetting.rightCommand.rawValue, title: L10n.text("Right Command"))
            ])
        SettingsRow(Text("Hold a Key to Dictate"), hidesTitleFromAccessibility: true) {
            // The strip is the first thing to go when the label needs the room.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    DictationHoldKeyStrip(key: resolved)
                    picker
                }
                picker
            }
        }
        if resolved != .off {
            let doubleTap = dictation.preference(ModifierKeySetting.doubleTapDefaultsKey, default: false)
            SettingsSwitch(
                Text("Double-Tap for Hands-Free Dictation"),
                identifier: "settings-dictation-modifier-double-tap",
                isOn: Binding(
                    get: { doubleTap.wrappedValue },
                    set: {
                        doubleTap.wrappedValue = $0
                        dictation.triggersChanged()
                    }))
        }
        let showsFnNote = resolved == .function && !dictation.fnKeyIsFree
        if dictation.modifierDoubleTapConflicts {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("So macOS Dictation doesn't also start, change its shortcut or turn it off.")
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings-dictation-modifier-double-tap-conflict")
                if !showsFnNote {
                    Spacer(minLength: 4)
                    Button("Open Keyboard Settings") { dictation.openKeyboardSettings() }
                        .buttonStyle(SecreteoLinkStyle())
                        .settingsFocusRing(radius: 5, inset: -4)
                        .accessibilityIdentifier("settings-dictation-modifier-double-tap-settings")
                }
            }
        }
        if resolved != .off, dictation.controller.modifierTrigger.unavailable {
            Text("Holding a key needs Accessibility permission.")
                .foregroundStyle(SecreteoDesign.notSent)
                .accessibilityIdentifier("settings-dictation-modifier-unavailable")
        }
        if showsFnNote {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("So macOS doesn't also react, set “Press 🌐 key to” to “Do Nothing”.")
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings-dictation-modifier-fn-note")
                Spacer(minLength: 4)
                Button("Open Keyboard Settings") { dictation.openKeyboardSettings() }
                    .buttonStyle(SecreteoLinkStyle())
                    .settingsFocusRing(radius: 5, inset: -4)
                    .accessibilityIdentifier("settings-dictation-modifier-fn-settings")
            }
        }
    }

    @ViewBuilder private var spaceMuteControls: some View {
        let holdSpace = dictation.preference(SpaceMuteSetting.defaultsKey, default: false)
        SettingsSwitch(
            Text("Hold Space to Mute"),
            identifier: "settings-dictation-hold-space-mute",
            isOn: Binding(
                get: { holdSpace.wrappedValue },
                set: {
                    holdSpace.wrappedValue = $0
                    dictation.triggersChanged(promptIfNeeded: $0)
                }))
        if holdSpace.wrappedValue, !dictation.accessibilityIsGranted || dictation.controller.spaceMute.unavailable {
            Text("Holding Space to mute needs Accessibility permission.")
                .foregroundStyle(SecreteoDesign.notSent)
                .accessibilityIdentifier("settings-dictation-hold-space-mute-unavailable")
        }
    }

    private var autoStopControls: some View {
        let autoStops = dictation.preference(DictationAutoStop.defaultsKey, default: false)
        let pause = dictation.preference(DictationAutoStop.pauseKey, default: DictationAutoStop.defaultPause)
        return SettingsSwitch(
            Text("Stop After a Pause"), identifier: "settings-dictation-auto-stop", isOn: autoStops
        ) {
            DictationPauseDiagram()
            if autoStops.wrappedValue {
                // An unknown value stops at the default, so the picker says so.
                SettingsMenu(
                    identifier: "settings-dictation-auto-stop-pause", label: Text("Pause Length"),
                    selection: Binding(
                        get: {
                            DictationAutoStop.pauses.contains(pause.wrappedValue)
                                ? pause.wrappedValue : DictationAutoStop.defaultPause
                        },
                        set: { pause.wrappedValue = $0 }),
                    options: DictationAutoStop.pauses.map {
                        .init(value: $0, title: L10n.format("%.1f seconds", $0))
                    })
            }
        }
    }

    private var microphonePicker: some View {
        let selection = dictation.preference(
            MicrophoneInputSelection.preferenceKey, default: MicrophoneInputSelection.systemDefault)
        let isGone = selection.wrappedValue != MicrophoneInputSelection.systemDefault
            && !microphones.contains { $0.uid == selection.wrappedValue }
        return SettingsMenu(
            identifier: "settings-dictation-microphone-device", label: Text("Microphone"), selection: selection,
            options: [.init(value: MicrophoneInputSelection.systemDefault, title: L10n.text("System Default"))]
                + microphones.map { .init(value: $0.uid, title: $0.name) }
                + (isGone
                    ? [.init(value: selection.wrappedValue, title: L10n.text("Unavailable — Using System Default"))]
                    : []))
        // The window is kept when closed, so a microphone plugged in since needs another look.
        .task(id: dictation.settingsActivations) { await refreshMicrophones() }
    }

    private func refreshMicrophones() async {
        microphones = await Task.detached(priority: .utility) {
            (try? AudioDeviceCatalog.inputDevices()) ?? []
        }.value
    }
}
