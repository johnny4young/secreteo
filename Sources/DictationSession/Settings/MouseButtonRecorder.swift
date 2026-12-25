import AppKit
import Carbon.HIToolbox
import SwiftUI

struct MouseButtonRecorder: View {
    @State private var recording = false
    @State private var monitors: [Any] = []
    let button: Int
    let onRecord: (Int) -> Void
    var onRecordingChange: (Bool) -> Void = { _ in }

    var body: some View {
        HStack {
            Text("Push-to-Talk Mouse Button")
                .accessibilityHidden(true)
            Spacer()
            Image(systemName: "computermouse")
                .foregroundStyle(SecreteoDesign.secondaryText)
                .accessibilityHidden(true)
            Button {
                recording ? stopRecording() : startRecording()
            } label: {
                Text(currentLabel)
                    .font(.secreteo(.body, design: .monospaced))
                    .frame(minWidth: 90)
            }
            .accessibilityLabel(Text("Push-to-Talk Mouse Button"))
            .accessibilityValue(Text(currentLabel))
            .accessibilityHint(
                L10n.text("Press Space or Return, then click a mouse button to set it, or Escape to cancel."))
            .accessibilityIdentifier("settings-dictation-mouse-recorder")
            if button != MouseButtonSetting.off, !recording {
                Button {
                    onRecord(MouseButtonSetting.off)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(SecreteoDesign.secondaryText)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.secreteoPress(radius: 6))
                .settingsFocusRing(radius: 6)
                .accessibilityLabel(L10n.text("Remove the Push-to-Talk Mouse Button"))
                .accessibilityIdentifier("settings-dictation-mouse-clear")
                .help(L10n.text("Remove the Push-to-Talk Mouse Button"))
            }
        }
        .onDisappear(perform: stopRecording)
        // Leaving the window does not take the view down, and an armed recorder would keep listening.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            stopRecording()
        }
    }

    private var currentLabel: String {
        if recording { return L10n.text("Click a mouse button…") }
        if button == MouseButtonSetting.off { return L10n.text("Off") }
        return MouseButtonSetting.label(for: button)
    }

    private func startRecording() {
        recording = true
        onRecordingChange(true)
        let mouse = NSEvent.addLocalMonitorForEvents(matching: .otherMouseDown) { event in
            defer { stopRecording() }
            let candidate = event.buttonNumber
            guard MouseButtonSetting.isEligible(candidate) else {
                NSSound.beep()
                return nil
            }
            onRecord(candidate)
            return nil
        }
        let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == UInt16(kVK_Escape) else { return event }
            stopRecording()
            return nil
        }
        monitors = [mouse, keys].compactMap { $0 }
    }

    private func stopRecording() {
        let wasRecording = recording
        recording = false
        for monitor in monitors {
            NSEvent.removeMonitor(monitor)
        }
        monitors = []
        if wasRecording { onRecordingChange(false) }
    }
}
