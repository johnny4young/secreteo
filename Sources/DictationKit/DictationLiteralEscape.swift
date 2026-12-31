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
    /// After these "literal" is an adjective, and a command that follows is still a command.
    private static let describedWords: Set<String> = [
        "string", "template", "object", "array", "number", "numeric", "boolean", "is", "very", "so", "too", "not",
        "more", "es", "muy", "m\u{E1}s", "traducci\u{F3}n", "sentido", "cita", "significado",
        "interpretaci\u{F3}n", "transcripci\u{F3}n", "texto", "forma", "manera", "valor"
    ]
    /// Before an amount "literal" may only add emphasis, as in "costó literal veinte dólares", so there it escapes after
    /// one of these or where a sentence starts.
    private static let verbs: Set<String> = [
        "type", "write", "say", "said", "put", "use", "keep", "escribe", "escribir", "di", "dice", "decir", "dicta",
        "pon", "poner", "usa"
    ]

    /// A pause may come before a cue that deletes text, because the words are lost when the escape is not seen.
    private static let expression = try? NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}])literal(?<pause>[ \t]*(?:[,:;\x{2026}\x{2013}\x{2014}-]|\.{3}))?[ \t]+(?:(?:"#
            + DictationTextRules.fillers.joined(separator: "|") + #")\b,?[ \t]+)*(?=[\p{L}\p{N}.])"#,
        options: [.caseInsensitive])
    private static let deletionExpression = DictationTextRules.wholeWordExpression(
        for: DictationCleanCommands.selfCorrectionCues)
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
        preservesCodeTokens: Bool, formatsLists: Bool = false, lexicon: DictationLexicon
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
        let listCues = formatsLists ? Self.listCues(after: matches, in: source) : [:]
        var masked = ""
        var copied = source.startIndex
        for (offset, match) in matches.enumerated() {
            guard let word = Range(match.range, in: source), word.lowerBound >= copied else { continue }
            // The few words before it, without the pauses a recognizer writes.
            let head = DictationTextRules.droppingFillerWords(String(source[copied..<word.lowerBound].suffix(80)))
                .trimmingCharacters(in: CharacterSet(charactersIn: " \t,:"))
            let previous = DictationCleanCommands.previousWord(before: head.endIndex, in: head) ?? ""
            guard let (end, kind) = Self.phrase(
                    at: word.upperBound, in: source, listCueLength: listCues[offset] ?? 0,
                    preservesCodeTokens: preservesCodeTokens, lexicon: lexicon),
                  let keepsWord = Self.keepsWord(
                    after: ["and", "y"].contains(previous) && !phrases.isEmpty ? "" : previous, kind,
                    hasPause: match.range(withName: "pause").length > 0),
                  !owned.contains(where: { $0.overlaps(word.lowerBound..<end) }),
                  let mark = freeMarks.next() else { continue }
            let phrase = String(source[(keepsWord ? word.lowerBound : word.upperBound)..<end])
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

    /// The length of the list cue after each match, by its position in `matches`. A cue counts only when it would open
    /// an item without the word, since "literal primero" is also plain emphasis.
    private static func listCues(after matches: [NSTextCheckingResult], in source: String) -> [Int: Int] {
        let nsSource = source as NSString
        var stripped = ""
        var copied = 0
        var offsets: [Int: Int] = [:]
        for (offset, match) in matches.enumerated() {
            let word = match.range
            stripped += nsSource.substring(with: NSRange(location: copied, length: word.location - copied))
            // "Write literal first" asks for the word even though "first" opens no clause there.
            let previous = DictationCleanCommands.previousWord(before: stripped.endIndex, in: stripped) ?? ""
            if verbs.contains(previous) { stripped += ", " }
            offsets[stripped.utf16.count] = offset
            copied = word.location + word.length
        }
        stripped += nsSource.substring(from: copied)
        var lengths: [Int: Int] = [:]
        for cue in DictationCleanLists.cueRanges(in: stripped) {
            let range = NSRange(cue, in: stripped)
            if let offset = offsets[range.location] { lengths[offset] = range.length }
        }
        return lengths
    }

    private enum Kind { case deletion, amount, other }

    /// Whether "literal" stays in front of the kept phrase; nil when it is prose and the phrase is formatted as usual.
    private static func keepsWord(after previous: String, _ kind: Kind, hasPause: Bool) -> Bool? {
        if determiners.contains(previous), !hasPause { return true }
        // In doubt nothing is deleted.
        if hasPause || describedWords.contains(previous) { return kind == .deletion ? true : nil }
        return kind == .amount && !previous.isEmpty && !verbs.contains(previous) ? nil : false
    }

    /// Where the longest command, address, mention or amount at `start` ends; nil when an ordinary word follows.
    private static func phrase(
        at start: String.Index, in text: String, listCueLength: Int, preservesCodeTokens: Bool,
        lexicon: DictationLexicon
    ) -> (end: String.Index, kind: Kind)? {
        let ends = wordEnds(from: start, in: text)
        guard let last = ends.last else { return nil }
        let phrase = String(text[start..<last])
        let full = NSRange(phrase.startIndex..., in: phrase)
        var lengths = [commandExpression?.firstMatch(in: phrase, options: .anchored, range: full)?.range.length ?? 0,
                       listCueLength]
        if let match = deletionExpression?.firstMatch(in: phrase, options: .anchored, range: full) {
            return (text.utf16.index(start, offsetBy: match.range.length), .deletion)
        }
        let opening = { (edits: [DictationSpokenQuantities.Edit]) in
            edits.first { $0.range.lowerBound == phrase.startIndex }.map { phrase[$0.range].utf16.count } ?? 0
        }
        let amount = opening(DictationSpokenQuantities.edits(in: phrase))
        if preservesCodeTokens { lengths.append(opening(DictationCodeMentions.edits(in: phrase, lexicon: lexicon))) }
        if addressExpression?.firstMatch(in: phrase, options: .anchored, range: full) != nil {
            let address = ends.reversed().map { String(text[start..<$0]) }.first { words in
                let written = DictationSpokenDomains.applying(to: words, claimed: { _ in false }, lexicon: lexicon)
                return written != words && !written.contains(where: \.isWhitespace)
            }
            lengths.append(address?.utf16.count ?? 0)
        }
        let other = lengths.max() ?? 0
        guard max(amount, other) > 0 else { return nil }
        return (text.utf16.index(start, offsetBy: max(amount, other)), amount > other ? .amount : .other)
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
