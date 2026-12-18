import SwiftUI

/// Lists what an import would change before anything is written.
struct PortavozImportSheet: View {
    let changes: [PortavozPreferenceImport.Change]
    let skippedAtLimitCount: Int
    let onImport: () -> Void
    @Environment(\.dismiss) private var dismiss

    init(
        changes: [PortavozPreferenceImport.Change],
        skippedAtLimitCount: Int = 0,
        onImport: @escaping () -> Void
    ) {
        self.changes = changes
        self.skippedAtLimitCount = skippedAtLimitCount
        self.onImport = onImport
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import from Portavoz")
                .font(.headline)
            ForEach(changes) { change in
                Text(change.name)
                    .accessibilityIdentifier("settings-portavoz-import-item")
            }
            if skippedAtLimitCount > 0 {
                Text(
                    skippedAtLimitCount == 1
                        ? L10n.text("1 dictionary entry skipped at the limit.")
                        : L10n.format("%d dictionary entries skipped at the limit.", skippedAtLimitCount)
                )
                .font(.callout)
                .foregroundStyle(SecreteoDesign.secondaryText)
                .accessibilityIdentifier("settings-portavoz-import-skipped")
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("settings-portavoz-import-cancel")
                Button("Import") {
                    onImport()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("settings-portavoz-import-confirm")
            }
        }
        .padding(20)
        .frame(width: 340)
    }
}
