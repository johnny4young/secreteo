import Foundation

/// Deterministic sentence/paragraph chunker and boundary-preserving stitcher for Polish.
public enum DictationPolishChunker {
    public struct Chunk: Equatable, Sendable {
        public let text: String
        public let separatorAfter: String
        public let endsSentence: Bool
        public let endsWithListItem: Bool
        public let startsWithListItem: Bool

        public init(
            text: String,
            separatorAfter: String,
            endsSentence: Bool,
            endsWithListItem: Bool = false,
            startsWithListItem: Bool = false
        ) {
            self.text = text
            self.separatorAfter = separatorAfter
            self.endsSentence = endsSentence
            self.endsWithListItem = endsWithListItem
            self.startsWithListItem = startsWithListItem
        }
    }

    public static let defaultMinimumWords = 8
    public static let defaultMinimumCharacters = 80
    public static let defaultTargetCharacters = 900
    public static let defaultMaximumCharacters = 1_800
    public static let maximumContextCharacters = 200

    private static let trailingClosers: Set<Character> = ["\"", "'", "\u{201D}", "\u{2019}", "\u{00BB}", ")", "]"]
    private static let abbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "sr", "sra", "vs", "etc", "e.g", "i.e"
    ]

    public static func meetsThreshold(
        _ text: String,
        minWords: Int = defaultMinimumWords,
        minCharacters: Int = defaultMinimumCharacters
    ) -> Bool {
        if text.count >= minCharacters { return true }
        return DictationPolishFidelity.words(in: text).count >= minWords
    }

    public static func chunk(
        _ cleanText: String,
        minWords: Int = defaultMinimumWords,
        minCharacters: Int = defaultMinimumCharacters,
        targetCharacters: Int = defaultTargetCharacters,
        maximumCharacters: Int = defaultMaximumCharacters
    ) -> [Chunk] {
        let trimmed = cleanText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let rawSegments = splitSegments(trimmed).flatMap { segment in
            segment.text.count > maximumCharacters
                ? splitLongSegment(segment, maximumCharacters: maximumCharacters)
                : [segment]
        }
        var chunks: [Chunk] = []
        var bufferText = ""
        var bufferSeparator = ""
        var bufferEndsSentence = false

        func flush() {
            let text = bufferText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            chunks.append(makeChunk(text: text, separatorAfter: bufferSeparator, endsSentence: bufferEndsSentence))
            bufferText = ""
            bufferSeparator = ""
            bufferEndsSentence = false
        }

        for (index, segment) in rawSegments.enumerated() {
            let isLast = index == rawSegments.count - 1
            let candidateLength = bufferText.isEmpty
                ? segment.text.count
                : bufferText.count + bufferSeparator.count + segment.text.count
            if !bufferText.isEmpty, candidateLength > min(targetCharacters, maximumCharacters) {
                flush()
            }
            if bufferText.isEmpty {
                bufferText = segment.text
            } else {
                bufferText += bufferSeparator + segment.text
            }
            bufferSeparator = isLast ? "" : segment.separatorAfter
            bufferEndsSentence = segment.endsSentence

            let lastLine = segment.text.components(separatedBy: "\n").last ?? ""
            let isHardBoundary = segment.separatorAfter == "\n\n"
                || (segment.separatorAfter == "\n" && isListItemLine(lastLine))
            let canFlush = (segment.endsSentence || isHardBoundary)
                && meetsThreshold(bufferText, minWords: minWords, minCharacters: minCharacters)
            if canFlush || isLast {
                flush()
            }
        }
        flush()
        return chunks
    }

    /// Joins neighbours that have no rewrite yet, so releasing the key costs fewer requests.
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
                let text = last.text + resolvedSeparator(previous: last, next: chunk) + chunk.text
                if text.count <= targetCharacters {
                    joined[joined.count - 1] = Chunk(
                        text: text,
                        separatorAfter: chunk.separatorAfter,
                        endsSentence: chunk.endsSentence,
                        endsWithListItem: chunk.endsWithListItem,
                        startsWithListItem: last.startsWithListItem)
                    continue
                }
            }
            joined.append(chunk)
            lastIsReady = ready
        }
        return joined
    }

    public static func stitch(
        _ chunks: [Chunk],
        texts: [String],
        protectedTerms: [String] = []
    ) -> String {
        guard !chunks.isEmpty, chunks.count == texts.count else { return "" }
        var output = ""
        for index in chunks.indices {
            let chunk = chunks[index]
            var piece = texts[index].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !piece.isEmpty else { continue }
            if index > 0, !output.isEmpty {
                let previousChunk = chunks[index - 1]
                let separator = resolvedSeparator(previous: previousChunk, next: chunk)
                if shouldCapitalizeStart(
                    previousChunk: previousChunk,
                    previousText: output,
                    nextChunk: chunk,
                    nextText: piece,
                    protectedTerms: protectedTerms) {
                    piece = capitalizingFirstLetter(piece)
                }
                output += separator
            }
            output += piece
        }
        return output
    }

    /// Last sentence of `text`, trimmed and capped to `maximumCharacters` on a word boundary when possible.
    public static func contextTail(
        from text: String,
        maximumCharacters: Int = maximumContextCharacters
    ) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, maximumCharacters > 0 else { return nil }
        let lastSentence = splitSegments(trimmed).last?.text ?? trimmed
        guard lastSentence.count > maximumCharacters else { return lastSentence }
        let suffix = String(lastSentence.suffix(maximumCharacters))
        if let space = suffix.firstIndex(where: \.isWhitespace) {
            let aligned = suffix[suffix.index(after: space)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if !aligned.isEmpty { return aligned }
        }
        return suffix.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private struct RawSegment {
        let text: String
        let separatorAfter: String
        let endsSentence: Bool
    }

    private static func makeChunk(text: String, separatorAfter: String, endsSentence: Bool) -> Chunk {
        let lines = text.components(separatedBy: "\n").filter {
            !$0.trimmingCharacters(in: .whitespaces).isEmpty
        }
        let startsList = lines.first.map(isListItemLine) ?? false
        let endsList = lines.last.map(isListItemLine) ?? false
        return Chunk(
            text: text,
            separatorAfter: separatorAfter,
            endsSentence: endsSentence,
            endsWithListItem: endsList,
            startsWithListItem: startsList)
    }

    private static func isListItemLine(_ line: String) -> Bool {
        line.range(
            of: #"^[ \t]*(?:\d{1,2}[.)]|[-*\x{2022}])[ \t]+"#,
            options: .regularExpression) != nil
    }

    private static func resolvedSeparator(previous: Chunk, next: Chunk) -> String {
        let base = previous.separatorAfter.isEmpty ? " " : previous.separatorAfter
        if previous.endsWithListItem && !next.startsWithListItem && base != "\n\n" {
            return "\n\n"
        }
        return base
    }

    private static func shouldCapitalizeStart(
        previousChunk: Chunk,
        previousText: String,
        nextChunk: Chunk,
        nextText: String,
        protectedTerms: [String]
    ) -> Bool {
        guard !nextChunk.startsWithListItem else { return false }
        let prevEnds = previousChunk.endsSentence || endsWithSentenceTerminator(previousText)
        guard prevEnds, let first = nextText.first, first.isLetter, first.isLowercase else { return false }
        let firstToken = String(nextText.prefix { !$0.isWhitespace })
        let strippedToken = firstToken.trimmingCharacters(in: CharacterSet.punctuationCharacters)
        if !DictationPolishFidelity.identifiers(in: firstToken).isEmpty { return false }
        if firstToken.contains("://") || firstToken.contains("/") || firstToken.contains("@")
            || firstToken.hasPrefix("#") || firstToken.contains(".") {
            return false
        }
        let loweredProtected = Set(protectedTerms.compactMap { term -> String? in
            let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.first?.isLowercase == true ? trimmed : nil
        })
        if loweredProtected.contains(strippedToken) || loweredProtected.contains(firstToken) { return false }
        if protectedTerms.contains(where: { $0.first?.isLowercase == true && nextText.hasPrefix($0) }) {
            return false
        }
        return true
    }

    private static func endsWithSentenceTerminator(_ text: String) -> Bool {
        guard let last = text.reversed().first(where: { !trailingClosers.contains($0) && !$0.isWhitespace }) else {
            return false
        }
        return last == "." || last == "!" || last == "?" || last == "\u{2026}"
    }

    private static func capitalizingFirstLetter(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }

    private static func splitSegments(_ text: String) -> [RawSegment] {
        let chars = Array(text)
        var segments: [RawSegment] = []
        var start = 0
        var lineStart = 0
        var index = 0

        while index < chars.count {
            if let nextStart = flushBreak(chars, start: start, lineStart: &lineStart, index: &index, into: &segments) {
                start = nextStart
                continue
            }
            if chars[index] == "\n" { lineStart = index + 1 }
            index += 1
        }
        if start < chars.count {
            let slice = String(chars[start...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !slice.isEmpty {
                segments.append(RawSegment(
                    text: slice,
                    separatorAfter: "",
                    endsSentence: endsWithSentenceTerminator(slice)))
            }
        }
        return segments
    }

    private static func flushBreak(
        _ chars: [Character], start: Int, lineStart: inout Int, index: inout Int, into segments: inout [RawSegment]
    ) -> Int? {
        if isParagraphBreak(chars, at: index) {
            appendSegment(chars, from: start, to: index, separator: "\n\n", into: &segments)
            index += 2
            while index < chars.count, chars[index] == "\n" || chars[index] == " " || chars[index] == "\t" {
                index += 1
            }
            lineStart = index
            return index
        }
        if chars[index] == "\n", shouldBreakOnSingleNewline(chars, at: index, lineStart: lineStart) {
            appendSegment(chars, from: start, to: index, separator: "\n", into: &segments)
            index += 1
            while index < chars.count, chars[index] == " " || chars[index] == "\t" {
                index += 1
            }
            lineStart = index
            return index
        }
        if isSentenceTerminator(chars[index]), !isIgnoredPeriod(chars, at: index, lineStart: lineStart) {
            var end = index + 1
            while end < chars.count, trailingClosers.contains(chars[end]) { end += 1 }
            guard end == chars.count || chars[end].isWhitespace else { return nil }
            let slice = String(chars[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            let (sep, nextIndex) = consumeSeparator(chars, from: end)
            if !slice.isEmpty {
                segments.append(RawSegment(text: slice, separatorAfter: sep, endsSentence: true))
            }
            if sep.contains("\n") {
                lineStart = nextIndex
            }
            index = nextIndex
            return nextIndex
        }
        return nil
    }

    private static func appendSegment(
        _ chars: [Character], from start: Int, to end: Int, separator: String, into segments: inout [RawSegment]
    ) {
        let slice = String(chars[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        if !slice.isEmpty {
            segments.append(RawSegment(
                text: slice, separatorAfter: separator, endsSentence: endsWithSentenceTerminator(slice)))
        }
    }

    private static func isSentenceTerminator(_ ch: Character) -> Bool {
        ch == "." || ch == "!" || ch == "?" || ch == "\u{2026}"
    }

    private static func isParagraphBreak(_ chars: [Character], at index: Int) -> Bool {
        guard chars[index] == "\n" else { return false }
        var next = index + 1
        while next < chars.count, chars[next] == " " || chars[next] == "\t" {
            next += 1
        }
        return next < chars.count && chars[next] == "\n"
    }

    private static func shouldBreakOnSingleNewline(_ chars: [Character], at index: Int, lineStart: Int) -> Bool {
        guard index > lineStart else { return false }
        let previousLine = String(chars[lineStart..<index])
        guard isListItemLine(previousLine) else { return false }
        var nextLineEnd = index + 1
        while nextLineEnd < chars.count, chars[nextLineEnd] != "\n" {
            nextLineEnd += 1
        }
        let nextLine = String(chars[(index + 1)..<nextLineEnd])
        return !nextLine.trimmingCharacters(in: .whitespaces).isEmpty && !isListItemLine(nextLine)
    }

    private static func isIgnoredPeriod(_ chars: [Character], at index: Int, lineStart: Int) -> Bool {
        guard chars[index] == "." else { return false }
        // Ignore ellipses or multiple dots like "..".
        if index > 0, chars[index - 1] == "." { return true }
        if index + 1 < chars.count, chars[index + 1] == "." { return true }
        // Scan backward to whitespace/start to inspect the token preceding the period.
        var tokenStart = index
        while tokenStart > lineStart, !chars[tokenStart - 1].isWhitespace {
            tokenStart -= 1
        }
        let token = String(chars[tokenStart..<index]).lowercased()
        let stripped = token.trimmingCharacters(in: CharacterSet(charactersIn: "\"'(\u{201C}\u{2018}\u{00AB}["))
        if abbreviations.contains(stripped) { return true }
        // Numbered list marker at start of line: e.g. "1. First item".
        if !stripped.isEmpty, stripped.count <= 2, stripped.allSatisfy(\.isNumber) {
            if chars[lineStart..<tokenStart].allSatisfy({ $0 == " " || $0 == "\t" }) {
                return true
            }
        }
        return false
    }

    private static func consumeSeparator(_ chars: [Character], from start: Int) -> (String, Int) {
        var index = start
        var newlineCount = 0
        while index < chars.count, chars[index].isWhitespace {
            if chars[index] == "\n" { newlineCount += 1 }
            index += 1
        }
        if newlineCount >= 2 { return ("\n\n", index) }
        if newlineCount == 1 { return ("\n", index) }
        return (index < chars.count ? " " : "", index)
    }

    private static func splitLongSegment(_ segment: RawSegment, maximumCharacters: Int) -> [RawSegment] {
        var remaining = segment.text[...]
        var parts: [RawSegment] = []
        while remaining.count > maximumCharacters {
            let end = remaining.index(remaining.startIndex, offsetBy: maximumCharacters)
            let window = remaining[..<end]
            let splitIndex = window.lastIndex { $0 == ";" || $0 == "\u{2014}" }
                ?? window.lastIndex { $0 == "," }
                ?? window.lastIndex { $0.isWhitespace }
                ?? end
            let includeDelimiter = splitIndex < end
                && (remaining[splitIndex] == ";" || remaining[splitIndex] == "," || remaining[splitIndex] == "\u{2014}")
            let cutEnd = includeDelimiter ? remaining.index(after: splitIndex) : splitIndex
            let piece = String(remaining[..<cutEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty {
                parts.append(RawSegment(text: piece, separatorAfter: " ", endsSentence: false))
            }
            remaining = remaining[cutEnd...].drop { $0.isWhitespace }
        }
        let tail = String(remaining).trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty {
            parts.append(RawSegment(
                text: tail, separatorAfter: segment.separatorAfter, endsSentence: segment.endsSentence))
        }
        return parts
    }
}
