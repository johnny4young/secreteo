import Foundation
import DictationKit
import SpeechCore
import LiveSpeech

/// Session-local projection. Partial revisions do not rejoin the closed prefix;
/// the coalescer owns admission and tells us which prefix remains valid.
struct DictationTranscriptProjection {
    private let coalescer = CaptionCoalescer()
    private var captions: [TranscriptSegment] = []
    private var closedCount = 0
    private var volatilePreview: TranscriptSegment?
    private(set) var confirmedText = ""
    var hasProvisionalPreview: Bool { volatilePreview != nil }
    var partialText: String {
        if let preview = volatilePreview, preview.liveUpdateMode == .tokenPreview {
            return ((captions.last?.text ?? "") + preview.text).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return DictationAssembler.text(confirmed: captions.last?.text ?? "", partial: volatilePreview?.text ?? "")
    }
    var finalText: String {
        DictationAssembler.text(confirmed: confirmedText, partial: captions.last?.text ?? "")
    }

    /// Whether the caller needs to publish a new confirmed prefix. The tail is
    /// always read from the admitted rows, including same-count replacements.
    mutating func apply(_ segment: TranscriptSegment) -> Bool {
        if segment.liveUpdateMode == .tokenPreview {
            volatilePreview = segment.text.isEmpty ? nil : segment
            return false
        }
        if segment.liveUpdateMode == .tokenDelta || segment.liveUpdateMode == .tokenContinuation,
           volatilePreview?.liveUpdateMode == .tokenPreview {
            volatilePreview = nil
        }
        if segment.liveUpdateMode == .rangeRevision {
            if !segment.isFinal {
                volatilePreview = segment
                return false
            }
            if let preview = volatilePreview, segment.endTime > preview.startTime {
                volatilePreview = nil
            }
        }
        var segment = segment
        if segment.liveUpdateMode == .rangeRevision {
            segment.text = closingLastRow(with: segment.text)
        }
        guard let invalidated = coalescer.apply(segment, to: &captions) else { return false }
        let nextClosedCount = max(0, captions.count - 1)
        if invalidated < closedCount || nextClosedCount < closedCount {
            // A removed microphone echo can reopen a formerly closed remote
            // row. This uncommon correction invalidates the retained prefix.
            confirmedText = captions.prefix(nextClosedCount).map(\.text).joined(separator: " ")
        } else if nextClosedCount > closedCount {
            for row in captions[closedCount..<nextClosedCount] {
                if !confirmedText.isEmpty { confirmedText += " " }
                confirmedText += row.text
            }
        } else {
            return false
        }
        closedCount = nextClosedCount
        return true
    }

    /// Apple's vocabulary model opens a final with the punctuation that closes the previous one.
    /// It belongs to the open row even when that row is full or a pause came between.
    private mutating func closingLastRow(with text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let closing = DictationAssembler.leadingClosure(of: trimmed)
        guard !closing.isEmpty, let last = captions.last?.text.last else { return text }
        if last.isLetter || last.isNumber { captions[captions.count - 1].text += closing }
        return String(trimmed.dropFirst(closing.count))
    }
}
