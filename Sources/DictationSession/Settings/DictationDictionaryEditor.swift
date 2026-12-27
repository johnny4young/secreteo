import DictationKit
import SwiftUI

/// The deterministic tier of the dictation dictionary as Settings UI: a
/// quick-add row plus the current rules, grouped by the spelling they type.
/// Rules persist immediately on every change; the controller snapshots them
/// when the next session starts. Literal mode leaves the rules configured but
/// does not apply them, so they can be removed but not added.
struct DictationDictionaryEditor: View {
    private enum Field { case trigger, replacement }

    /// Read live: a correction learned from the dictation strip must not be lost
    /// when this editor saves its next change.
    let stored: DictationTextRules.DecodedReplacements
    let canAddRules: Bool
    let onUpdate: (([DictationReplacement]) -> [DictationReplacement]?) -> Bool
    let onReset: () -> Void
    @State private var newTrigger = ""
    @State private var newReplacement = ""
    @FocusState private var focusedField: Field?

    private var rules: [DictationReplacement] { stored.rules }

    var body: some View {
        if stored.isUnreadable {
            VStack(alignment: .leading, spacing: 6) {
                Text("Text Replacements")
                Text("Your text replacements could not be read. Dictation runs without them until you reset them.")
                    .font(.secreteo(.micro))
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings-dictation-dict-invalid")
                Button("Reset Text Replacements", action: onReset)
                    .accessibilityIdentifier("settings-dictation-dict-reset")
            }
        } else {
            editor
        }
    }

    private var editor: some View {
        LabeledContent("Text Replacements") {
            VStack(alignment: .trailing, spacing: 6) {
                HStack(alignment: .top, spacing: 6) {
                    TextField(
                        "",
                        text: $newTrigger,
                        prompt: Text("Heard"))
                        .frame(width: 100)
                        .focused($focusedField, equals: .trigger)
                        .onSubmit { focusedField = .replacement }
                        .accessibilityLabel(L10n.text("Heard"))
                        .accessibilityIdentifier("settings-dictation-dict-trigger")
                    TextField(
                        "",
                        text: $newReplacement,
                        prompt: Text("Type Instead"),
                        axis: .vertical)
                        .lineLimit(1...4)
                        .frame(minWidth: 112, maxWidth: 138)
                        .focused($focusedField, equals: .replacement)
                        .onSubmit {
                            guard canAdd else { return }
                            add()
                            focusedField = .trigger
                        }
                        .accessibilityLabel(L10n.text("Type Instead"))
                        .accessibilityIdentifier("settings-dictation-dict-replacement")
                    Button {
                        add()
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .foregroundStyle(canAdd ? SecreteoDesign.accent : SecreteoDesign.tertiaryText)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.secreteoPress(radius: 6))
                    .settingsFocusRing(radius: 6)
                    .padding(.top, 1)
                    .disabled(!canAdd)
                    .accessibilityLabel(L10n.text("Add Replacement"))
                    .accessibilityIdentifier("settings-dictation-dict-add")
                    .help(L10n.text("Add Replacement"))
                }
                .disabled(!canAddRules)
                if rules.count >= DictationDictionaryBackup.maximumReplacements || (hasInput && !canAdd) {
                    DictionaryLimitLabel(
                        count: rules.count, limit: DictationDictionaryBackup.maximumReplacements,
                        identifier: "settings-dictation-dict-limit")
                }
                // Replacements group the heard forms, and each heard form is
                // unique, so both are stable identities across deletes.
                ForEach(DictationTextRules.terms(rules), id: \.replacement) { term in
                    termRow(term)
                }
            }
        }
    }

    @ViewBuilder
    private func termRow(_ term: DictationTerm) -> some View {
        let label = replacementSummary(term.replacement)
        if term.heard.count <= 1 {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let heard = term.heard.first { heardChip(heard) }
                replacementTail(term, label: label)
            }
            .font(.secreteo(.footnote))
        } else {
            VStack(alignment: .trailing, spacing: 3) {
                TrailingFlowLayout(spacing: 6) {
                    ForEach(term.heard, id: \.self) { heard in
                        heardChip(heard)
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    replacementTail(term, label: label)
                }
            }
            .font(.secreteo(.footnote))
        }
    }

