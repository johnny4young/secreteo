import DictationKit
import SwiftUI

/// Polish recipes: the four built-ins can only be duplicated; custom ones are edited here.
struct DictationRecipeSettings: View {
    let model: DictationTextSettingsModel
    @State private var draft: DictationRecipe?

    var body: some View {
        Group {
            if model.hasInvalidRecipes {
                Text("Your recipes could not be read. Polish uses the built-in ones until you reset them.")
                    .font(.secreteo(.micro))
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings-dictation-recipes-invalid")
                Button("Reset Recipes") { model.resetRecipes() }
                    .accessibilityIdentifier("settings-dictation-recipe-reset")
            }
            ForEach(model.recipes) { recipe in row(recipe) }
            Button("New Recipe…") {
                draft = DictationRecipe(id: UUID().uuidString, name: "", instruction: "")
            }
            .buttonStyle(SecreteoLinkStyle())
            .settingsFocusRing(radius: 5, inset: -4)
            .disabled(!model.canAddRecipe)
            .accessibilityIdentifier("settings-dictation-recipe-new")
            // On the row that always shows, so the editor outlives a recipe row it replaces.
            .sheet(item: $draft) { recipe in
                DictationRecipeEditor(recipe: recipe) { saved in model.saveRecipe(saved) }
            }
        }
    }

    private func row(_ recipe: DictationRecipe) -> some View {
        let recipeName = DictationTextModePicker.name(of: recipe)
        return HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: recipeName)
                    .fontWeight(.semibold)
                Text(verbatim: recipe.instruction)
                    .font(.secreteo(.micro))
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .lineLimit(2)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("settings-dictation-recipe-" + recipe.id)
            Spacer()
            if recipe.isBuiltIn {
                Button("Duplicate") {
                    draft = DictationRecipe(
                        id: UUID().uuidString, name: recipeName,
                        instruction: recipe.instruction)
                }
                .buttonStyle(SecreteoLinkStyle())
                .settingsFocusRing(radius: 5, inset: -4)
                .disabled(!model.canAddRecipe)
                .accessibilityLabel(L10n.format("Duplicate %@", recipeName))
                .accessibilityIdentifier("settings-dictation-recipe-duplicate-" + recipe.id)
            } else {
                Button("Edit") { draft = recipe }
                    .buttonStyle(SecreteoLinkStyle())
                    .settingsFocusRing(radius: 5, inset: -4)
                    .accessibilityLabel(L10n.format("Edit %@", recipeName))
                    .accessibilityIdentifier("settings-dictation-recipe-edit-" + recipe.id)
                Button("Delete", role: .destructive) { model.deleteRecipe(id: recipe.id) }
                    .buttonStyle(.secreteoPress(radius: 5, outset: 4))
                    .settingsFocusRing(radius: 5, inset: -4)
                    .font(.secreteo(.body, .semibold))
                    .foregroundStyle(SecreteoDesign.notSent)
                    .accessibilityLabel(L10n.format("Delete %@", recipeName))
                    .accessibilityIdentifier("settings-dictation-recipe-delete-" + recipe.id)
            }
        }
    }
}

struct DictationRecipeEditor: View {
    enum Field { case name, instruction, cancel, save }

    @Environment(\.dismiss) private var dismiss
    let save: (DictationRecipe) -> Bool
    @State private var recipe: DictationRecipe
    @State private var failed = false
    @FocusState private var focusedField: Field?

    init(recipe: DictationRecipe, save: @escaping (DictationRecipe) -> Bool) {
        _recipe = State(initialValue: recipe)
        self.save = save
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Polish Recipe")
                .font(.secreteo(.body, .bold))
            TextField("Name", text: $recipe.name, prompt: Text("Status update"))
                .textFieldStyle(.roundedBorder)
                .focused($focusedField, equals: .name)
                .accessibilityLabel(Text("Name"))
                .accessibilityIdentifier("dictation-recipe-name")
            if trimmed.name.count > DictationRecipe.maximumNameLength {
                Text(L10n.format(
                    "%d of %d characters", trimmed.name.count, DictationRecipe.maximumNameLength))
                    .font(.secreteo(.micro, .medium))
                    .foregroundStyle(SecreteoDesign.notSent)
                    .accessibilityIdentifier("dictation-recipe-name-count")
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Instruction")
                TextEditor(text: $recipe.instruction)
                    .font(.secreteo(.body))
                    .frame(height: 92)
                    .focused($focusedField, equals: .instruction)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(SecreteoDesign.controlBorder))
                    .overlay {
                        if focusedField == .instruction {
                            SettingsFocusOutline(radius: 6, inset: -2)
                        }
                    }
                    .onKeyPress(keys: [.tab], phases: [.down]) { press in
                        let chord = press.modifiers.chord
                        guard chord.subtracting(.shift).isEmpty else { return .ignored }
                        focusedField = Self.tabTarget(
                            backward: chord.contains(.shift), canSave: trimmed.isValid,
                            buttonsTakeFocus: NSApp.isFullKeyboardAccessEnabled)
                        return .handled
                    }
                    .accessibilityLabel(Text("Instruction"))
                    .accessibilityIdentifier("dictation-recipe-instruction")
                Text(L10n.format(
                    "%d of %d characters", trimmed.instruction.count, DictationRecipe.maximumInstructionLength))
                    .font(.secreteo(.micro, .medium))
                    .foregroundStyle(
                        trimmed.instruction.count > DictationRecipe.maximumInstructionLength
                            ? SecreteoDesign.notSent : SecreteoDesign.secondaryText)
                    .accessibilityIdentifier("dictation-recipe-instruction-count")
            }
            if failed {
                Text("This recipe could not be saved.")
                    .font(.secreteo(.micro))
                    .foregroundStyle(SecreteoDesign.notSent)
                    .accessibilityIdentifier("dictation-recipe-error")
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .focused($focusedField, equals: .cancel)
                    .accessibilityIdentifier("dictation-recipe-cancel")
                Button("Save") {
                    if save(trimmed) { dismiss() } else { failed = true }
                }
                .keyboardShortcut(.defaultAction)
                .focused($focusedField, equals: .save)
                .disabled(!trimmed.isValid)
                .accessibilityIdentifier("dictation-recipe-save")
            }
        }
        .padding(20)
        .frame(width: 420)
        .tint(SecreteoDesign.tint)
    }

    /// Buttons join the key loop only with keyboard navigation on; otherwise Tab wraps to the name.
    nonisolated static func tabTarget(backward: Bool, canSave: Bool, buttonsTakeFocus: Bool) -> Field {
        if backward || !buttonsTakeFocus { return .name }
        return canSave ? .save : .cancel
    }

    private var trimmed: DictationRecipe {
        DictationRecipe(
            id: recipe.id, name: recipe.name.trimmingCharacters(in: .whitespacesAndNewlines),
            instruction: recipe.instruction.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
