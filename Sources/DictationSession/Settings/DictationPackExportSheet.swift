import AppKit
import DictationKit
import SwiftUI

/// Selective export sheet; starts empty with a blank author field so every shared item is chosen explicitly.
struct DictationPackExportSheet: View {
    let snapshot: PackExportSnapshot
    let onSave: (DictationPack.Metadata?, PackExportSelection, NSWindow?) async -> PackSaveOutcome
    let onExported: (String) -> Void
    @State private var name = ""
    @State private var packDescription = ""
    @State private var languages = ""
    @State private var author = ""
    @State private var pickedVocabulary: Set<String> = []
    @State private var pickedReplacements: Set<String> = []
    @State private var pickedRecipeIDs: Set<String> = []
    @State private var errorMessage: String?
    @State private var isSaving = false
    @State private var sheetWindow: NSWindow?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let vocabulary = vocabularyList
        let replacements = replacementList
        let recipes = recipeList
        let tooLongCount = snapshot.overlongVocabularyTerms.count
            + snapshot.overlongReplacementTriggers.count
            + snapshot.overlongRecipeIDs.count
        let canExport = !isSaving
            && (!vocabulary.chosen.isEmpty || !replacements.chosen.isEmpty || !recipes.chosen.isEmpty)
        VStack(alignment: .leading, spacing: 12) {
            Text("Export Pack")
                .font(.secreteo(.body, .bold))
            metadataFields
            if !vocabulary.entries.isEmpty {
                PackEntrySection(
                    title: Text("Vocabulary"),
                    countText: L10n.format("%d of %d", vocabulary.chosen.count, vocabulary.selectableLimit),
                    entries: vocabulary.entries,
                    chosen: vocabulary.chosen,
                    categorySelected: vocabulary.allSelectableChosen,
                    categoryDisabled: vocabulary.selectableLimit == 0,
                    maxHeight: 112,
                    toggleIdentifier: "settings-pack-export-vocabulary-toggle",
                    countIdentifier: "settings-pack-export-vocabulary-count",
                    entryIdentifier: "settings-pack-export-vocabulary-entry",
                    canToggle: vocabulary.canToggle,
                    onToggleCategory: { pickedVocabulary = vocabulary.toggledCategorySelection() },
                    onToggleEntry: { entry, isOn in
                        pickedVocabulary = isOn
                            ? vocabulary.chosen.union([entry.id])
                            : vocabulary.chosen.subtracting([entry.id])
                    })
            }
            if snapshot.replacementsUnreadable {
                Text("Your saved Text Replacements could not be read.")
                    .font(.secreteo(.footnote))
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .accessibilityIdentifier("settings-pack-export-replacements-unreadable")
            } else if !replacements.entries.isEmpty {
                PackEntrySection(
                    title: Text("Text Replacements"),
                    countText: L10n.format("%d of %d", replacements.chosen.count, replacements.selectableLimit),
                    entries: replacements.entries,
                    chosen: replacements.chosen,
                    categorySelected: replacements.allSelectableChosen,
                    categoryDisabled: replacements.selectableLimit == 0,
                    maxHeight: 112,
                    toggleIdentifier: "settings-pack-export-replacements-toggle",
                    countIdentifier: "settings-pack-export-replacements-count",
                    entryIdentifier: "settings-pack-export-replacements-entry",
                    canToggle: replacements.canToggle,
                    onToggleCategory: { pickedReplacements = replacements.toggledCategorySelection() },
                    onToggleEntry: { entry, isOn in
                        pickedReplacements = isOn
                            ? replacements.chosen.union([entry.id])
                            : replacements.chosen.subtracting([entry.id])
                    })
            }
            if snapshot.recipesUnreadable {
                Text("Your saved Polish Recipes could not be read.")
                    .font(.secreteo(.footnote))
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .accessibilityIdentifier("settings-pack-export-recipes-unreadable")
            } else if !recipes.entries.isEmpty {
                PackEntrySection(
                    title: Text("Polish Recipes"),
                    countText: L10n.format("%d of %d", recipes.chosen.count, recipes.selectableLimit),
                    entries: recipes.entries,
                    chosen: recipes.chosen,
                    categorySelected: recipes.allSelectableChosen,
                    categoryDisabled: recipes.selectableLimit == 0,
                    maxHeight: 120,
                    toggleIdentifier: "settings-pack-export-recipes-toggle",
                    countIdentifier: "settings-pack-export-recipes-count",
                    entryIdentifier: "settings-pack-export-recipes-entry",
                    canToggle: recipes.canToggle,
                    onToggleCategory: { pickedRecipeIDs = recipes.toggledCategorySelection() },
                    onToggleEntry: { entry, isOn in
                        pickedRecipeIDs = isOn
                            ? recipes.chosen.union([entry.id])
                            : recipes.chosen.subtracting([entry.id])
                    })
            }
            if tooLongCount > 0 {
                Text(L10n.format("Exceeds pack limits: %d.", tooLongCount))
                    .font(.secreteo(.micro))
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .accessibilityIdentifier("settings-pack-export-too-long")
            }
            if let errorMessage {
                Text(verbatim: errorMessage)
                    .font(.secreteo(.micro))
                    .foregroundStyle(SecreteoDesign.notSent)
                    .accessibilityIdentifier("settings-pack-export-error")
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSaving)
                    .accessibilityIdentifier("settings-pack-export-cancel")
                Button("Export…") {
                    savePack(vocabulary: vocabulary.chosen, replacements: replacements.chosen, recipes: recipes.chosen)
                }
                .disabled(!canExport)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("settings-pack-export-confirm")
            }
        }
        .padding(20)
        .frame(width: 460)
        .background(PackWindowAnchor { sheetWindow = $0 })
        .tint(SecreteoDesign.tint)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-pack-export-sheet")
    }

    private var metadataFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(Text("Name"))
                .accessibilityIdentifier("settings-pack-export-name")
            TextField("Description", text: $packDescription)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(Text("Description"))
                .accessibilityIdentifier("settings-pack-export-description")
            HStack(spacing: 8) {
                TextField("Languages", text: $languages)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel(Text("Languages"))
                    .accessibilityIdentifier("settings-pack-export-languages")
                TextField("Author", text: $author)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel(Text("Author"))
                    .accessibilityIdentifier("settings-pack-export-author")
            }
        }
    }

    private var vocabularyList: DictationPackSlotList {
        DictationPackSlotList(
            entries: snapshot.vocabulary.map { term in
                PackEntryItem(
                    id: term,
                    title: term,
                    disabledReason: snapshot.overlongVocabularyTerms.contains(term)
                        ? L10n.text("Too long for a pack") : nil)
            },
            slots: DictationDictionaryBackup.maximumVocabularyTerms,
            picked: pickedVocabulary,
            defaultSelectAllIfFits: false)
    }

    private var replacementList: DictationPackSlotList {
        DictationPackSlotList(
            entries: snapshot.replacements.map { rule in
                PackEntryItem(
                    id: rule.trigger,
                    title: rule.trigger,
                    detail: rule.replacement,
                    disabledReason: snapshot.overlongReplacementTriggers.contains(rule.trigger)
                        ? L10n.text("Too long for a pack") : nil)
            },
            slots: DictationDictionaryBackup.maximumReplacements,
            picked: pickedReplacements,
            defaultSelectAllIfFits: false)
    }

    private var recipeList: DictationPackSlotList {
        DictationPackSlotList(
            entries: snapshot.recipes.map { recipe in
                PackEntryItem(
                    id: recipe.id,
                    title: recipe.name,
                    detail: recipe.instruction,
                    disabledReason: snapshot.overlongRecipeIDs.contains(recipe.id)
                        ? L10n.text("Too long for a pack") : nil)
            },
            slots: DictationRecipe.maximumCustomRecipes,
            picked: pickedRecipeIDs,
            defaultSelectAllIfFits: false)
    }

    private func savePack(vocabulary: Set<String>, replacements: Set<String>, recipes: Set<String>) {
        guard !isSaving else { return }
        errorMessage = nil
        let parsedLanguages = languages.split(separator: ",").map(String.init)
        let metadata: DictationPack.Metadata?
        do {
            metadata = try DictationPack.Metadata(
                name: name,
                description: packDescription,
                languages: parsedLanguages,
                author: author).validated()
        } catch {
            errorMessage = L10n.text("Check the pack details and try again.")
            return
        }
        let selection = PackExportSelection(
            vocabulary: vocabulary, replacements: replacements, recipeIDs: recipes)
        isSaving = true
        Task {
            defer { isSaving = false }
            let outcome = await onSave(metadata, selection, sheetWindow)
            guard !Task.isCancelled else { return }
            if outcome.saved {
                if let message = outcome.message { onExported(message) }
                dismiss()
            } else if let message = outcome.message {
                errorMessage = message
            }
        }
    }
}