    private func heardChip(_ heard: String) -> some View {
        HStack(spacing: 2) {
            Text(heard)
                .lineLimit(1)
                .truncationMode(.tail)
            Button {
                remove(heard)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.secreteoPress(radius: 5))
            .settingsFocusRing(radius: 5)
            .accessibilityLabel(L10n.format("Remove “%@”", heard))
            .accessibilityIdentifier("settings-dictation-dict-remove")
            .help(L10n.format("Remove “%@”", heard))
        }
    }

    @ViewBuilder
    private func replacementTail(_ term: DictationTerm, label: String) -> some View {
        Image(systemName: "arrow.right")
            .font(.caption2)
            .foregroundStyle(SecreteoDesign.tertiaryText)
            .accessibilityHidden(true)
        Text(term.replacement)
            .fontWeight(.medium)
            .lineLimit(4)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
        Button {
            newReplacement = term.replacement
            newTrigger = ""
            focusedField = .trigger
        } label: {
            Image(systemName: "plus.circle")
                .foregroundStyle(SecreteoDesign.secondaryText)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.secreteoPress(radius: 5))
        .settingsFocusRing(radius: 5)
        .disabled(!canAddRules)
        .help(L10n.format("Add another way “%@” is heard", label))
        .accessibilityLabel(L10n.format("Add another way “%@” is heard", label))
        .accessibilityIdentifier("settings-dictation-dict-add-heard")
    }

    private func replacementSummary(_ replacement: String) -> String {
        let lines = replacement
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard let first = lines.first else { return replacement }
        return lines.count > 1 ? first + "…" : first
    }

    private var parsedTriggers: [String] {
        DictationTextRules.parseHeardTriggers(newTrigger)
    }

    private var trimmedReplacement: String {
        newReplacement.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var updatedRules: [DictationReplacement] {
        DictationTextRules.adding(heardInput: newTrigger, as: trimmedReplacement, into: rules)
    }

    private var hasInput: Bool { !parsedTriggers.isEmpty && !trimmedReplacement.isEmpty }

    private var canAdd: Bool {
        hasInput && DictationTextRules.fits(updatedRules.count, replacing: rules.count)
    }

    private func add() {
        guard canAdd else { return }
        let triggerInput = newTrigger
        let replacement = trimmedReplacement
        let saved = onUpdate { existing in
            let next = DictationTextRules.adding(heardInput: triggerInput, as: replacement, into: existing)
            return DictationTextRules.fits(next.count, replacing: existing.count) ? next : nil
        }
        guard saved else { return }
        newTrigger = ""
        newReplacement = ""
    }

    private func remove(_ heard: String) {
        _ = onUpdate { existing in existing.filter { $0.trigger != heard } }
    }
}

/// Wraps grouped heard-form chips right-aligned so adding several variants never overflows Settings.
private struct TrailingFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .greatestFiniteMagnitude
        let rows = layoutRows(maxWidth: maxWidth, subviews: subviews)
        let width = min(rows.map(\.width).max() ?? 0, maxWidth)
        let height = rows.enumerated().reduce(CGFloat(0)) { total, entry in
            total + entry.element.height + (entry.offset > 0 ? spacing : 0)
        }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        let rows = layoutRows(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            var x = max(bounds.minX, bounds.maxX - min(row.width, bounds.width))
            for item in row.items {
                let clampedWidth = min(item.size.width, bounds.width)
                let size = CGSize(width: clampedWidth, height: item.size.height)
                item.subview.place(
                    at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                    proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var items: [(subview: LayoutSubview, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func layoutRows(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        let itemProposal = ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil)
        var rows: [Row] = []
        var current = Row()
        for subview in subviews {
            let measured = subview.sizeThatFits(itemProposal)
            let size = CGSize(width: min(measured.width, maxWidth), height: measured.height)
            let needed = current.items.isEmpty ? size.width : current.width + spacing + size.width
            if !current.items.isEmpty, needed > maxWidth {
                rows.append(current)
                current = Row()
            }
            current.width = current.items.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.items.append((subview, size))
        }
        if !current.items.isEmpty { rows.append(current) }
        return rows
    }
}
