import Foundation

/// Formats explicit ES/EN spoken ordinal and labeled-number sequences into `"- "` bulleted lists.
/// Anything ambiguous (a skipped rank, an extra cue, an item over several lines) stays as spoken.
public enum DictationCleanLists {
    private enum Family { case ordinal, labeledNumber, closing }

    /// A cue that opens a clause. One that cannot be an item still counts, because it makes a list ambiguous.
    private struct Cue {
        let family: Family
        /// Zero when the cue continues a sequence that this pass cannot write.
        let rank: Int
        let range: Range<String.Index>
        /// Nil when no delimiter follows the cue.
        let bodyStart: String.Index?
        /// Where "y" or "and" starts when one introduces the cue.
        let conjunction: String.Index?
    }

    private struct SpokenList {
        let cues: [Cue]
        let bodies: [Range<String.Index>]
        let end: String.Index
    }

    private static let ordinalRanks: [String: Int] = [
        "primero": 1, "first": 1,
        "segundo": 2, "second": 2,
        "tercero": 3, "third": 3,
        "cuarto": 4, "fourth": 4,
        "quinto": 5, "fifth": 5,
        "sexto": 6, "sixth": 6,
        "s\u{E9}ptimo": 7, "septimo": 7, "seventh": 7,
        "octavo": 8, "eighth": 8,
        "noveno": 9, "ninth": 9,
        "d\u{E9}cimo": 10, "decimo": 10, "tenth": 10
    ]
    private static let cardinalRanks: [String: Int] = [
        "uno": 1, "one": 1, "1": 1,
        "dos": 2, "two": 2, "2": 2,
        "tres": 3, "three": 3, "3": 3,
        "cuatro": 4, "four": 4, "4": 4,
        "cinco": 5, "five": 5, "5": 5,
        "seis": 6, "six": 6, "6": 6,
        "siete": 7, "seven": 7, "7": 7,
        "ocho": 8, "eight": 8, "8": 8,
        "nueve": 9, "nine": 9, "9": 9,
        "diez": 10, "ten": 10, "10": 10
    ]
    private static let conjunctions: Set<String> = ["y", "and"]
    private static let cueDelimiters: Set<Character> = [",", ";", ":", "\u{2014}"]
    private static let clauseBoundaries: Set<Character> = [",", ";", ":", ".", "!", "?", "\u{2026}", "\u{2014}", "\n"]
    private static let sentenceEnds: Set<Character> = [".", "!", "?", "\u{2026}"]
    private static let closingMarks: Set<Character> = ["\"", "'", "\u{201D}", "\u{2019}", "\u{BB}", ")", "]"]

    private static let cueExpression: NSRegularExpression? = {
        func alternatives(_ words: some Collection<String>) -> String {
            words.sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        }
        let ordinals = alternatives(ordinalRanks.keys)
        let numbers = alternatives(cardinalRanks.keys)
            + #"|\d{1,3}|once|doce|trece|catorce|quince|eleven|twelve|thirteen|fourteen|fifteen"#
        let unsupported = #"eleventh|twelfth|\p{L}+teenth|(?:und|duod)[e\x{E9}]cimo|d[e\x{E9}]cimo\p{L}+"#
            + "|(?:\(ordinals))ly|en[ \\t]+(?:primer|tercer|\(ordinals))[ \\t]+lugar"
            + #"|(?:primer|segund|tercer|cuart|quint|sext|s[e\x{E9}]ptim|octav|noven|d[e\x{E9}]cim)a"#
        return try? NSRegularExpression(
            pattern: #"(?<![\p{L}\p{N}])(?:(?:punto|n[u\x{FA}]mero|number|point|item)[ \t]+(?<cardinal>"#
                + numbers + ")|(?<ordinal>\(ordinals))|(?<unsupported>\(unsupported))"
                + #"|finally|lastly|por[ \t]+[u\x{FA}]ltimo|finalmente)(?![\p{L}\p{N}])"#,
            options: [.caseInsensitive])
    }()

    public static func applying(
        to rawText: String,
        claimed: (String) -> Bool = { _ in false },
        excludedRanges: [Range<String.Index>] = []
    ) -> String {
        guard !rawText.isEmpty else { return rawText }
        let text = rawText.precomposedStringWithCanonicalMapping
        let exclusions = excludedRanges.isEmpty
            ? []
            : DictationCleanCommands.mapRanges(excludedRanges, from: rawText, to: text)
        let lists = findLists(in: text) { cue in
            claimed(String(text[cue])) || exclusions.contains { $0.overlaps(cue) }
        }
        guard !lists.isEmpty else { return rawText }
        var output = ""
        output.reserveCapacity(text.utf8.count)
        var cursor = text.startIndex
        for list in lists {
            output += formatLeadIn(text[cursor..<list.cues[0].range.lowerBound])
            output += list.bodies.map { "- " + capitalizingItem(text[$0]) }.joined(separator: "\n")
            cursor = skippingHorizontalWhitespace(from: list.end, in: text)
            if cursor < text.endIndex, text[cursor] != "\n" { output += "\n" }
        }
        return output + text[cursor...]
    }

