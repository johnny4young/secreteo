import AppKit
import Carbon.HIToolbox
import SwiftUI

/// "Click, press your combo": a minimal hotkey recorder. While armed, a
/// LOCAL key monitor captures the next combination; Esc cancels.
struct HotkeyRecorder: View {
    @State private var recording = false
    @State private var monitor: Any?
    let setting: HotkeySetting
    let onRecord: (HotkeySetting) -> Void
    let onRecordingChange: (Bool) -> Void

    var body: some View {
        HStack {
            Text("Dictation Shortcut")
                .accessibilityHidden(true)
            Spacer()
            Button {
                recording ? stopRecording() : startRecording()
            } label: {
                Group {
                    if recording {
                        Text("Press keys…")
                            .foregroundStyle(SecreteoDesign.accent)
                    } else {
                        SettingsKeyCaps(shortcut: setting.label)
                    }
                }
                // The gaps between the keys take the click too.
                .contentShape(Rectangle())
            }
            .buttonStyle(.secreteoPress(radius: 6, outset: 4))
            .settingsFocusRing(radius: 6, inset: -4)
            .accessibilityLabel(Text("Dictation Shortcut"))
            .accessibilityValue(recording ? L10n.text("Press keys…") : setting.label)
            .accessibilityHint(L10n.text("Press Space or Return to record a new shortcut, or Escape to cancel."))
            .accessibilityIdentifier("settings-dictation-hotkey-recorder")
        }
        .onDisappear(perform: stopRecording)
        // Leaving the window does not take the view down, and an armed recorder would keep listening.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            stopRecording()
        }
    }

    private func startRecording() {
        recording = true
        onRecordingChange(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            defer { stopRecording() }
            guard event.keyCode != UInt16(kVK_Escape) else { return nil }
            guard let setting = HotkeySetting.from(event: event) else {
                NSSound.beep()  // combo without ⌘/⌥ would hijack typing
                return nil
            }
            onRecord(setting)
            return nil
        }
    }

    private func stopRecording() {
        if recording { onRecordingChange(false) }
        recording = false
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}
