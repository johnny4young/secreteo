import DictationKit
import SwiftUI

/// Lists what an import would change before anything is written.
struct PortavozImportSheet: View {
    let offer: PortavozPreferenceImport?
    let editDictionary: () -> Void
    let onImport: () -> Void
    /// Importing refreshes the offer while the sheet closes, so the closing sheet keeps what it showed.
    @State private var frozen: PortavozPreferenceImport?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let shown = frozen ?? offer
        let changes = shown?.changes ?? []
        let skipped = shown?.skipped ?? DictationDictionaryBackup.Skipped()
        VStack(alignment: .leading, spacing: 12) {
            Text("Import from Portavoz")
                .font(.secreteo(.body, .bold))
            ForEach(changes) { change in
                Text(change.name)
                    .accessibilityIdentifier("settings-portavoz-import-item")
            }
            ForEach(skipped.messages, id: \.self) { message in
                Text(message)
                    .font(.secreteo(.footnote))
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings-portavoz-import-skipped")
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("settings-portavoz-import-cancel")
                if changes.isEmpty, skipped.needsDictionaryEdit {
                    Button("Edit Dictionary", action: editDictionary)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("settings-portavoz-import-edit-dictionary")
                } else {
                    Button("Import") {
                        frozen = shown
                        onImport()
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("settings-portavoz-import-confirm")
                }
            }
        }
        .padding(20)
        .frame(width: 340)
    }
}
