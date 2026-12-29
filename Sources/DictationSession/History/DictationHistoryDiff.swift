import DictationKit
import SwiftUI

/// Every change also differs without colour: weight for what was added, a strike for what was removed and dots under
/// what was replaced.
enum DictationHistoryDiffStyle {
    static func delivered(_ runs: [DictationTextDiff.Run]) -> AttributedString {
        styled(runs) { segment, kind in
            guard kind == .added else { return }
            segment.swiftUI.font = .secreteo(.lead, .semibold)
            segment.swiftUI.backgroundColor = SecreteoDesign.diffAddedWash
        }
    }

    static func heard(_ runs: [DictationTextDiff.Run]) -> AttributedString {
        styled(runs) { segment, kind in
            guard kind == .removed || kind == .replaced else { return }
            segment.swiftUI.backgroundColor = SecreteoDesign.diffRemovedWash
            segment.swiftUI.foregroundColor = kind == .replaced ? SecreteoDesign.text : SecreteoDesign.secondaryText
            if kind == .removed {
                segment.swiftUI.strikethroughStyle = Text.LineStyle(pattern: .solid, color: SecreteoDesign.notSent)
            } else {
                segment.swiftUI.underlineStyle = Text.LineStyle(pattern: .dot, color: SecreteoDesign.notSent)
            }
        }
    }

    /// VoiceOver reads neither weight nor strikes, so the changes are also named in words.
    static func deliveredSummary(_ runs: [DictationTextDiff.Run]) -> String? {
        changes(.added, in: runs).map { L10n.format("Added: %@", $0) }
    }

    static func heardSummary(_ runs: [DictationTextDiff.Run]) -> String? {
        let parts = [
            changes(.removed, in: runs).map { L10n.format("Removed: %@", $0) },
            changes(.replaced, in: runs).map { L10n.format("Replaced: %@", $0) }
        ].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: ". ")
    }

    private static func changes(_ kind: DictationTextDiff.Kind, in runs: [DictationTextDiff.Run]) -> String? {
        let texts = runs.filter { $0.kind == kind }.reduce(into: [String]()) { texts, run in
            if !texts.contains(run.text) { texts.append(run.text) }
        }
        return texts.isEmpty ? nil : texts.joined(separator: ", ")
    }

    private static func styled(
        _ runs: [DictationTextDiff.Run], style: (inout AttributedString, DictationTextDiff.Kind) -> Void
    ) -> AttributedString {
        runs.reduce(into: AttributedString()) { text, run in
            var segment = AttributedString(run.text)
            style(&segment, run.kind)
            text += segment
        }
    }
}

/// Names the changes of a text on a group around it, so the text itself still reads verbatim.
struct DictationHistoryDiffGroup: ViewModifier {
    let summary: String?
    let identifier: String

    func body(content: Content) -> some View {
        if let summary {
            VStack(alignment: .leading, spacing: 0) { content }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(summary)
                .accessibilityIdentifier(identifier)
        } else {
            content
        }
    }
}

/// A misheard word and its correction; its popover opens beside it, however long the row is.
struct DictationHistoryTeachChip: View {
    let rule: DictationReplacement
    let identifier: String
    let popover: (Binding<Bool>) -> DictationHistoryTeachPopover
    @State private var isShown = false

    private var name: String { L10n.format("Teach replacement: %@ to %@", rule.trigger, rule.replacement) }

    var body: some View {
        Button { isShown.toggle() } label: {
            Label("\(rule.trigger) → \(rule.replacement)" as String, systemImage: "text.badge.plus")
                .multilineTextAlignment(.leading)
        }
        // The small button never shrinks, so a long phrase would push the row out of the window.
        .buttonStyle(.secreteo(size: .compact))
        .dictationHistoryFocusRing()
        .help(name)
        .accessibilityLabel(name)
        .accessibilityIdentifier(identifier)
        .popover(isPresented: $isShown, arrowEdge: .bottom) { popover($isShown) }
    }
}
