import Foundation

/// Formats explicit ES/EN spoken ordinal and labeled-number sequences into
/// `"- "` bulleted lists while leaving prose and partial cues untouched.
public enum DictationCleanLists {
    private enum Family: Equatable {
        case ordinal
        case labeledNumber
    }

    private struct Cue {
        let family: Family
        let rank: Int
        let range: Range<String.Index>
        let bodyStart: String.Index
    }

    private struct SpokenList {
        let editStart: String.Index
        var editEnd: String.Index
        var trimsTrailingSeparator = false
        let cues: [Cue]
    }

    private struct BoundarySplit {
        let leadStart: String.Index
        let previousEnd: String.Index?
        let trimPreviousTail: Bool
    }

    private static let maximumItems = 10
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
    private static let blockedPredecessors: Set<String> = [
        "a", "an", "the", "my", "your", "his", "her", "its", "our", "their",
        "el", "la", "los", "las", "un", "una", "mi", "tu", "su",
        "por", "en", "de", "del", "al", "for", "in", "on", "of", "at", "to",
        "if", "si", "when", "cuando", "unless"
    ]
    private static let conjunctions: Set<String> = ["y", "and"]
    private static let cueDelimiters: Set<Character> = [",", ";", ":", "\u{2014}"]
    private static let clauseBoundaries: Set<Character> = [",", ";", ":", ".", "!", "?", "\u{2026}", "\u{2014}", "\n"]
    private static let sentenceBoundaries: Set<Character> = [".", "!", "?", "\u{2026}", "\n"]
    private static let trimPunctuation = CharacterSet(charactersIn: ".,;:!?")

    private static let cueExpression: NSRegularExpression? = {
        let ordinals = ordinalRanks.keys.sorted { $0.count > $1.count }
            .map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        let cardinals = cardinalRanks.keys.sorted { $0.count > $1.count }
            .map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        let labels = "punto|n\u{FA}mero|numero|number|point|item"
        let pattern = "(?<![\\p{L}\\p{N}])(?:(?<labeled>(?:\(labels))[ \\t]+(?<cardinal>\(cardinals)))"
            + "|(?<ordinal>\(ordinals)))(?![\\p{L}\\p{N}])"
        return try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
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
        let lists = findLists(in: text, claimed: claimed, excludedRanges: exclusions, stopAfterFirst: false)
        guard !lists.isEmpty else { return rawText }
        var output = ""
        output.reserveCapacity(text.count)
        var cursor = text.startIndex
        for (offset, list) in lists.enumerated() {
            if cursor < list.editStart { output.append(contentsOf: text[cursor..<list.editStart]) }
            if offset > 0, !output.isEmpty, !output.hasSuffix("\n") { output.append("\n") }
            output.append(render(list, trimLeadStart: offset > 0, in: text))
            cursor = list.editEnd
        }
        if cursor < text.endIndex { output.append(contentsOf: text[cursor...]) }
        return output
    }

    public static func containsSpokenListCue(in text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let normalized = text.precomposedStringWithCanonicalMapping
        return !findLists(
            in: normalized, claimed: { _ in false }, excludedRanges: [], stopAfterFirst: true
        ).isEmpty
    }

    private static func findLists(
        in text: String,
        claimed: (String) -> Bool,
        excludedRanges: [Range<String.Index>],
        stopAfterFirst: Bool
    ) -> [SpokenList] {
        guard let expression = cueExpression else { return [] }
        let matches = expression.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard matches.count >= 2 else { return [] }
        let codeSpans = text.contains("`") ? DictationSpokenQuantities.codeSpans(in: text) : []
        var cues: [Cue] = []
        cues.reserveCapacity(matches.count)
        var lineStart = text.startIndex
        var scanCursor = text.startIndex
        var codeIndex = 0
        for match in matches {
            guard let range = Range(match.range, in: text) else { continue }
            if let newline = text[scanCursor..<range.lowerBound].lastIndex(of: "\n") {
                lineStart = text.index(after: newline)
            }
            scanCursor = range.lowerBound
            while codeIndex < codeSpans.count, codeSpans[codeIndex].upperBound <= range.lowerBound {
                codeIndex += 1
            }
            let inCodeSpan = codeIndex < codeSpans.count && codeSpans[codeIndex].overlaps(range)
            if !inCodeSpan, let cue = parseCue(match, range: range, lineStart: lineStart, in: text) {
                cues.append(cue)
            }
        }
        guard cues.count >= 2 else { return [] }
        return assembleLists(
            from: cues, in: text, claimed: claimed, excludedRanges: excludedRanges, stopAfterFirst: stopAfterFirst)
    }

