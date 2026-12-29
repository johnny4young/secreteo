import Foundation

/// "Literal nueva línea" writes the words "nueva línea" instead of a line break. Each kept phrase travels through the
/// Clean passes as one private-use character, so none of them can read it, and returns at the end.
struct DictationLiteralEscape {
    let text: String
    private(set) var phrases: [String] = []
    private var phrasesByMark: [Unicode.Scalar: String] = [:]

    private static let marks = UInt32(0xF0000)...0xFFFFD
    /// Enough for "literal w w w punto ejemplo punto com barra docs".
    private static let maximumWords = 12

    /// "A literal question mark" names the mark, so the word stays.
    private static let determiners: Set<String> = [
        "a", "an", "the", "this", "that", "un", "una", "el", "la", "este", "esta"
    ]
    /// "Literal" escapes after one of these or where a sentence starts. Anywhere else it is a word of its own, as in
    /// "a string literal" and "costó literal veinte dólares".
    private static let verbs: Set<String> = [
        "type", "types", "write", "writes", "say", "says", "dictate", "insert", "put", "add", "print", "enter",
        "spell", "use", "keep", "show", "include", "escribe", "escribes", "escribir", "escriba", "escribo", "di",
        "dice", "decir", "diga", "dicta", "dictar", "pon", "poner", "ponga", "agrega", "agregar", "a\u{F1}ade",
        "a\u{F1}adir", "inserta", "insertar", "teclea", "teclear", "imprime", "usa", "usar", "muestra", "incluye"
    ]
    /// These continue an earlier escape: "type literal new line and literal new paragraph".
    private static let conjunctions: Set<String> = ["and", "or", "then", "y", "o", "luego"]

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

    /// `triggers` finds the user's own replacements, which win over an escape they touch. The passes may also insert
    /// `insertions`, whose characters are never used as marks: icon fonts share that range.
    init(
        _ rawText: String, triggers: (String) -> [Range<String.Index>], insertions: [String] = [],
        preservesCodeTokens: Bool, lexicon: DictationLexicon
    ) {
        let source = rawText.precomposedStringWithCanonicalMapping
        let full = NSRange(source.startIndex..., in: source)
        guard rawText.utf8.count <= DictationSpokenQuantities.maximumBytes,
              let matches = Self.expression?.matches(in: source, range: full), !matches.isEmpty else {
            text = rawText
            return
        }
        let used = Set(([source] + insertions).flatMap(\.unicodeScalars).filter { Self.marks.contains($0.value) })
        var freeMarks = Self.marks.lazy.compactMap(Unicode.Scalar.init).filter { !used.contains($0) }.makeIterator()
        let owned = triggers(source)
        var masked = ""
        var copied = source.startIndex
        for match in matches {
            guard let word = Range(match.range, in: source), word.lowerBound >= copied else { continue }
            // The few words before it, without the pauses a recognizer writes.
            let head = DictationTextRules.droppingFillerWords(String(source[copied..<word.lowerBound].suffix(80)))
                .trimmingCharacters(in: CharacterSet(charactersIn: " \t,:"))
            let previous = DictationCleanCommands.previousWord(before: head.endIndex, in: head) ?? ""
            let isNamed = Self.determiners.contains(previous)
            guard previous.isEmpty || isNamed || Self.verbs.contains(previous)
                    || (!phrases.isEmpty && Self.conjunctions.contains(previous)),
                  let end = Self.phraseEnd(
                      from: word.upperBound, in: source, preservesCodeTokens: preservesCodeTokens, lexicon: lexicon),
                  !owned.contains(where: { $0.overlaps(word.lowerBound..<end) }),
                  let mark = freeMarks.next() else { continue }
            let phrase = String(source[(isNamed ? word.lowerBound : word.upperBound)..<end])
            masked += source[copied..<word.lowerBound]
            masked.unicodeScalars.append(mark)
            phrases.append(phrase)
            phrasesByMark[mark] = phrase
            copied = end
        }
        text = phrases.isEmpty ? rawText : masked + source[copied...]
    }

    func restoring(_ text: String) -> String {
        guard !phrases.isEmpty else { return text }
        var result = ""
        for scalar in text.unicodeScalars {
            if let phrase = phrasesByMark[scalar] {
                result += phrase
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
