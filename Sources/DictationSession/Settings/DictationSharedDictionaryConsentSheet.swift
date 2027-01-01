import SwiftUI

/// Explains what local dictionary sharing reads and writes before enabling it.
struct DictationSharedDictionaryConsentSheet: View {
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Share Dictionary With Portavoz")
                .font(.secreteo(.body, .bold))
            VStack(alignment: .leading, spacing: 6) {
                Text("Shared on this Mac")
                    .font(.secreteo(.footnote, .semibold))
                Text("Personal Vocabulary terms, Text Replacements, and deletions in an owner-only local file.")
                    .font(.secreteo(.footnote))
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Deleted terms and replacement triggers stay in that file for at least 90 days.")
                    .font(.secreteo(.footnote))
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings-dictation-dictionary-sync-retention")
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Not shared")
                    .font(.secreteo(.footnote, .semibold))
                Text("Dictation history, audio, shortcuts, and credentials stay inside Secreteo.")
                    .font(.secreteo(.footnote))
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Turning this off stops all reading and writing immediately.")
                .font(.secreteo(.micro))
                .foregroundStyle(SecreteoDesign.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("settings-dictation-dictionary-sync-cancel")
                Button("Share Dictionary", action: onConfirm)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("settings-dictation-dictionary-sync-confirm")
            }
        }
        .padding(20)
        .frame(width: 380)
        .tint(SecreteoDesign.tint)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-dictation-dictionary-sync-consent")
    }
}