    private static func parseCue(
        _ match: NSTextCheckingResult, range: Range<String.Index>, lineStart: String.Index, in text: String
    ) -> Cue? {
        guard !isOnExistingListLine(range.lowerBound, lineStart: lineStart, in: text),
              !hasOpeningQuote(before: range.lowerBound, in: text),
              let bodyStart = delimiterEnd(after: range.upperBound, in: text) else { return nil }
        if let prev = DictationCleanCommands.previousWord(before: range.lowerBound, in: text),
           blockedPredecessors.contains(prev) {
            return nil
        }
        if let cardinalRange = Range(match.range(withName: "cardinal"), in: text),
           let rank = cardinalRanks[text[cardinalRange].lowercased()] {
            return Cue(family: .labeledNumber, rank: rank, range: range, bodyStart: bodyStart)
        }
        if let ordinalRange = Range(match.range(withName: "ordinal"), in: text),
           let rank = ordinalRanks[text[ordinalRange].lowercased()] {
            return Cue(family: .ordinal, rank: rank, range: range, bodyStart: bodyStart)
        }
        return nil
    }

    private static func assembleLists(
        from cues: [Cue],
        in text: String,
        claimed: (String) -> Bool,
        excludedRanges: [Range<String.Index>],
        stopAfterFirst: Bool
    ) -> [SpokenList] {
        var lists: [SpokenList] = []
        var index = 0
        var lineEnd = text.firstIndex(of: "\n") ?? text.endIndex
        while index < cues.count {
            guard cues[index].rank == 1 else { index += 1; continue }
            var sequence = [cues[index]]
            var nextIndex = index + 1
            while nextIndex < cues.count, sequence.count < maximumItems {
                let candidate = cues[nextIndex]
                guard candidate.family == sequence[0].family,
                      candidate.rank == sequence.count + 1,
                      let previous = sequence.last,
                      hasClauseBoundary(from: previous.bodyStart, to: candidate.range.lowerBound, in: text)
                else { break }
                sequence.append(candidate)
                nextIndex += 1
            }
            let lastBodyStart = sequence[sequence.count - 1].bodyStart
            while lineEnd < lastBodyStart, lineEnd < text.endIndex {
                lineEnd = text[text.index(after: lineEnd)...].firstIndex(of: "\n") ?? text.endIndex
            }
            guard sequence.count >= 2,
                  !sequence.contains(where: { isProtected($0, in: text, claimed: claimed, excluded: excludedRanges) }),
                  hasNonEmptyBodies(sequence, end: lineEnd, in: text)
            else { index += 1; continue }
            let split = splitBoundary(before: sequence[0].range.lowerBound, after: lists.last, in: text)
            if let prevEnd = split.previousEnd, !lists.isEmpty {
                lists[lists.count - 1].editEnd = prevEnd
                lists[lists.count - 1].trimsTrailingSeparator = split.trimPreviousTail
            }
            lists.append(SpokenList(editStart: split.leadStart, editEnd: lineEnd, cues: sequence))
            if stopAfterFirst { return lists }
            index = nextIndex
        }
        return lists
    }

    private static func splitBoundary(
        before firstCue: String.Index, after previous: SpokenList?, in text: String
    ) -> BoundarySplit {
        guard let previous, let lastPrevCue = previous.cues.last else {
            return BoundarySplit(leadStart: text.startIndex, previousEnd: nil, trimPreviousTail: false)
        }
        let searchRange = lastPrevCue.bodyStart..<firstCue
        guard let split = lastSentenceBoundary(in: searchRange, of: text) else {
            return BoundarySplit(leadStart: firstCue, previousEnd: firstCue, trimPreviousTail: true)
        }
        let afterSplit = text.index(after: split)
        return BoundarySplit(leadStart: afterSplit, previousEnd: afterSplit, trimPreviousTail: false)
    }

