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

/// Slot-capped selection model for vocabulary, replacements, and export categories.
struct DictationPackSlotList {
    let entries: [PackEntryItem]
    let slots: Int
    let chosen: Set<String>

    init(entries: [PackEntryItem], slots: Int, picked: Set<String>?, defaultSelectAllIfFits: Bool) {
        self.entries = entries
        self.slots = max(0, slots)
        let eligible = entries.filter { !$0.isDisabledByRule }.map(\.id)
        if let picked {
            chosen = Set(eligible.filter(picked.contains).prefix(self.slots))
        } else if defaultSelectAllIfFits, eligible.count <= self.slots {
            chosen = Set(eligible)
        } else {
            chosen = []
        }
    }

    var eligibleIDs: [String] { entries.filter { !$0.isDisabledByRule }.map(\.id) }
    var selectableLimit: Int { min(eligibleIDs.count, slots) }
    var allSelectableChosen: Bool { selectableLimit > 0 && chosen.count == selectableLimit }

    func canToggle(_ entry: PackEntryItem) -> Bool {
        guard !entry.isDisabledByRule, slots > 0 else { return false }
        return chosen.contains(entry.id) || chosen.count < slots
    }

    func toggledCategorySelection() -> Set<String> {
        allSelectableChosen ? [] : Set(eligibleIDs.prefix(slots))
    }
}

/// Recipe selection model that enforces both recipe count and encoded UTF-8 byte caps.
struct DictationPackRecipeList {
    let storedRecipes: [DictationRecipe]
    let recipes: [DictationRecipe]
    let entries: [PackEntryItem]
    let slots: Int
    let chosen: Set<String>

    init(storedRecipes: [DictationRecipe], incoming: [DictationRecipe], picked: Set<String>?) {
        self.storedRecipes = storedRecipes
        recipes = incoming
        entries = incoming.map { PackEntryItem(id: $0.id, title: $0.name, detail: $0.instruction) }
        slots = max(0, DictationRecipe.maximumCustomRecipes - storedRecipes.count)
        let allFit = Self.fits(storedRecipes, adding: incoming)
        if let picked {
            var accepted = Set<String>()
            var combined = storedRecipes
            for recipe in incoming where picked.contains(recipe.id) {
                let candidate = combined + [recipe]
                if candidate.count <= DictationRecipe.maximumCustomRecipes
                    && DictationPack.encodedRecipeBytes(candidate) <= DictationRecipe.maximumEncodedBytes {
                    combined = candidate
                    accepted.insert(recipe.id)
                }
            }
            chosen = accepted
        } else if allFit {
            chosen = Set(incoming.map(\.id))
        } else {
            chosen = []
        }
    }

    var chosenRecipes: [DictationRecipe] { recipes.filter { chosen.contains($0.id) } }
    var maxSelectableIDs: Set<String> {
        var accepted = Set<String>()
        var combined = storedRecipes
        for recipe in recipes {
            let candidate = combined + [recipe]
            if candidate.count <= DictationRecipe.maximumCustomRecipes
                && DictationPack.encodedRecipeBytes(candidate) <= DictationRecipe.maximumEncodedBytes {
                combined = candidate
                accepted.insert(recipe.id)
            }
        }
        return accepted
    }

    var allSelectableChosen: Bool {
        let cap = maxSelectableIDs
        return !cap.isEmpty && chosen == cap
    }

    func canToggle(_ entry: PackEntryItem) -> Bool {
        if chosen.contains(entry.id) { return true }
        guard slots > 0, let recipe = recipes.first(where: { $0.id == entry.id }) else { return false }
        let candidate = storedRecipes + chosenRecipes + [recipe]
        return candidate.count <= DictationRecipe.maximumCustomRecipes
            && DictationPack.encodedRecipeBytes(candidate) <= DictationRecipe.maximumEncodedBytes
    }

    func toggledCategorySelection() -> Set<String> {
        allSelectableChosen ? [] : maxSelectableIDs
    }

    private static func fits(_ stored: [DictationRecipe], adding incoming: [DictationRecipe]) -> Bool {
        let combined = stored + incoming
        return combined.count <= DictationRecipe.maximumCustomRecipes
            && DictationPack.encodedRecipeBytes(combined) <= DictationRecipe.maximumEncodedBytes
    }
}

struct PackEntrySection: View {
    let title: Text
    let countText: String?
    let entries: [PackEntryItem]
    let chosen: Set<String>
    let categorySelected: Bool
    let categoryDisabled: Bool
    let maxHeight: CGFloat
    let toggleIdentifier: String
    let countIdentifier: String
    let entryIdentifier: String
    let canToggle: (PackEntryItem) -> Bool
    let onToggleCategory: () -> Void
    let onToggleEntry: (PackEntryItem, Bool) -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle(isOn: Binding(get: { categorySelected }, set: { _ in onToggleCategory() })) {
                    title.font(.secreteo(.footnote, .semibold))
                }
                .toggleStyle(.checkbox)
                .disabled(categoryDisabled)
                .accessibilityIdentifier(toggleIdentifier)
                Spacer()
                if let countText {
                    Text(verbatim: countText)
                        .font(.secreteo(.micro))
                        .monospacedDigit()
                        .foregroundStyle(SecreteoDesign.secondaryText)
                        .accessibilityIdentifier(countIdentifier)
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(entries) { entry in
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
            get: { chosen.contains(entry.id) },
            set: { onToggleEntry(entry, $0) }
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
        .disabled(!canToggle(entry))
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
