import AppKit
import Carbon.HIToolbox
import SwiftUI

struct MouseButtonRecorder: View {
    @State private var capture = ShortcutCapture()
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
                capture.isRecording ? capture.stop() : startRecording()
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
            if button != MouseButtonSetting.off, !capture.isRecording {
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
        .onDisappear(perform: capture.stop)
        // Leaving the window does not take the view down, and an armed recorder would keep listening.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            capture.stop()
        }
    }

    private var currentLabel: String {
        if capture.isRecording { return L10n.text("Click a mouse button…") }
        if button == MouseButtonSetting.off { return L10n.text("Off") }
        return MouseButtonSetting.label(for: button)
    }

    private func startRecording() {
        capture.start(onChange: onRecordingChange) {
            let mouse = NSEvent.addLocalMonitorForEvents(matching: .otherMouseDown) { event in
                defer { capture.stop() }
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
                capture.stop()
                return nil
            }
            return [mouse, keys]
        }
    }
}