    private static func lastSentenceBoundary(in range: Range<String.Index>, of text: String) -> String.Index? {
        var cursor = range.upperBound
        while cursor > range.lowerBound {
            cursor = text.index(before: cursor)
            let ch = text[cursor]
            guard sentenceBoundaries.contains(ch) else { continue }
            if ch == ".", isNonSentenceDot(at: cursor, in: text) { continue }
            return cursor
        }
        return nil
    }

    private static func isNonSentenceDot(at dot: String.Index, in text: String) -> Bool {
        guard DictationCleanCommands.isNonSentencePeriod(at: dot, in: text) else { return false }
        let after = text.index(after: dot)
        if after < text.endIndex, text[after].isLetter || text[after].isNumber { return true }
        guard dot > text.startIndex else { return false }
        let prev = text.index(before: dot)
        if text[prev].isLowercase {
            if prev == text.startIndex { return false }
            let beforePrev = text[text.index(before: prev)]
            if !(beforePrev.isLetter || beforePrev.isNumber || beforePrev == ".") { return false }
        }
        return true
    }

    private static func render(_ list: SpokenList, trimLeadStart: Bool, in text: String) -> String {
        var result = formatLeadIn(
            text[list.editStart..<list.cues[0].range.lowerBound], trimLeading: trimLeadStart)
        var bullets: [String] = []
        bullets.reserveCapacity(list.cues.count)
        for offset in list.cues.indices {
            let cue = list.cues[offset]
            let isLast = offset + 1 == list.cues.count
            let end = isLast ? list.editEnd : list.cues[offset + 1].range.lowerBound
            let body = cleanedItemBody(
                text[cue.bodyStart..<end], trimTrailingSeparator: !isLast || list.trimsTrailingSeparator)
            bullets.append("- " + capitalizingItem(body))
        }
        result.append(bullets.joined(separator: "\n"))
        return result
    }

    private static func formatLeadIn(_ raw: Substring, trimLeading: Bool) -> String {
        var lead = raw
        if trimLeading {
            while let first = lead.first, first == " " || first == "\t" { lead = lead.dropFirst() }
        }
        lead = trimHorizontalTrailing(lead)
        guard let last = lead.last else { return "" }
        if last == "\n" { return String(lead) }
        if last == "," || last == ";" || last == "\u{2014}" || (last == "-" && hasSpaceBeforeLast(lead)) {
            let trimmed = trimHorizontalTrailing(lead.dropLast())
            return trimmed.isEmpty ? "" : String(trimmed) + ":\n"
        }
        if ".!?:".contains(last) || last == "\u{2026}" { return String(lead) + "\n" }
        return String(lead) + ":\n"
    }

    private static func trimHorizontalTrailing(_ slice: Substring) -> Substring {
        var result = slice
        while let last = result.last, last == " " || last == "\t" { result = result.dropLast() }
        return result
    }

    private static func hasSpaceBeforeLast(_ slice: Substring) -> Bool {
        guard let prev = slice.dropLast().last else { return false }
        return prev == " " || prev == "\t"
    }

    private static func cleanedItemBody(_ raw: Substring, trimTrailingSeparator: Bool) -> String {
        var slice = raw
        while let first = slice.first, first == " " || first == "\t" { slice = slice.dropFirst() }
        while let last = slice.last, last.isWhitespace { slice = slice.dropLast() }
        if trimTrailingSeparator {
            if let trimmed = strippingTrailingConjunction(slice) {
                slice = trimmed
                while let last = slice.last, last.isWhitespace { slice = slice.dropLast() }
            }
            while let last = slice.last, last == "," || last == ";" { slice = slice.dropLast() }
            while let last = slice.last, last.isWhitespace { slice = slice.dropLast() }
        }
        return String(slice)
    }

