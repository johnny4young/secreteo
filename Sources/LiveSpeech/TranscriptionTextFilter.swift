import Foundation
import SpeechCore

/// Small, deterministic transcript hygiene rules for live dictation. They are
/// intentionally conservative: ASR should keep real words, but punctuation-only
/// deltas and character noise should not reach the text.
public enum TranscriptionTextFilter {
    private static let lexicalCharacters = CharacterSet.letters.union(.decimalDigits)
    private static let whitespace = CharacterSet.whitespacesAndNewlines
    private static let separators = whitespace.union(.punctuationCharacters)
    private static let space = Unicode.Scalar(" ")
    /// Whisper learned subtitle markers: a speaker label such as "JOHN
    /// MUELLER:" (one to three upper-case words, the first of three or more
    /// letters) or a leading dialogue dash.
    private static let captionMarker = try? NSRegularExpression(
        pattern: #"^(?:-+\s+|\p{Lu}{3,}(?:[ .'-]+\p{Lu}+){0,2}:\s+)"#)

    static func hasLexicalContent(_ text: String) -> Bool {
        TranscriptContentPolicy.hasLexicalContent(text)
    }

    static func normalizedPhrase(_ text: String) -> String {
        let folded = text.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: Locale(identifier: "en_US_POSIX"))
        var scalars = String.UnicodeScalarView()
        var previousWasSpace = true
        for scalar in folded.unicodeScalars {
            if lexicalCharacters.contains(scalar) {
                scalars.append(scalar)
                previousWasSpace = false
            } else if separators.contains(scalar) {
                guard !previousWasSpace else { continue }
                scalars.append(space)
                previousWasSpace = true
            }
        }
        return String(scalars).trimmingCharacters(in: .whitespaces)
    }

    static func strippingCaptionMarkers(_ text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = captionMarker?.firstMatch(in: text, range: range),
            let labelRange = Range(match.range, in: text)
        else { return text }
        return String(text[labelRange.upperBound...])
    }

    /// Low mic signal makes the live engine emit character noise —
    /// "DDDDD", "....", "kkkkkk" (field evidence, Jul 2026). A delta is
    /// noise when, after normalizing, every "word" is the same character
    /// repeated. Real words ("dado", "lll" inside a code name mixed with
    /// prose) never consist ONLY of such runs.
    public static func isCharacterNoise(_ text: String) -> Bool {
        let phrase = normalizedPhrase(text)
        guard !phrase.isEmpty else { return true }
        let words = phrase.split(separator: " ")
        return words.allSatisfy { word in
            guard let first = word.first else { return true }
            return word.count >= 3 && word.allSatisfy { $0 == first }
        }
    }
}
