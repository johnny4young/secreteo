import DictationKit
import SwiftUI

/// Lists what an import would change before anything is written. A dictionary list that does not fit
/// shows its entries, so the user picks the ones that take the free slots.
struct PortavozImportSheet: View {
    let offer: PortavozPreferenceImport?
    let editDictionary: () -> Void
    let onImport: (PortavozPreferenceImport.DictionaryEntries) -> Void
    /// Importing refreshes the offer while the sheet closes, so the closing sheet keeps what it showed.
    @State private var frozen: PortavozPreferenceImport?
    @State private var pickedVocabulary: Set<String>?
    @State private var pickedTriggers: Set<String>?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let shown = frozen ?? offer
        let changes = shown?.changes ?? []
        let skipped = shown?.skipped ?? DictationDictionaryBackup.Skipped()
        let vocabulary = vocabularyList(shown?.dictionary)
        let replacements = replacementList(shown?.dictionary)
        let summarized = changes.filter {
            !(vocabulary.isChoosing && $0.key == DictationController.vocabularyKey)
                && !(replacements.isChoosing && $0.key == DictationController.replacementsKey)
        }
        let maxHeight: CGFloat = vocabulary.isChoosing && replacements.isChoosing ? 132 : 168
        VStack(alignment: .leading, spacing: 12) {
            Text("Import from Portavoz")
                .font(.secreteo(.body, .bold))
            ForEach(summarized) { change in
                Text(change.name)
                    .accessibilityIdentifier("settings-portavoz-import-item")
            }
            if vocabulary.isChoosing {
                PortavozImportPicker(
                    title: Text("Vocabulary"), list: vocabulary, picked: $pickedVocabulary, maxHeight: maxHeight,
                    countIdentifier: "settings-portavoz-import-vocabulary-count",
                    entryIdentifier: "settings-portavoz-import-vocabulary-entry")
            }
            if replacements.isChoosing {
                PortavozImportPicker(
                    title: Text("Text Replacements"), list: replacements, picked: $pickedTriggers,
                    maxHeight: maxHeight,
                    countIdentifier: "settings-portavoz-import-replacements-count",
                    entryIdentifier: "settings-portavoz-import-replacements-entry")
            }
            ForEach(notAdded(vocabulary, replacements, skipped: skipped), id: \.self) { message in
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
                        onImport(entries(vocabulary, replacements, of: shown?.dictionary))
                        dismiss()
                    }
                    .disabled(summarized.isEmpty && vocabulary.chosen.isEmpty && replacements.chosen.isEmpty)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("settings-portavoz-import-confirm")
                }
            }
        }
        .padding(20)
        .frame(width: vocabulary.isChoosing || replacements.isChoosing ? 420 : 340)
    }

    // The offer takes all it can, so what it imports is also the number of slots the new entries have.
    private func vocabularyList(_ merged: DictationDictionaryBackup.MergeResult?) -> PortavozImportList {
        PortavozImportList(
            entries: (merged?.newVocabulary ?? []).map { .init(id: $0) },
            slots: merged?.importedVocabularyCount ?? 0, picked: pickedVocabulary)
    }

    private func replacementList(_ merged: DictationDictionaryBackup.MergeResult?) -> PortavozImportList {
        PortavozImportList(
            entries: (merged?.newReplacements ?? []).map {
                .init(id: $0.trigger, replacement: DictationDictionaryEditor.replacementSummary($0.replacement))
            },
            slots: merged?.importedReplacementCount ?? 0, picked: pickedTriggers)
    }

    private func entries(
        _ vocabulary: PortavozImportList, _ replacements: PortavozImportList,
        of merged: DictationDictionaryBackup.MergeResult?
    ) -> PortavozPreferenceImport.DictionaryEntries {
        .init(
            vocabulary: (merged?.newVocabulary ?? []).filter(vocabulary.chosen.contains),
            replacements: (merged?.newReplacements ?? []).filter { replacements.chosen.contains($0.trigger) })
    }

    private func notAdded(
        _ vocabulary: PortavozImportList, _ replacements: PortavozImportList,
        skipped: DictationDictionaryBackup.Skipped
    ) -> [String] {
        DictationDictionaryBackup.Skipped(
            vocabularyAtLimit: vocabulary.leftOut, replacementsAtLimit: replacements.leftOut,
            tooLong: skipped.tooLong, replacementsUnreadable: skipped.replacementsUnreadable
        ).messages
    }
}

private struct PortavozImportPicker: View {
    let title: Text
    let list: PortavozImportList
    @Binding var picked: Set<String>?
    let maxHeight: CGFloat
    let countIdentifier: String
    let entryIdentifier: String
    @State private var contentHeight: CGFloat = 0
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                title
                    .font(.secreteo(.footnote, .semibold))
                Spacer()
                if list.slots > 0 {
                    Text(L10n.format("%d of %d", list.chosen.count, list.slots))
                        .font(.secreteo(.micro))
                        .monospacedDigit()
                        .foregroundStyle(SecreteoDesign.secondaryText)
                        .accessibilityIdentifier(countIdentifier)
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(list.entries) { entry in
                        row(entry)
                            .accessibilityLabel(Text(verbatim: entry.label))
                            .accessibilityIdentifier(entryIdentifier)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .frame(height: min(contentHeight, maxHeight))
            .background(SecreteoDesign.field, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(SecreteoDesign.hairline, lineWidth: SecreteoDesign.borderWidth(contrast))
                    .allowsHitTesting(false)
            }
        }
    }

    /// With no free slot there is nothing to choose, so the entries that wait are plain text.
    @ViewBuilder
    private func row(_ entry: PortavozImportList.Entry) -> some View {
        if list.slots > 0 {
            Toggle(isOn: Binding(
                get: { list.chosen.contains(entry.id) },
                set: { picked = $0 ? list.chosen.union([entry.id]) : list.chosen.subtracting([entry.id]) }
            )) { face(entry) }
                .toggleStyle(.checkbox)
                .disabled(!list.canToggle(entry))
        } else {
            face(entry)
                .foregroundStyle(SecreteoDesign.secondaryText)
                .accessibilityElement(children: .ignore)
        }
    }

    private func face(_ entry: PortavozImportList.Entry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(verbatim: entry.id)
            if let replacement = entry.replacement {
                Image(systemName: "arrow.right")
                    .font(.caption2)
                    .foregroundStyle(SecreteoDesign.tertiaryText)
                Text(verbatim: replacement)
                    .font(.secreteo(.footnote, .medium))
            }
        }
        .font(.secreteo(.footnote))
        .lineLimit(4)
        .fixedSize(horizontal: false, vertical: true)
    }
}