    private static func strippingTrailingConjunction(_ slice: Substring) -> Substring? {
        guard let lastWordStart = slice.lastIndex(where: { $0.isWhitespace || $0 == "," || $0 == ";" }) else {
            return nil
        }
        let word = slice[slice.index(after: lastWordStart)...].lowercased()
        guard conjunctions.contains(word) else { return nil }
        return slice[...lastWordStart]
    }

    private static func capitalizingItem(_ body: String) -> String {
        guard let first = body.first, first.isLowercase else { return body }
        let firstWord = body.prefix { !$0.isWhitespace && $0 != "," && $0 != ";" && $0 != ":" }
        let trimmedWord = firstWord.trimmingCharacters(in: trimPunctuation)
        if firstWord.dropFirst().contains(where: \.isUppercase)
            || firstWord.hasPrefix("http://") || firstWord.hasPrefix("https://")
            || firstWord.hasPrefix("www.") || firstWord.contains("@")
            || firstWord.contains("/") || trimmedWord.contains(".") {
            return body
        }
        return String(first).uppercased() + body.dropFirst()
    }

    private static func hasNonEmptyBodies(_ cues: [Cue], end listEnd: String.Index, in text: String) -> Bool {
        for offset in cues.indices {
            let cue = cues[offset]
            let end = offset + 1 < cues.count ? cues[offset + 1].range.lowerBound : listEnd
            let body = cleanedItemBody(text[cue.bodyStart..<end], trimTrailingSeparator: offset + 1 < cues.count)
            if !body.contains(where: { $0.isLetter || $0.isNumber }) { return false }
        }
        return true
    }

    private static func delimiterEnd(after index: String.Index, in text: String) -> String.Index? {
        var cursor = index
        while cursor < text.endIndex, text[cursor] == " " || text[cursor] == "\t" {
            cursor = text.index(after: cursor)
        }
        guard cursor < text.endIndex else { return nil }
        let ch = text[cursor]
        if cueDelimiters.contains(ch) {
            return skippingHorizontalWhitespace(from: text.index(after: cursor), in: text)
        }
        if ch == "-" {
            let afterDash = text.index(after: cursor)
            let hasSpaceBefore = cursor > index
            let hasSpaceAfter = afterDash < text.endIndex && (text[afterDash] == " " || text[afterDash] == "\t")
            guard hasSpaceBefore || hasSpaceAfter else { return nil }
            return skippingHorizontalWhitespace(from: afterDash, in: text)
        }
        return nil
    }

    private static func skippingHorizontalWhitespace(from index: String.Index, in text: String) -> String.Index {
        var cursor = index
        while cursor < text.endIndex, text[cursor] == " " || text[cursor] == "\t" {
            cursor = text.index(after: cursor)
        }
        return cursor
    }

    private static func hasClauseBoundary(
        from previousBodyStart: String.Index, to cueStart: String.Index, in text: String
    ) -> Bool {
        var head = text[previousBodyStart..<cueStart]
        while let last = head.last, last == " " || last == "\t" { head = head.dropLast() }
        if head.isEmpty { return false }
        if let last = head.last, clauseBoundaries.contains(last) { return true }
        if head.hasSuffix(" -") || head.hasSuffix("\t-") { return true }
        if let trimmed = strippingTrailingConjunction(head) {
            var beforeConj = trimmed
            while let last = beforeConj.last, last == " " || last == "\t" { beforeConj = beforeConj.dropLast() }
            if let last = beforeConj.last, clauseBoundaries.contains(last) { return true }
            if beforeConj.hasSuffix(" -") || beforeConj.hasSuffix("\t-") { return true }
        }
        return false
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

    private static func hasOpeningQuote(before index: String.Index, in text: String) -> Bool {
        index > text.startIndex && DictationCleanCommands.openingQuotes.contains(text[text.index(before: index)])
    }

    private static func isProtected(
        _ cue: Cue, in text: String, claimed: (String) -> Bool, excluded: [Range<String.Index>]
    ) -> Bool {
        claimed(String(text[cue.range])) || excluded.contains { $0.overlaps(cue.range) }
    }
}
