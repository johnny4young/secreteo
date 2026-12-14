import Foundation

/// Pure text assembly for system-wide dictation: confirmed rows + the
/// still-changing partial tail → the text that gets inserted. Lives here
/// (not in the app executable) so it is unit-testable.
public enum DictationAssembler {
    /// Opening marks that close the text before them, unlike the dot of ".NET" or ".5".
    public static func leadingClosure(of text: String) -> Substring {
        let marks = text.prefix { ".,;:!?…)".contains($0) }
        guard let next = text[marks.endIndex...].first else { return marks }
        return next.isLetter || next.isNumber ? "" : marks
    }

    public static func text(confirmed: String, partial: String) -> String {
        let pieces = [confirmed, partial]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if pieces.count == 2, !leadingClosure(of: pieces[1]).isEmpty {
            return pieces.joined()
        }
        return pieces.joined(separator: " ")
    }

    /// A dictation worth pasting carries at least one letter or digit. A
    /// noise artifact that decodes to bare punctuation ("." or "…") must
    /// never land in the target app.
    public static func hasLexicalContent(_ text: String) -> Bool {
        text.contains { $0.isLetter || $0.isNumber }
    }
}
