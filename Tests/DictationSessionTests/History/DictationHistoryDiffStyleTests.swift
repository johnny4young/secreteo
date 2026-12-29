import DictationKit
import SwiftUI
import Testing

@testable import DictationSession

struct DictationHistoryDiffStyleTests {
    @Test
    func deliveredStylesAddedRunsAndLeavesUnchangedUnstyled() {
        let runs: [DictationTextDiff.Run] = [
            .init(text: "Check the ", kind: .unchanged),
            .init(text: "Kubernetes", kind: .added),
            .init(text: " cluster", kind: .unchanged)
        ]
        let styled = DictationHistoryDiffStyle.delivered(runs)
        #expect(String(styled.characters) == "Check the Kubernetes cluster")

        let segments = Array(styled.runs)
        #expect(segments.count == 3)

        #expect(segments[0].swiftUI.font == nil)
        #expect(segments[0].swiftUI.foregroundColor == nil)
        #expect(segments[0].swiftUI.backgroundColor == nil)
        #expect(segments[0].swiftUI.strikethroughStyle == nil)

        #expect(segments[1].swiftUI.font == .secreteo(.lead, .semibold))
        #expect(segments[1].swiftUI.backgroundColor == SecreteoDesign.diffAddedWash)
        #expect(segments[1].swiftUI.strikethroughStyle == nil)

        #expect(segments[2].swiftUI.font == nil)
        #expect(segments[2].swiftUI.foregroundColor == nil)
        #expect(segments[2].swiftUI.backgroundColor == nil)
    }

    @Test
    func heardStrikesRemovedWordsAndDotsReplacedOnes() {
        let runs: [DictationTextDiff.Run] = [
            .init(text: "um,", kind: .removed),
            .init(text: " check ", kind: .unchanged),
            .init(text: "cubernetis", kind: .replaced)
        ]
        let styled = DictationHistoryDiffStyle.heard(runs)
        #expect(String(styled.characters) == "um, check cubernetis")

        let segments = Array(styled.runs)
        #expect(segments.count == 3)

        #expect(segments[0].swiftUI.foregroundColor == SecreteoDesign.secondaryText)
        #expect(segments[0].swiftUI.backgroundColor == SecreteoDesign.diffRemovedWash)
        #expect(
            segments[0].swiftUI.strikethroughStyle
                == Text.LineStyle(pattern: .solid, color: SecreteoDesign.notSent))

        #expect(segments[1].swiftUI.foregroundColor == nil)
        #expect(segments[1].swiftUI.backgroundColor == nil)
        #expect(segments[1].swiftUI.strikethroughStyle == nil)

        #expect(segments[2].swiftUI.foregroundColor == SecreteoDesign.text)
        #expect(segments[2].swiftUI.backgroundColor == SecreteoDesign.diffRemovedWash)
        #expect(segments[2].swiftUI.strikethroughStyle == nil)
        #expect(
            segments[2].swiftUI.underlineStyle == Text.LineStyle(pattern: .dot, color: SecreteoDesign.notSent),
            "replaced words must stand out without colour")
    }

    @Test
    func changesAreNamedInWordsForVoiceOver() {
        let diff = DictationTextDiff(original: "um, check cubernetis or cubernetis", delivered: "Check Kubernetes or Kubernetes")
        #expect(DictationHistoryDiffStyle.deliveredSummary(diff.deliveredRuns) == "Added: Kubernetes")
        #expect(DictationHistoryDiffStyle.heardSummary(diff.originalRuns) == "Removed: um,. Replaced: cubernetis")

        let same = DictationTextDiff(original: "Ship it", delivered: "Ship it")
        #expect(DictationHistoryDiffStyle.deliveredSummary(same.deliveredRuns) == nil)
        #expect(DictationHistoryDiffStyle.heardSummary(same.originalRuns) == nil)
    }

    @Test @MainActor
    func aLongChipWrapsInsteadOfWideningTheRow() {
        let rule = DictationReplacement(
            trigger: "anti gravity work space", replacement: "AntigravityWorkspace for macOS developers")
        let chips = SettingsFlow {
            DictationHistoryTeachChip(rule: rule, identifier: "chip") { _ in
                DictationHistoryTeachPopover(
                    sourceText: "", vocabulary: [], replacementCount: 0, canSaveRule: { _, _ in true },
                    onCancel: {}, onSave: { _, _ in }, heard: "", replacement: "")
            }
        }
        let size = NSHostingController(rootView: chips).sizeThatFits(in: CGSize(width: 240, height: 1_000))
        #expect(size.width <= 240)
    }

    @Test @MainActor
    func knownCorrectionsNeverHideANewOne() {
        let rules = (1...8).map { DictationReplacement(trigger: "heard \($0)", replacement: "Term\($0)") }
        let known = Set(rules.prefix(6).map(\.trigger))
        #expect(DictationHistoryDiffStyle.teachable(rules) { heard, _ in !known.contains(heard) } == rules.suffix(2))
        #expect(DictationHistoryDiffStyle.teachable(rules) { _, _ in true } == Array(rules.prefix(6)))
    }

    @Test @MainActor
    func closingBeforeTheComparisonEndsKeepsTheRowClosed() async {
        let comparison = DictationHistoryComparison()
        comparison.toggle(original: "eh ship it", delivered: "Ship it")
        let first = comparison.task
        comparison.toggle(original: "eh ship it", delivered: "Ship it")
        await first?.value
        #expect(comparison.diff == nil)

        comparison.toggle(original: "eh ship it", delivered: "Ship it")
        await comparison.task?.value
        #expect(comparison.diff != nil)
        comparison.toggle(original: "eh ship it", delivered: "Ship it")
        #expect(comparison.diff == nil)
    }
}
