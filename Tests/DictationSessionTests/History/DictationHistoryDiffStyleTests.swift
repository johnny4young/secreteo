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
        #expect(segments[1].swiftUI.foregroundColor == SecreteoDesign.text)
        #expect(segments[1].swiftUI.backgroundColor == SecreteoDesign.diffAddedWash)
        #expect(segments[1].swiftUI.strikethroughStyle == nil)

        #expect(segments[2].swiftUI.font == nil)
        #expect(segments[2].swiftUI.foregroundColor == nil)
        #expect(segments[2].swiftUI.backgroundColor == nil)
    }

    @Test
    func heardStylesRemovedWithStrikethroughAndReplacedWithoutStrikethrough() {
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
    }

    @Test
    func chipLabelKeepsShortSegmentsAndTruncatesLongSegments() {
        let short = DictationTextDiff.TeachCandidate(heard: "con osos", delivered: "Cognosos")
        #expect(DictationHistoryDiffStyle.chipLabel(for: short) == "con osos → Cognosos")

        let long = DictationTextDiff.TeachCandidate(
            heard: "anti gravity work space manager",
            delivered: "AntigravityWorkspaceManager")
        let label = DictationHistoryDiffStyle.chipLabel(for: long, maxSegmentLength: 12)
        #expect(label == "anti gravit… → Antigravity…")
    }
}
