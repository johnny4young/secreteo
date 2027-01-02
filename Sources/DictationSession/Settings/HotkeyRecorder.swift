import AppKit
import Carbon.HIToolbox
import SwiftUI

/// "Click, press your combo": a minimal hotkey recorder. While armed, a
/// LOCAL key monitor captures the next combination; Esc cancels.
struct HotkeyRecorder: View {
    struct Labels {
        let title: Text
        let identifier: String
        var clearIdentifier: String?
        var clearLabel: String?

        static let dictation = Labels(
            title: Text("Dictation Shortcut"),
            identifier: "settings-dictation-hotkey-recorder")
    }

    @State private var capture = ShortcutCapture()
    let setting: HotkeySetting?
    let onRecord: (HotkeySetting) -> Void
    let onRecordingChange: (Bool) -> Void
    var labels: Labels = .dictation
    var onClear: (() -> Void)?

    var body: some View {
        HStack {
            labels.title
                .accessibilityHidden(true)
            Spacer()
            Button {
                capture.isRecording ? capture.stop() : startRecording()
            } label: {
                Group {
                    if capture.isRecording {
                        Text("Press keys…")
                            .foregroundStyle(SecreteoDesign.accent)
                    } else if let setting {
                        SettingsKeyCaps(shortcut: setting.label)
                    } else {
                        Text("Off")
                            .foregroundStyle(SecreteoDesign.secondaryText)
                    }
                }
                // The gaps between the keys take the click too.
                .contentShape(Rectangle())
            }
            .buttonStyle(.secreteoPress(radius: 6, outset: 4))
            .settingsFocusRing(radius: 6, inset: -4)
            .accessibilityLabel(labels.title)
            .accessibilityValue(capture.isRecording ? L10n.text("Press keys…") : (setting?.label ?? L10n.text("Off")))
            .accessibilityHint(L10n.text("Press Space or Return to record a new shortcut, or Escape to cancel."))
            .accessibilityIdentifier(labels.identifier)
            if let onClear, setting != nil, !capture.isRecording,
               let clearIdentifier = labels.clearIdentifier, let clearLabel = labels.clearLabel {
                Button(action: onClear) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(SecreteoDesign.secondaryText)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.secreteoPress(radius: 6))
                .settingsFocusRing(radius: 6)
                .accessibilityLabel(clearLabel)
                .accessibilityIdentifier(clearIdentifier)
                .help(clearLabel)
            }
        }
        .onDisappear(perform: capture.stop)
        // Leaving the window does not take the view down, and an armed recorder would keep listening.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            capture.stop()
        }
    }

    private func startRecording() {
        capture.start(onChange: onRecordingChange) {
            [NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                defer { capture.stop() }
                guard event.keyCode != UInt16(kVK_Escape) else { return nil }
                guard let setting = HotkeySetting.from(event: event) else {
                    NSSound.beep()  // combo without ⌘/⌥ would hijack typing
                    return nil
                }
                onRecord(setting)
                return nil
            }]
        }
    }
}
