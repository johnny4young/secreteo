import DictationKit
import SwiftUI

/// Lists what an import would change before anything is written, letting the user pick which
/// entries take the remaining slots when a capped dictionary list overflows.
struct PortavozImportSheet: View {
    let offer: PortavozPreferenceImport?
    let editDictionary: () -> Void
    let onImport: (DictationDictionaryMerge.Selection) -> Void
    /// Importing refreshes the offer while the sheet closes, so the closing sheet keeps what it showed.
    @State private var frozen: PortavozPreferenceImport?
    @State private var selectedVocabulary: Set<String>
    @State private var selectedReplacements: Set<String>
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorSchemeContrast) private var contrast

    init(
        offer: PortavozPreferenceImport?,
        editDictionary: @escaping () -> Void,
        onImport: @escaping (DictationDictionaryMerge.Selection) -> Void
    ) {
        self.offer = offer
        self.editDictionary = editDictionary
        self.onImport = onImport
        let plan = offer?.dictionaryPlan
        _selectedVocabulary = State(initialValue: Self.initialVocabularySelection(for: plan))
        _selectedReplacements = State(initialValue: Self.initialReplacementSelection(for: plan))
    }

    var body: some View {
        let shown = frozen ?? offer
        let plan = shown?.dictionaryPlan ?? .empty
        let showsPicker = plan.vocabularyOverflows || plan.replacementsOverflow
        let changes = otherChanges(shown: shown, plan: plan)
        let skipped = displayedSkipped(shown: shown, plan: plan)
        VStack(alignment: .leading, spacing: 12) {
            Text("Import from Portavoz")
                .font(.secreteo(.body, .bold))
            ForEach(changes) { change in
                Text(change.name)
                    .accessibilityIdentifier("settings-portavoz-import-item")
            }
            if plan.vocabularyOverflows {
                vocabularyPickerSection(plan: plan, bothOverflow: plan.replacementsOverflow)
            }
            if plan.replacementsOverflow {
                replacementsPickerSection(plan: plan, bothOverflow: plan.vocabularyOverflows)
            }
            ForEach(skipped.messages, id: \.self) { message in
                Text(message)
                    .font(.secreteo(.footnote))
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .accessibilityIdentifier("settings-portavoz-import-skipped")
            }
            actionRow(shown: shown, plan: plan, otherChanges: changes, skipped: skipped)
        }
        .padding(20)
        .frame(width: showsPicker ? 420 : 340)
        .onChange(of: offer?.dictionaryPlan) { oldPlan, newPlan in
            guard frozen == nil else { return }
            reconcileSelections(from: oldPlan, to: newPlan)
        }
    }

    @ViewBuilder
    private func actionRow(
        shown: PortavozPreferenceImport?,
        plan: DictationDictionaryMerge.Plan,
        otherChanges: [PortavozPreferenceImport.Change],
        skipped: DictationDictionaryBackup.Skipped
    ) -> some View {
        let canImport = !otherChanges.isEmpty
            || (plan.vocabularyOverflows && plan.vocabularyFreeSlots > 0 && !selectedVocabulary.isEmpty)
            || (plan.replacementsOverflow && plan.replacementFreeSlots > 0 && !selectedReplacements.isEmpty)
        HStack {
            Spacer()
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("settings-portavoz-import-cancel")
            if otherChanges.isEmpty, !plan.hasSelectableEntries, skipped.hitsLimit {
                Button("Edit Dictionary", action: editDictionary)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("settings-portavoz-import-edit-dictionary")
            } else {
                Button("Import") {
                    let selection = DictationDictionaryMerge.Selection(
                        vocabulary: plan.vocabularyOverflows ? selectedVocabulary : nil,
                        replacementTriggers: plan.replacementsOverflow ? selectedReplacements : nil)
                    frozen = shown
                    onImport(selection)
                    dismiss()
                }
                .disabled(!canImport)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("settings-portavoz-import-confirm")
            }
        }
    }

    @ViewBuilder
    private func vocabularyPickerSection(plan: DictationDictionaryMerge.Plan, bothOverflow: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Vocabulary")
                    .font(.secreteo(.footnote, .semibold))
                Spacer()
                if plan.vocabularyFreeSlots > 0 {
                    let count = min(selectedVocabulary.count, plan.vocabularyFreeSlots)
                    Text(L10n.format("%d of %d", count, plan.vocabularyFreeSlots))
                        .font(.secreteo(.micro))
                        .monospacedDigit()
                        .foregroundStyle(SecreteoDesign.secondaryText)
                        .accessibilityIdentifier("settings-portavoz-import-vocabulary-count")
                }
            }
            entryScrollBox(count: plan.vocabularyCandidates.count, bothOverflow: bothOverflow) {
                if plan.vocabularyFreeSlots > 0 {
                    ForEach(plan.vocabularyCandidates, id: \.self) { term in
                        let isSelected = selectedVocabulary.contains(term)
                        Toggle(isOn: vocabularyBinding(for: term, maxCount: plan.vocabularyFreeSlots)) {
                            Text(verbatim: term)
                                .font(.secreteo(.footnote))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .toggleStyle(.checkbox)
                        .disabled(!isSelected && selectedVocabulary.count >= plan.vocabularyFreeSlots)
                        .accessibilityLabel(Text(verbatim: term))
                        .accessibilityIdentifier("settings-portavoz-import-vocabulary-entry")
                    }
                } else {
                    ForEach(plan.vocabularyCandidates, id: \.self) { term in
                        Text(verbatim: term)
                            .font(.secreteo(.footnote))
                            .foregroundStyle(SecreteoDesign.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .accessibilityIdentifier("settings-portavoz-import-waiting-entry")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func replacementsPickerSection(plan: DictationDictionaryMerge.Plan, bothOverflow: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Text Replacements")
                    .font(.secreteo(.footnote, .semibold))
                Spacer()
                if plan.replacementFreeSlots > 0 {
                    let count = min(selectedReplacements.count, plan.replacementFreeSlots)
                    Text(L10n.format("%d of %d", count, plan.replacementFreeSlots))
                        .font(.secreteo(.micro))
                        .monospacedDigit()
                        .foregroundStyle(SecreteoDesign.secondaryText)
                        .accessibilityIdentifier("settings-portavoz-import-replacements-count")
                }
            }
            entryScrollBox(count: plan.replacementCandidates.count, bothOverflow: bothOverflow) {
                if plan.replacementFreeSlots > 0 {
                    ForEach(plan.replacementCandidates, id: \.trigger) { rule in
                        let isSelected = selectedReplacements.contains(rule.trigger)
                        let summary = DictationDictionaryEditor.replacementSummary(rule.replacement)
                        Toggle(isOn: replacementBinding(for: rule.trigger, maxCount: plan.replacementFreeSlots)) {
                            replacementRowLabel(trigger: rule.trigger, summary: summary)
                        }
                        .toggleStyle(.checkbox)
                        .disabled(!isSelected && selectedReplacements.count >= plan.replacementFreeSlots)
                        .accessibilityLabel(Text(verbatim: "\(rule.trigger) → \(summary)"))
                        .accessibilityIdentifier("settings-portavoz-import-replacement-entry")
                    }
                } else {
                    ForEach(plan.replacementCandidates, id: \.trigger) { rule in
                        let summary = DictationDictionaryEditor.replacementSummary(rule.replacement)
                        replacementRowLabel(trigger: rule.trigger, summary: summary)
                            .foregroundStyle(SecreteoDesign.secondaryText)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Text(verbatim: "\(rule.trigger) → \(summary)"))
                            .accessibilityIdentifier("settings-portavoz-import-waiting-entry")
                    }
                }
            }
        }
    }

    private func replacementRowLabel(trigger: String, summary: String) -> some View {
        HStack(spacing: 5) {
            Text(verbatim: trigger)
                .font(.secreteo(.footnote))
                .lineLimit(1)
                .truncationMode(.tail)
            Image(systemName: "arrow.right")
                .font(.caption2)
                .foregroundStyle(SecreteoDesign.tertiaryText)
                .accessibilityHidden(true)
            Text(verbatim: summary)
                .font(.secreteo(.footnote, .medium))
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private func entryScrollBox<Content: View>(
        count: Int, bothOverflow: Bool, @ViewBuilder content: () -> Content
    ) -> some View {
        let maxHeight: CGFloat = bothOverflow ? 132 : 168
        let height = min(CGFloat(count) * 22 + 12, maxHeight)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .frame(height: height)
        .background(SecreteoDesign.field, in: RoundedRectangle(cornerRadius: 8))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(SecreteoDesign.hairline, lineWidth: SecreteoDesign.borderWidth(contrast))
                .allowsHitTesting(false)
        }
    }

    private func vocabularyBinding(for term: String, maxCount: Int) -> Binding<Bool> {
        Binding(
            get: { selectedVocabulary.contains(term) },
            set: { isOn in
                if isOn {
                    if selectedVocabulary.count < maxCount { selectedVocabulary.insert(term) }
                } else {
                    selectedVocabulary.remove(term)
                }
            })
    }

    private func replacementBinding(for trigger: String, maxCount: Int) -> Binding<Bool> {
        Binding(
            get: { selectedReplacements.contains(trigger) },
            set: { isOn in
                if isOn {
                    if selectedReplacements.count < maxCount { selectedReplacements.insert(trigger) }
                } else {
                    selectedReplacements.remove(trigger)
                }
            })
    }

    private func otherChanges(
        shown: PortavozPreferenceImport?, plan: DictationDictionaryMerge.Plan
    ) -> [PortavozPreferenceImport.Change] {
        (shown?.changes ?? []).filter { change in
            if plan.vocabularyOverflows, change.key == DictationController.vocabularyKey { return false }
            if plan.replacementsOverflow, change.key == DictationController.replacementsKey { return false }
            return true
        }
    }

    private func displayedSkipped(
        shown: PortavozPreferenceImport?, plan: DictationDictionaryMerge.Plan
    ) -> DictationDictionaryBackup.Skipped {
        let base = shown?.skipped ?? DictationDictionaryBackup.Skipped()
        guard plan.vocabularyOverflows || plan.replacementsOverflow else { return base }
        let vocabSelected = plan.vocabularyFreeSlots > 0
            ? min(selectedVocabulary.count, plan.vocabularyFreeSlots) : 0
        let rulesSelected = plan.replacementFreeSlots > 0
            ? min(selectedReplacements.count, plan.replacementFreeSlots) : 0
        let vocabSkipped = plan.vocabularyOverflows
            ? max(0, plan.vocabularyCandidates.count - vocabSelected)
            : base.vocabularyAtLimit
        let rulesSkipped = plan.replacementsOverflow
            ? max(0, plan.replacementCandidates.count - rulesSelected)
            : base.replacementsAtLimit
        return DictationDictionaryBackup.Skipped(
            vocabularyAtLimit: vocabSkipped,
            replacementsAtLimit: rulesSkipped,
            tooLong: base.tooLong)
    }

    private func reconcileSelections(
        from oldPlan: DictationDictionaryMerge.Plan?, to newPlan: DictationDictionaryMerge.Plan?
    ) {
        guard let newPlan else {
            selectedVocabulary = []
            selectedReplacements = []
            return
        }
        guard let oldPlan else {
            selectedVocabulary = Self.initialVocabularySelection(for: newPlan)
            selectedReplacements = Self.initialReplacementSelection(for: newPlan)
            return
        }
        if !newPlan.vocabularyOverflows || newPlan.vocabularyFreeSlots == 0 {
            selectedVocabulary = []
        } else if !oldPlan.vocabularyOverflows || oldPlan.vocabularyFreeSlots == 0 {
            selectedVocabulary = Self.initialVocabularySelection(for: newPlan)
        } else {
            let kept = newPlan.vocabularyCandidates.filter { selectedVocabulary.contains($0) }
            selectedVocabulary = Set(kept.prefix(newPlan.vocabularyFreeSlots))
        }
        if !newPlan.replacementsOverflow || newPlan.replacementFreeSlots == 0 {
            selectedReplacements = []
        } else if !oldPlan.replacementsOverflow || oldPlan.replacementFreeSlots == 0 {
            selectedReplacements = Self.initialReplacementSelection(for: newPlan)
        } else {
            let kept = newPlan.replacementCandidates.map(\.trigger).filter { selectedReplacements.contains($0) }
            selectedReplacements = Set(kept.prefix(newPlan.replacementFreeSlots))
        }
    }

    private static func initialVocabularySelection(for plan: DictationDictionaryMerge.Plan?) -> Set<String> {
        guard let plan, plan.vocabularyOverflows else { return [] }
        return Set(plan.vocabularyCandidates.prefix(plan.vocabularyFreeSlots))
    }

    private static func initialReplacementSelection(for plan: DictationDictionaryMerge.Plan?) -> Set<String> {
        guard let plan, plan.replacementsOverflow else { return [] }
        return Set(plan.replacementCandidates.prefix(plan.replacementFreeSlots).map(\.trigger))
    }
}
