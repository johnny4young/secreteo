import AppKit
import DictationKit
import SwiftUI

struct PackEntryItem: Identifiable, Equatable {
    let id: String
    let title: String
    var detail: String?
    var disabledReason: String?

    var isDisabledByRule: Bool { disabledReason != nil }

    var accessibilityText: String {
        var parts = [title]
        if let detail, !detail.isEmpty { parts.append(detail) }
        if let disabledReason, !disabledReason.isEmpty { parts.append(disabledReason) }
        return parts.joined(separator: " — ")
    }
}

/// A category's entries and which of them are chosen, never more than can be added.
struct PackEntryList {
    let entries: [PackEntryItem]
    /// Everything that fits when the whole category is ticked.
    let selectable: Set<String>
    let chosen: Set<String>
    private let fitting: ([String]) -> Set<String>

    /// `picked` is nil until the user touches the category: everything starts chosen when it all fits.
    init(entries: [PackEntryItem], picked: Set<String>?, fitting: @escaping ([String]) -> Set<String>) {
        self.entries = entries
        self.fitting = fitting
        let eligible = entries.filter { !$0.isDisabledByRule }.map(\.id)
        selectable = fitting(eligible)
        if let picked {
            chosen = fitting(eligible.filter(picked.contains))
        } else {
            chosen = selectable.count == eligible.count ? selectable : []
        }
    }

    init(entries: [PackEntryItem], picked: Set<String>?, slots: Int) {
        self.init(entries: entries, picked: picked) { Set($0.prefix(max(0, slots))) }
    }

    init(recipes: [DictationRecipe], beside stored: [DictationRecipe], picked: Set<String>?) {
        self.init(
            entries: recipes.map { PackEntryItem(id: $0.id, title: $0.name, detail: $0.instruction) },
            picked: picked
        ) { ids in
            let wanted = Set(ids)
            return Set(DictationPack.fittingRecipes(
                recipes.filter { wanted.contains($0.id) }, beside: stored).map(\.id))
        }
    }

    var allSelectableChosen: Bool { !selectable.isEmpty && chosen.count >= selectable.count }

    func canToggle(_ entry: PackEntryItem) -> Bool {
        chosen.contains(entry.id)
            || (!entry.isDisabledByRule && fitting(Array(chosen) + [entry.id]).count > chosen.count)
    }

    func toggledCategorySelection() -> Set<String> {
        allSelectableChosen ? [] : selectable
    }
}

struct PackEntrySection: View {
    let title: Text
    let list: PackEntryList
    let limit: Int
    let maxHeight: CGFloat
    let toggleIdentifier: String
    let countIdentifier: String
    let entryIdentifier: String
    @Binding var picked: Set<String>?
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle(isOn: Binding(
                    get: { list.allSelectableChosen },
                    set: { _ in picked = list.toggledCategorySelection() }
                )) {
                    title.font(.secreteo(.footnote, .semibold))
                }
                .toggleStyle(.checkbox)
                .disabled(list.selectable.isEmpty)
                .accessibilityIdentifier(toggleIdentifier)
                Spacer()
                Text(verbatim: L10n.format("%d of %d", list.chosen.count, limit))
                    .font(.secreteo(.micro))
                    .monospacedDigit()
                    .foregroundStyle(SecreteoDesign.secondaryText)
                    .accessibilityIdentifier(countIdentifier)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(list.entries) { entry in
                        row(entry)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .frame(maxHeight: maxHeight)
            .background(SecreteoDesign.field, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(SecreteoDesign.hairline, lineWidth: SecreteoDesign.borderWidth(contrast))
                    .allowsHitTesting(false)
            }
        }
    }

    private func row(_ entry: PackEntryItem) -> some View {
        Toggle(isOn: Binding(
            get: { list.chosen.contains(entry.id) },
            set: { picked = $0 ? list.chosen.union([entry.id]) : list.chosen.subtracting([entry.id]) }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: entry.title)
                    .font(.secreteo(.footnote, .medium))
                if let detail = entry.detail, !detail.isEmpty {
                    Text(verbatim: detail)
                        .font(.secreteo(.micro))
                        .foregroundStyle(SecreteoDesign.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let reason = entry.disabledReason, !reason.isEmpty {
                    Text(verbatim: reason)
                        .font(.secreteo(.micro))
                        .foregroundStyle(SecreteoDesign.notSent)
                }
            }
        }
        .toggleStyle(.checkbox)
        .disabled(!list.canToggle(entry))
        .accessibilityLabel(Text(verbatim: entry.accessibilityText))
        .accessibilityIdentifier(entryIdentifier)
    }
}

/// Captures the presenting sheet's own `NSWindow` so `NSSavePanel` attaches directly to it.
struct PackWindowAnchor: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ nsView: AnchorView, context: Context) {
        nsView.onWindow = onWindow
    }

    final class AnchorView: NSView {
        var onWindow: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindow?(window)
        }
    }
}