    public static func containsSpokenListCue(in text: String) -> Bool {
        !findLists(in: text.precomposedStringWithCanonicalMapping).isEmpty
    }

    /// The cues that open the items of every list in `text`, which must be precomposed.
    static func cueRanges(in text: String) -> [Range<String.Index>] {
        findLists(in: text).flatMap { $0.cues.map(\.range) }
    }

    /// A written list on one line, for a destination where a line break is an action.
    public static func joiningLines(of text: String) -> String {
        text.split(whereSeparator: \.isNewline).reduce(into: "") { joined, line in
            let words = line.replacingOccurrences(
                of: #"^[ \t]*[-*\x{2022}](?:[ \t]+|$)"#, with: "", options: .regularExpression
            ).trimmingCharacters(in: .whitespaces)
            guard !words.isEmpty else { return }
            if let last = joined.last { joined += clauseBoundaries.contains(last) ? " " : ", " }
            joined += words
        }
    }

    private static func findLists(
        in text: String, isProtected: (Range<String.Index>) -> Bool = { _ in false }
    ) -> [SpokenList] {
        let cues = cues(in: text)
        var lists: [SpokenList] = []
        var index = 0
        while index < cues.count {
            guard cues[index].rank == 1, cues[index].conjunction == nil, let firstBody = cues[index].bodyStart else {
                index += 1
                continue
            }
            var sequence = [cues[index]]
            var lastBody = firstBody
            index += 1
            while index < cues.count, let body = cues[index].bodyStart, sequence[sequence.count - 1].family != .closing,
                  cues[index].family == .closing
                    ? sequence.count >= 2 && follows(cues[index], itemFrom: lastBody, in: text)
                    : cues[index].family == sequence[0].family && cues[index].rank == sequence.count + 1 {
                sequence.append(cues[index])
                lastBody = body
                index += 1
            }
            let (end, isCertain) = sentenceEnd(from: lastBody, in: text)
            // Another cue inside the last item, or one that continues the count later, leaves the list in doubt.
            let isComplete = index == cues.count || (cues[index].range.lowerBound >= end && cues[index].rank == 1)
            if isComplete, isCertain, sequence.count >= 2, !sequence.contains(where: { isProtected($0.range) }),
               let bodies = itemBodies(of: sequence, end: end, in: text) {
                lists.append(SpokenList(cues: sequence, bodies: bodies, end: end))
            }
            while index < cues.count, cues[index].range.lowerBound < end { index += 1 }
        }
        return lists
    }

    private static func cues(in text: String) -> [Cue] {
        let matches = cueExpression?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
        guard matches.count >= 2 else { return [] }
        let codeSpans = text.contains("`") ? DictationSpokenQuantities.codeSpans(in: text) : []
        var codeIndex = 0
        var lineStart = text.startIndex
        var scanned = text.startIndex
        var cues: [Cue] = []
        for match in matches {
            guard let range = Range(match.range, in: text) else { continue }
            if let newline = text[scanned..<range.lowerBound].lastIndex(of: "\n") {
                lineStart = text.index(after: newline)
            }
            scanned = range.lowerBound
            while codeIndex < codeSpans.count, codeSpans[codeIndex].upperBound <= range.lowerBound { codeIndex += 1 }
            if codeIndex < codeSpans.count, codeSpans[codeIndex].overlaps(range) { continue }
            if let cue = cue(match, range: range, lineStart: lineStart, in: text) { cues.append(cue) }
        }
        return cues
    }

    /// Nil unless the cue opens a clause: "Ana llegó primero, Pedro, segundo" ranks people.
    private static func cue(
        _ match: NSTextCheckingResult, range: Range<String.Index>, lineStart: String.Index, in text: String
    ) -> Cue? {
        guard !isOnExistingListLine(range.lowerBound, lineStart: lineStart, in: text) else { return nil }
        let head = text[lineStart..<range.lowerBound]
        let clause = strippingConjunction(head)
        let bodyStart = bodyStart(after: range.upperBound, in: text)
        // "run the tests and third, open the PR" has a cue, but no pause that ends the item before it.
        let isJoined = clause.map { !endsAtClauseBoundary($0) && bodyStart != nil } ?? false
        guard isJoined || endsAtClauseBoundary(clause ?? head) else { return nil }
        let family: Family
        let rank: Int?
        if let cardinal = Range(match.range(withName: "cardinal"), in: text) {
            (family, rank) = (.labeledNumber, cardinalRanks[text[cardinal].lowercased()])
        } else if let ordinal = Range(match.range(withName: "ordinal"), in: text) {
            (family, rank) = (.ordinal, ordinalRanks[text[ordinal].lowercased()])
        } else {
            (family, rank) = (match.range(withName: "unsupported").length > 0 ? .ordinal : .closing, nil)
        }
        return Cue(
            family: family, rank: isJoined ? 0 : rank ?? 0, range: range, bodyStart: isJoined ? nil : bodyStart,
            conjunction: clause?.endIndex)
    }

