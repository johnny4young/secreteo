import Foundation

/// Deterministic sentence/paragraph chunker and boundary-preserving stitcher for Polish.
/// Unchanged chunks always stitch back to the text they came from.
public enum DictationPolishChunker {
    public struct Chunk: Equatable, Sendable {
        public let text: String
        /// The exact whitespace that follows in the text.
        public let separatorAfter: String
        public let endsSentence: Bool

        public init(text: String, separatorAfter: String, endsSentence: Bool) {
            self.text = text
            self.separatorAfter = separatorAfter
            self.endsSentence = endsSentence
        }

        var endsParagraph: Bool { DictationPolishChunker.lineBreaks(in: separatorAfter) >= 2 }
    }

    /// Several sentences per request: fewer requests, and a sentence can still fix the one before it.
    public static let defaultMinimumCharacters = 400
    public static let defaultTargetCharacters = 900
    public static let defaultMaximumCharacters = 1_800

    private static let trailingClosers: Set<Character> = ["\"", "'", "\u{201D}", "\u{2019}", "\u{00BB}", ")", "]"]
    private static let sentenceTerminators: Set<Character> = [".", "!", "?", "\u{2026}"]
    private static let clauseMarks: Set<Character> = [",", ";", "\u{2014}"]
    private static let abbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "dra", "sr", "sra", "st", "inc", "ltd", "jr", "vs", "etc"
    ]

    /// `phrases` are the user's own spellings, which stay inside one chunk so its rewrite is checked against them.
    public static func chunk(
        _ cleanText: String,
        minCharacters: Int = defaultMinimumCharacters,
        targetCharacters: Int = defaultTargetCharacters,
        maximumCharacters: Int = defaultMaximumCharacters,
        keepingWhole phrases: [String] = []
    ) -> [Chunk] {
        let trimmed = cleanText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let phrases = phrases
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.contains(where: \.isWhitespace) }
        let sentences = joiningCorrections(splitSegments(trimmed))
        let segments = joiningPhrases(phrases, across: sentences, of: trimmed).flatMap { segment in
            segment.text.count > maximumCharacters
                ? splitLongSegment(segment, maximumCharacters: maximumCharacters, keepingWhole: phrases)
                : [segment]
        }
        var chunks: [Chunk] = []
        var buffer: Chunk?
        for segment in segments {
            var current = segment
            if let waiting = buffer {
                let both = join(waiting, segment)
                if both.text.count > min(targetCharacters, maximumCharacters) {
                    chunks.append(waiting)
                } else {
                    current = both
                }
            }
            buffer = current
            if current.endsSentence || current.endsParagraph, current.text.count >= minCharacters {
                chunks.append(current)
                buffer = nil
            }
        }
        if let buffer { chunks.append(buffer) }
        return chunks
    }

    /// Joins neighbours that have no rewrite yet, so releasing the key costs fewer requests.
    /// A tail too short to polish joins too, unless that would throw away a rewrite that is ready.
    static func coalescing(
        _ chunks: [Chunk],
        targetCharacters: Int = defaultTargetCharacters,
        isReady: (Chunk) -> Bool
    ) -> [Chunk] {
        var joined: [Chunk] = []
        var lastIsReady = true
        for chunk in chunks {
            let ready = isReady(chunk)
            if !ready, !lastIsReady, let last = joined.last {
                let both = join(last, chunk)
                if both.text.count <= targetCharacters {
                    joined[joined.count - 1] = both
                    continue
                }
            }
            joined.append(chunk)
            lastIsReady = ready
        }
        if joined.count > 1, let tail = joined.last, !isReady(joined[joined.count - 2]),
           DictationPolishFidelity.words(in: tail.text).count < PolishDictation.minimumWords {
            let both = join(joined[joined.count - 2], tail)
            if both.text.count <= PolishDictation.maximumCharacters {
                joined.removeLast(2)
                joined.append(both)
            }
        }
        return joined
    }

    /// All of it as one chunk.
    static func whole(_ chunks: [Chunk]) -> [Chunk] {
        guard let first = chunks.first else { return [] }
        return [chunks.dropFirst().reduce(first, join)]
    }

    public static func stitch(_ chunks: [Chunk], texts: [String]) -> String {
        guard !chunks.isEmpty, chunks.count == texts.count else { return "" }
        var output = ""
        var separator = ""
        for index in chunks.indices {
            let chunk = chunks[index]
            var piece = texts[index].trimmingCharacters(in: .whitespacesAndNewlines)
            let followsCut = index > 0 && isCut(after: chunks[index - 1])
            if index > 0 { piece = matchingFirstLetter(of: chunk.text, in: piece, followsCut: followsCut) }
            if index < chunks.count - 1, isCut(after: chunk) { piece = matchingEnd(of: chunk.text, in: piece) }
            guard !piece.isEmpty else { continue }
            output += separator + piece
            separator = chunk.separatorAfter
        }
        return output
    }

    private static func join(_ first: Chunk, _ second: Chunk) -> Chunk {
        Chunk(
            text: first.text + first.separatorAfter + second.text,
            separatorAfter: second.separatorAfter,
            endsSentence: second.endsSentence)
    }

    private static func lineBreaks(in text: String) -> Int {
        text.count { $0.isNewline }
    }

    /// True when the text goes on in the middle of a sentence.
    private static func isCut(after chunk: Chunk) -> Bool {
        !chunk.endsSentence && !chunk.endsParagraph
    }

    /// A model sees each chunk as a whole text, so it may close a sentence that goes on in the next one.
    private static func matchingEnd(of original: String, in piece: String) -> String {
        guard let mark = original.last, !sentenceTerminators.contains(mark) else { return piece }
        var open = piece[...]
        while let last = open.last, sentenceTerminators.contains(last) { open.removeLast() }
        guard open.count < piece.count else { return piece }
        while let last = open.last, clauseMarks.contains(last) { open.removeLast() }
        return open + (clauseMarks.contains(mark) ? String(mark) : "")
    }

    /// Gives the chunk's first word back its own capital, or its lowercase after a cut. Other casing is the model's.
    private static func matchingFirstLetter(of original: String, in piece: String, followsCut: Bool) -> String {
        let word = piece.prefix { $0.isLetter }
        guard let first = word.first, word.dropFirst().allSatisfy(\.isLowercase) else { return piece }
        if first.isLowercase, original.first?.isUppercase == true,
           original.prefix(while: \.isLetter).lowercased() == word {
            return first.uppercased() + piece.dropFirst()
        }
        if first.isUppercase, followsCut {
            let words = original.split { !$0.isLetter }
            if words.contains(where: { $0 == word.lowercased() }), !words.contains(word) {
                return first.lowercased() + piece.dropFirst()
            }
        }
        return piece
    }

    /// Every boundary is a run of whitespace: a blank line, or the gap after a sentence.
    private static func splitSegments(_ text: String) -> [Chunk] {
        let chars = Array(text)
        var segments: [Chunk] = []
        var start = 0
        var lineStart = 0
        var index = 0
        while index < chars.count {
            guard chars[index].isWhitespace else {
                index += 1
                continue
            }
            let gap = index
            while index < chars.count, chars[index].isWhitespace { index += 1 }
            let separator = String(chars[gap..<index])
            let breaks = lineBreaks(in: separator)
            // A lowercase word goes on with the sentence: "at 5 p.m. tomorrow", "\"ready?\" and left".
            let endsSentence = index < chars.count && (breaks > 0 || !chars[index].isLowercase)
                && Self.endsSentence(chars, before: gap, lineStart: lineStart)
            if endsSentence || breaks >= 2 {
                segments.append(Chunk(
                    text: String(chars[start..<gap]), separatorAfter: separator, endsSentence: endsSentence))
                start = index
            }
            if breaks > 0 { lineStart = index }
        }
        segments.append(Chunk(
            text: String(chars[start...]), separatorAfter: "",
            endsSentence: endsSentence(chars, before: chars.count, lineStart: lineStart)))
        return segments
    }

    private static func endsSentence(_ chars: [Character], before end: Int, lineStart: Int) -> Bool {
        var index = end - 1
        while index > lineStart, trailingClosers.contains(chars[index]) { index -= 1 }
        return index >= lineStart && sentenceTerminators.contains(chars[index])
            && !isIgnoredPeriod(chars, at: index, lineStart: lineStart)
    }

    private static func isIgnoredPeriod(_ chars: [Character], at index: Int, lineStart: Int) -> Bool {
        guard chars[index] == "." else { return false }
        if index > 0, chars[index - 1] == "." { return true }
        var tokenStart = index
        while tokenStart > lineStart, !chars[tokenStart - 1].isWhitespace {
            tokenStart -= 1
        }
        let token = String(chars[tokenStart..<index]).lowercased()
        let stripped = token.trimmingCharacters(in: CharacterSet(charactersIn: "\"'(\u{201C}\u{2018}\u{00AB}["))
        if abbreviations.contains(stripped) { return true }
        // Initials: "U.S.", "p.m.", "p. m.".
        let initials = stripped.split(separator: ".")
        if !initials.isEmpty, initials.allSatisfy({ $0.count == 1 && $0.allSatisfy(\.isLetter) }) { return true }
        // Numbered list marker at start of line: "1. First item".
        return tokenStart == lineStart && !stripped.isEmpty && stripped.count <= 2 && stripped.allSatisfy(\.isNumber)
    }

    /// "The review is on Monday. I mean, Tuesday." can only be repaired with both sentences in view.
    private static func joiningCorrections(_ segments: [Chunk]) -> [Chunk] {
        var joined: [Chunk] = []
        for segment in segments {
            if let last = joined.last, opensWithCorrection(segment.text) {
                joined[joined.count - 1] = join(last, segment)
            } else {
                joined.append(segment)
            }
        }
        return joined
    }

    /// Matches prose too ("Actually, it works"), which only makes a chunk longer.
    private static func opensWithCorrection(_ sentence: String) -> Bool {
        sentence.precomposedStringWithCanonicalMapping.range(
            of: correctionOpening, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// A cue among the first three words, or a "no" set off by a pause among the first two.
    private static let correctionOpening =
        #"^\W*(?:(?:[\w']+\W+){0,2}(?:i\s+mean|i\s+meant|sorry|actually|rather|wait|scratch\s+that|correction"#
        + #"|make\s+(?:that|it)|digo|quise\s+decir|perd[\x{F3}o]n|espera|mejor|o\s+sea|correcci[\x{F3}o]n"#
        + #"|borra\s+eso|olvida\s+eso)\b|(?:[\w']+\W+)?no[,.;:!?\x{2026}\x{2014}])"#

    /// Joins the segments on both sides of a boundary that falls inside one of `phrases`.
    private static func joiningPhrases(_ phrases: [String], across segments: [Chunk], of text: String) -> [Chunk] {
        let ranges = phrases.flatMap { text.ranges(of: $0) }
        guard segments.count > 1, !ranges.isEmpty else { return segments }
        var joined: [Chunk] = []
        var index = text.startIndex
        var isInsidePhrase = false
        for segment in segments {
            if isInsidePhrase, let last = joined.last {
                joined[joined.count - 1] = join(last, segment)
            } else {
                joined.append(segment)
            }
            let gap = text.index(index, offsetBy: segment.text.count)
            index = text.index(gap, offsetBy: segment.separatorAfter.count)
            isInsidePhrase = ranges.contains { $0.lowerBound < gap && $0.upperBound > gap }
        }
        return joined
    }

    /// Cuts at whitespace, before a phrase rather than inside it unless the phrase alone is over the limit.
    private static func splitLongSegment(
        _ segment: Chunk, maximumCharacters: Int, keepingWhole phrases: [String]
    ) -> [Chunk] {
        let ranges = phrases.flatMap { segment.text.ranges(of: $0) }
        var remaining = segment.text[...]
        var parts: [Chunk] = []
        while remaining.count > maximumCharacters {
            let end = remaining.index(remaining.startIndex, offsetBy: maximumCharacters)
            let allGaps = remaining[..<end].indices.filter {
                remaining[$0].isWhitespace && $0 > remaining.startIndex
                    && !remaining[remaining.index(before: $0)].isWhitespace
            }
            let outside = allGaps.filter { gap in !ranges.contains { $0.lowerBound < gap && $0.upperBound > gap } }
            let gaps = outside.isEmpty ? allGaps : outside
            // An early comma would leave a chunk of one word.
            let floor = remaining.index(remaining.startIndex, offsetBy: maximumCharacters / 2)
            func lastGap(after marks: Set<Character>) -> String.Index? {
                gaps.last { $0 >= floor && marks.contains(remaining[remaining.index(before: $0)]) }
            }
            let cut = gaps.last { $0 >= floor && remaining[$0].isNewline } ?? lastGap(after: sentenceTerminators)
                ?? lastGap(after: [";", "\u{2014}"]) ?? lastGap(after: [","]) ?? gaps.last ?? end
            let rest = remaining[cut...].drop { $0.isWhitespace }
            parts.append(Chunk(
                text: String(remaining[..<cut]), separatorAfter: String(remaining[cut..<rest.startIndex]),
                endsSentence: false))
            remaining = rest
        }
        parts.append(Chunk(
            text: String(remaining), separatorAfter: segment.separatorAfter, endsSentence: segment.endsSentence))
        return parts
    }
}
