import DictationKit
import SwiftUI

enum DictationHistoryDiffStyle {
    static func delivered(_ runs: [DictationTextDiff.Run]) -> AttributedString {
        build(runs) { segment, kind in
            guard kind == .added else { return }
            segment.swiftUI.font = .secreteo(.lead, .semibold)
            segment.swiftUI.foregroundColor = SecreteoDesign.text
            segment.swiftUI.backgroundColor = SecreteoDesign.diffAddedWash
        }
    }

    static func heard(_ runs: [DictationTextDiff.Run]) -> AttributedString {
        build(runs) { segment, kind in
            switch kind {
            case .removed:
                segment.swiftUI.foregroundColor = SecreteoDesign.secondaryText
                segment.swiftUI.backgroundColor = SecreteoDesign.diffRemovedWash
                segment.swiftUI.strikethroughStyle = Text.LineStyle(
                    pattern: .solid, color: SecreteoDesign.notSent)
            case .replaced:
                segment.swiftUI.foregroundColor = SecreteoDesign.text
                segment.swiftUI.backgroundColor = SecreteoDesign.diffRemovedWash
            case .unchanged, .added:
                break
            }
        }
    }

    static func chipLabel(
        for candidate: DictationTextDiff.TeachCandidate,
        maxSegmentLength: Int = 24
    ) -> String {
        let heard = truncate(candidate.heard, limit: maxSegmentLength)
        let delivered = truncate(candidate.delivered, limit: maxSegmentLength)
        return "\(heard) → \(delivered)"
    }

    private static func build(
        _ runs: [DictationTextDiff.Run],
        style: (inout AttributedString, DictationTextDiff.RunKind) -> Void
    ) -> AttributedString {
        var result = AttributedString()
        for run in runs {
            var segment = AttributedString(run.text)
            style(&segment, run.kind)
            result.append(segment)
        }
        return result
    }

    private static func truncate(_ value: String, limit: Int) -> String {
        guard limit > 1, value.count > limit else { return value }
        return String(value.prefix(limit - 1)) + "…"
    }
}