    /// Whether the cue comes right after the first sentence of the item, or inside it.
    private static func follows(_ cue: Cue, itemFrom bodyStart: String.Index, in text: String) -> Bool {
        let end = sentenceEnd(from: bodyStart, in: text).end
        return (cue.conjunction ?? cue.range.lowerBound) <= (text[end...].firstIndex { !$0.isWhitespace } ?? end)
    }

    /// Nil when an item is empty or spans lines, or when the text after the list may belong to its last item.
    private static func itemBodies(
        of cues: [Cue], end: String.Index, in text: String
    ) -> [Range<String.Index>]? {
        var bodies: [Range<String.Index>] = []
        for (offset, cue) in cues.enumerated() {
            guard let start = cue.bodyStart else { return nil }
            let isLast = offset + 1 == cues.count
            let limit = isLast ? end : cues[offset + 1].range.lowerBound
            // A paragraph break the user dictated is not a separator to trim.
            guard start < limit, !text[cue.range.upperBound..<limit].contains("\n\n") else { return nil }
            let body = isLast ? trimmingTrailing(text[start..<limit]) : strippingSeparators(text[start..<limit])
            guard body.contains(where: { $0.isLetter || $0.isNumber || $0.unicodeScalars.contains(where: isMark) }),
                  !body.contains("\n"), closesItsMarks(body) else { return nil }
            bodies.append(body.startIndex..<body.endIndex)
        }
        let rest = text[skippingHorizontalWhitespace(from: end, in: text)...]
        guard let next = rest.first, next != "\n" else { return bodies }
        let hasSeveralSentences = bodies.dropLast().contains {
            sentenceEnd(from: $0.lowerBound, in: text).end < $0.upperBound
        }
        return hasSeveralSentences ? nil : bodies
    }

    /// False when a bracket or quote opens in one place of the list and closes in another.
    private static func closesItsMarks(_ body: Substring) -> Bool {
        [("(", ")"), ("[", "]"), ("\u{201C}", "\u{201D}"), ("\u{AB}", "\u{BB}")].allSatisfy { open, close in
            body.count { $0 == open } == body.count { $0 == close }
        } && body.count { $0 == "\"" }.isMultiple(of: 2)
    }

    /// `literal` keeps a phrase as one private-use character, which is a word here.
    private static func isMark(_ scalar: Unicode.Scalar) -> Bool { scalar.properties.generalCategory == .privateUse }

    /// Where the sentence that holds `start` ends, or its line when no text follows the sentence. Uncertain after
    /// initials that may have closed it before.
    private static func sentenceEnd(
        from start: String.Index, in text: String
    ) -> (end: String.Index, isCertain: Bool) {
        var isCertain = true
        var cursor = start
        while cursor < text.endIndex, text[cursor] != "\n" {
            guard sentenceEnds.contains(text[cursor]) else {
                cursor = text.index(after: cursor)
                continue
            }
            let mark = cursor
            while cursor < text.endIndex, sentenceEnds.contains(text[cursor]) || closingMarks.contains(text[cursor]) {
                cursor = text.index(after: cursor)
            }
            let next = skippingHorizontalWhitespace(from: cursor, in: text)
            // A lowercase word or a figure continues the sentence: "5 p.m. tomorrow", "fig. 3".
            guard next > cursor, next < text.endIndex, !text[next].isLowercase, !text[next].isNumber,
                  text[mark] != "." || !DictationCleanCommands.introducesNextWord(at: mark, in: text)
            else { continue }
            guard text[mark] == ".", DictationCleanCommands.isInitials(at: mark, in: text) else {
                return (cursor, isCertain)
            }
            isCertain = false
        }
        return (cursor, isCertain)
    }

    private static func formatLeadIn(_ raw: Substring) -> String {
        let lead = trimmingTrailing(raw, where: { $0 == " " || $0 == "\t" })
        guard let last = lead.last, last != "\n" else { return String(lead) }
        if last != ":", !sentenceEnds.contains(last) {
            let trimmed = trimmingTrailing(lead.dropLast())
            return trimmed.isEmpty ? "" : trimmed + ":\n"
        }
        return lead + "\n"
    }

