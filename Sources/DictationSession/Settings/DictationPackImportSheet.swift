import DictationKit
import SwiftUI

/// Selective preview sheet shown before any pack entry is merged into local settings.
struct DictationPackImportSheet: View {
    let preview: PackImportPreview
    let onConfirm: (PackImportSelection) -> Void
    @State private var pickedVocabulary: Set<String>?
    @State private var pickedReplacements: Set<String>?
    @State private var pickedRecipeIDs: Set<String>?
    @State private var hasConfirmed = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let vocabulary = vocabularyList
        let replacements = replacementList
        let recipes = recipeList
        let notices = statusNotices
        VStack(alignment: .leading, spacing: 12) {
            Text("Import Pack")
                .font(.secreteo(.body, .bold))
            if let metadata = preview.pack.metadata {
                metadataView(metadata)
            }
            if !vocabulary.entries.isEmpty {
                PackEntrySection(
                    title: Text("Vocabulary"),
                    countText: L10n.format("%d of %d", vocabulary.chosen.count, vocabulary.slots),
                    entries: vocabulary.entries,
                    chosen: vocabulary.chosen,
                    categorySelected: vocabulary.allSelectableChosen,
                    categoryDisabled: vocabulary.selectableLimit == 0,
                    maxHeight: 132,
                    toggleIdentifier: "settings-pack-import-vocabulary-toggle",
                    countIdentifier: "settings-pack-import-vocabulary-count",
                    entryIdentifier: "settings-pack-import-vocabulary-entry",
                    canToggle: vocabulary.canToggle,
                    onToggleCategory: { pickedVocabulary = vocabulary.toggledCategorySelection() },
                    onToggleEntry: { entry, isOn in
                        pickedVocabulary = isOn
                            ? vocabulary.chosen.union([entry.id])
                            : vocabulary.chosen.subtracting([entry.id])
                    })
            }
            if !replacements.entries.isEmpty {
                PackEntrySection(
                    title: Text("Text Replacements"),
                    countText: L10n.format("%d of %d", replacements.chosen.count, replacements.slots),
                    entries: replacements.entries,
                    chosen: replacements.chosen,
                    categorySelected: replacements.allSelectableChosen,
                    categoryDisabled: replacements.selectableLimit == 0,
                    maxHeight: 150,
                    toggleIdentifier: "settings-pack-import-replacements-toggle",
                    countIdentifier: "settings-pack-import-replacements-count",
                    entryIdentifier: "settings-pack-import-replacements-entry",
                    canToggle: replacements.canToggle,
                    onToggleCategory: { pickedReplacements = replacements.toggledCategorySelection() },
                    onToggleEntry: { entry, isOn in
                        pickedReplacements = isOn
                            ? replacements.chosen.union([entry.id])
                            : replacements.chosen.subtracting([entry.id])
                    })
            }
            if !recipes.entries.isEmpty {
                PackEntrySection(
                    title: Text("Polish Recipes"),
                    countText: L10n.format("%d of %d", recipes.chosen.count, recipes.slots),
                    entries: recipes.entries,
                    chosen: recipes.chosen,
                    categorySelected: recipes.allSelectableChosen,
                    categoryDisabled: recipes.maxSelectableIDs.isEmpty,
                    maxHeight: 160,
                    toggleIdentifier: "settings-pack-import-recipes-toggle",
                    countIdentifier: "settings-pack-import-recipes-count",
                    entryIdentifier: "settings-pack-import-recipes-entry",
                    canToggle: recipes.canToggle,
                    onToggleCategory: { pickedRecipeIDs = recipes.toggledCategorySelection() },
                    onToggleEntry: { entry, isOn in
                        pickedRecipeIDs = isOn
                            ? recipes.chosen.union([entry.id])
                            : recipes.chosen.subtracting([entry.id])
                    })
            }
            ForEach(notices, id: \.self) { notice in
                Text(verbatim: notice)
                    .font(.secreteo(.footnote))
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings-pack-import-notice")
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("settings-pack-import-cancel")
                Button("Import") {
                    guard !hasConfirmed else { return }
                    hasConfirmed = true
                    onConfirm(PackImportSelection(
                        vocabulary: vocabulary.chosen,
                        replacements: replacements.chosen,
                        recipeIDs: recipes.chosen))
                    dismiss()
                }
                .disabled(
                    hasConfirmed
                        || (vocabulary.chosen.isEmpty && replacements.chosen.isEmpty && recipes.chosen.isEmpty))
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("settings-pack-import-confirm")
            }
        }
        .padding(20)
        .frame(width: 460)
        .tint(SecreteoDesign.tint)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-pack-import-sheet")
    }

    private func metadataView(_ metadata: DictationPack.Metadata) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let name = metadata.name {
                Text(verbatim: name)
                    .font(.secreteo(.footnote, .semibold))
            }
            if let description = metadata.description {
                Text(verbatim: description)
                    .font(.secreteo(.micro))
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let metaParts = [
                metadata.author,
                metadata.languages.map { $0.joined(separator: ", ") }
            ].compactMap { $0 }
            if !metaParts.isEmpty {
                Text(verbatim: metaParts.joined(separator: " · "))
                    .font(.secreteo(.micro))
                    .foregroundStyle(SecreteoDesign.secondaryText)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings-pack-import-metadata")
    }

    private var vocabularyList: DictationPackSlotList {
        DictationPackSlotList(
            entries: preview.merge.newVocabulary.map { PackEntryItem(id: $0, title: $0) },
            slots: preview.merge.vocabularySlots,
            picked: pickedVocabulary,
            defaultSelectAllIfFits: true)
    }

    private var replacementList: DictationPackSlotList {
        DictationPackSlotList(
            entries: preview.merge.newReplacements.map {
                PackEntryItem(id: $0.trigger, title: $0.trigger, detail: $0.replacement)
            },
            slots: preview.merge.replacementSlots,
            picked: pickedReplacements,
            defaultSelectAllIfFits: true)
    }

    private var recipeList: DictationPackRecipeList {
        DictationPackRecipeList(
            storedRecipes: preview.storedRecipes,
            incoming: preview.merge.newRecipes,
            picked: pickedRecipeIDs)
    }

    private var statusNotices: [String] {
        var lines: [String] = []
        let duplicateTotal = preview.merge.duplicateVocabularyCount
            + preview.merge.duplicateReplacementCount
            + preview.merge.duplicateRecipeCount
        if duplicateTotal > 0 {
            lines.append(L10n.format("Already in your library: %d.", duplicateTotal))
        }
        if preview.merge.existingRecipeIDConflicts > 0 {
            lines.append(L10n.format("Kept yours (same ID): %d.", preview.merge.existingRecipeIDConflicts))
        }
        lines.append(contentsOf: preview.merge.skipped.messages)
        return lines
    }
}
