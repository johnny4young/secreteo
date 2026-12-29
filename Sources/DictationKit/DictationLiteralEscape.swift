import Foundation

/// "Literal nueva línea" writes the words "nueva línea" instead of a line break. Each kept phrase travels through the
/// Clean passes as one private-use character, so none of them can read it, and returns at the end.
struct DictationLiteralEscape {
    let text: String
    private(set) var phrases: [String] = []

    private static let marks = UInt32(0xF0000)...0xFFFFD
    /// Enough for "literal w w w punto ejemplo punto com barra docs".
    private static let maximumWords = 12

    /// "A literal question mark" names the mark, so the word stays.
    private static let determiners: Set<String> = [
        "a", "an", "the", "this", "that", "un", "una", "el", "la", "este", "esta"
    ]
    /// After these "literal" is an adjective, and a command that follows is still a command.
    private static let describedWords: Set<String> = [
        "string", "is", "very", "so", "too", "es", "muy", "traducci\u{F3}n", "sentido", "cita", "significado",
        "interpretaci\u{F3}n", "transcripci\u{F3}n", "texto"
    ]

    private static let expression = try? NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}])literal[ \t]+(?=[\p{L}\p{N}.])"#, options: [.caseInsensitive])
    private static let commandExpression: NSRegularExpression? = {
        let phrases = DictationTextRules.paragraphCommands + DictationTextRules.lineBreakCommands
            + DictationCleanCommands.terminalPunctuation.flatMap(\.phrases)
            + DictationCleanCommands.openParenPhrases + DictationCleanCommands.closeParenPhrases
            + DictationCleanCommands.selfCorrectionCues + DictationCleanCommands.parallelRepairCues.map(\.canonical)
        return DictationTextRules.wholeWordExpression(for: phrases.sorted { $0.count > $1.count })
    }()
    private static let addressExpression = try? NSRegularExpression(
        pattern: #"(?:https?|www|w[ .,]+w|[^\s]+[ \t]+(?:dot|punto))(?![\p{L}\p{N}])"#, options: [.caseInsensitive])

    /// `triggers` finds the user's own replacements, which win over an escape they touch.
    init(
        _ rawText: String, triggers: (String) -> [Range<String.Index>], preservesCodeTokens: Bool,
        lexicon: DictationLexicon
    ) {
        let source = rawText.precomposedStringWithCanonicalMapping
        guard rawText.utf8.count <= DictationSpokenQuantities.maximumBytes, let expression = Self.expression,
              !source.unicodeScalars.contains(where: { Self.marks.contains($0.value) }) else {
            text = rawText
            return
        }
        let owned = triggers(source)
        var masked = ""
        var copied = source.startIndex
        for match in expression.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
            guard let word = Range(match.range, in: source), word.lowerBound >= copied else { continue }
            let previous = DictationCleanCommands.previousWord(before: word.lowerBound, in: source) ?? ""
            guard !Self.describedWords.contains(previous),
                  let end = Self.phraseEnd(
                      from: word.upperBound, in: source, preservesCodeTokens: preservesCodeTokens, lexicon: lexicon),
                  !owned.contains(where: { $0.overlaps(word.lowerBound..<end) }),
                  let mark = Unicode.Scalar(Self.marks.lowerBound + UInt32(phrases.count)) else { continue }
            let start = Self.determiners.contains(previous) ? word.lowerBound : word.upperBound
            masked += source[copied..<word.lowerBound]
            masked.unicodeScalars.append(mark)
            phrases.append(String(source[start..<end]))
            copied = end
        }
        text = phrases.isEmpty ? rawText : masked + source[copied...]
    }

    func restoring(_ text: String) -> String {
        guard !phrases.isEmpty else { return text }
        var result = ""
        for scalar in text.unicodeScalars {
            if Self.marks.contains(scalar.value) {
                result += phrases[Int(scalar.value - Self.marks.lowerBound)]
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    /// Where the longest command, address, mention or amount at `start` ends; nil when an ordinary word follows.
    private static func phraseEnd(
        from start: String.Index, in text: String, preservesCodeTokens: Bool, lexicon: DictationLexicon
    ) -> String.Index? {
        let ends = wordEnds(from: start, in: text)
        guard let last = ends.last else { return nil }
        let phrase = String(text[start..<last])
        let full = NSRange(phrase.startIndex..., in: phrase)
        var lengths = [commandExpression?.firstMatch(in: phrase, options: .anchored, range: full)?.range.length ?? 0]
        var edits = DictationSpokenQuantities.edits(in: phrase)
        if preservesCodeTokens { edits += DictationCodeMentions.edits(in: phrase, lexicon: lexicon) }
        lengths += edits.filter { $0.range.lowerBound == phrase.startIndex }.map { phrase[$0.range].utf16.count }
        if addressExpression?.firstMatch(in: phrase, options: .anchored, range: full) != nil {
            let address = ends.reversed().map { String(text[start..<$0]) }.first { words in
                let written = DictationSpokenDomains.applying(to: words, claimed: { _ in false }, lexicon: lexicon)
                return written != words && !written.contains(where: \.isWhitespace)
            }
            lengths.append(address?.utf16.count ?? 0)
        }
        let length = lengths.max() ?? 0
        return length > 0 ? text.utf16.index(start, offsetBy: length) : nil
    }

    /// The ends of the next words on this line, without the punctuation that closes them.
    private static func wordEnds(from start: String.Index, in text: String) -> [String.Index] {
        var ends: [String.Index] = []
        var rest = text[start...]
        while ends.count < maximumWords, let first = rest.first, !first.isNewline {
            let word = rest.prefix { !$0.isWhitespace }
            let kept = word.reversed().drop { ".,;:!?".contains($0) }.count
            if kept > 0 { ends.append(text.index(word.startIndex, offsetBy: kept)) }
            rest = rest[word.endIndex...].drop { $0 == " " || $0 == "\t" }
        }
        return ends
    }
}