    private static func trimmingTrailing(
        _ slice: Substring, where matches: (Character) -> Bool = \.isWhitespace
    ) -> Substring {
        slice.lastIndex { !matches($0) }.map { slice[...$0] } ?? slice.prefix(0)
    }

    /// The item without the pause and the conjunction that lead to the next cue.
    private static func strippingSeparators(_ raw: Substring) -> Substring {
        func trimmed(_ slice: Substring) -> Substring {
            var result = trimmingTrailing(slice)
            while let last = result.last, cueDelimiters.contains(last) || endsWithSpacedDash(result) {
                result = trimmingTrailing(result.dropLast())
            }
            return result
        }
        let item = trimmed(raw)
        return strippingConjunction(item).map(trimmed) ?? item
    }

    /// Nil without a final "y" or "and". A capital one is a name ("eje Y").
    private static func strippingConjunction(_ raw: Substring) -> Substring? {
        let slice = trimmingTrailing(raw)
        let word = slice.suffix(4).reversed().prefix(while: \.isLetter)
        let start = slice.index(slice.endIndex, offsetBy: -word.count)
        let isSentenceStart = start == slice.startIndex || endsAtClauseBoundary(slice[..<start])
        let spelled = String(slice[start...])
        return conjunctions.contains(isSentenceStart ? spelled.lowercased() : spelled) ? slice[..<start] : nil
    }

    private static func endsWithSpacedDash(_ slice: Substring) -> Bool {
        slice.last == "-" && slice.suffix(2).first?.isWhitespace == true
    }

    /// True for an empty head too: the cue then starts its line.
    private static func endsAtClauseBoundary(_ rawHead: Substring) -> Bool {
        let head = trimmingTrailing(rawHead)
        return head.last.map { clauseBoundaries.contains($0) || endsWithSpacedDash(head) } ?? true
    }

    private static func capitalizingItem(_ body: Substring) -> String {
        guard let first = body.first, first.isLowercase else { return String(body) }
        let word = trimmingTrailing(body.prefix { !$0.isWhitespace }) { ".,;:!?".contains($0) }
        // Addresses, paths, identifiers and names such as "iOS" keep their spelling.
        if word.contains(where: { $0.isUppercase || "./:@_".contains($0) }) { return String(body) }
        return first.uppercased() + body.dropFirst()
    }

    /// Where the item starts after the cue's delimiter and any pause left behind it; nil without a delimiter.
    private static func bodyStart(after cueEnd: String.Index, in text: String) -> String.Index? {
        func isSpace(_ index: String.Index) -> Bool { index == text.endIndex || text[index].isWhitespace }
        var cursor = skippingHorizontalWhitespace(from: cueEnd, in: text)
        guard cursor < text.endIndex else { return nil }
        let next = text.index(after: cursor)
        let isDash = text[cursor] == "-" && (cursor > cueEnd || isSpace(next))
        guard isDash || cueDelimiters.contains(text[cursor]) else { return nil }
        // "Number 1,500" and "point 1:30" are figures.
        if cursor == cueEnd, next < text.endIndex, text[next].isNumber, text[text.index(before: cueEnd)].isNumber {
            return nil
        }
        cursor = next
        while cursor < text.endIndex {
            let after = text.index(after: cursor)
            guard isSpace(cursor) || cueDelimiters.contains(text[cursor])
                    || (".-".contains(text[cursor]) && isSpace(after)) else { break }
            cursor = after
        }
        return cursor
    }

    private static func skippingHorizontalWhitespace(from index: String.Index, in text: String) -> String.Index {
        var cursor = index
        while cursor < text.endIndex, text[cursor] == " " || text[cursor] == "\t" {
            cursor = text.index(after: cursor)
        }
        return cursor
    }

    private static func isOnExistingListLine(
        _ index: String.Index, lineStart: String.Index, in text: String
    ) -> Bool {
        var cursor = skippingHorizontalWhitespace(from: lineStart, in: text)
        guard cursor < index else { return false }
        let first = text[cursor]
        if first == "-" || first == "*" || first == "\u{2022}" {
            let after = text.index(after: cursor)
            return after < index && (text[after] == " " || text[after] == "\t")
        }
        var digits = 0
        while cursor < index, text[cursor].isASCII, text[cursor].isNumber, digits < 2 {
            cursor = text.index(after: cursor)
            digits += 1
        }
        guard digits > 0, cursor < index, text[cursor] == "." || text[cursor] == ")" else { return false }
        let after = text.index(after: cursor)
        return after < index && (text[after] == " " || text[after] == "\t")
    }
}
