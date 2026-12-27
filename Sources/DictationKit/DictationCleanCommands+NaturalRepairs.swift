import Foundation

extension DictationCleanCommands {
    // Escaped non-ASCII so the English-source guard never misreads Spanish tokens as prose.
    static let parallelRepairCues: [(canonical: String, first: String, second: String)] = [
        ("actually wait", "actually", "wait"),
        ("no perd\u{F3}n", "no", "perd\u{F3}n"),
        ("no perdon", "no", "perdon"),
        ("no espera", "no", "espera"),
        ("no mejor", "no", "mejor"),
        ("no sorry", "no", "sorry"),
        ("wait no", "wait", "no"),
        ("no wait", "no", "wait")
    ]

    private static let defaultParallelRepairExpression: NSRegularExpression? = {
        buildParallelRepairExpression(cues: parallelRepairCues)
    }()

    /// Cues that collide with ordinary prose ("el jefe no espera el reporte", "no wait at the counter")
    /// need a pause before or inside the cue; before a bare article only a comma counts.
    private static let proseAmbiguousCues: Set<String> = ["no espera", "no wait"]

    private static let repairPrepositions: Set<String> = [
        "a", "al", "con", "de", "del", "desde", "en", "hacia", "hasta", "para", "por", "sin", "sobre",
        "at", "by", "for", "from", "in", "into", "of", "on", "to", "under", "with"
    ]

    private static let repairArticles: Set<String> = [
        "el", "la", "los", "las", "un", "una",
        "the", "a", "an"
    ]

    private static let makeItPrepositions: Set<String> = ["on", "at", "for", "in"]

    /// "wait a minute" / "espera un momento" continue the cue's verb; they name no replacement.
    private static let waitIdiomUnits: Set<String> = [
        "second", "sec", "minute", "min", "moment", "bit",
        "segundo", "minuto", "momento", "rato", "poco"
    ]

    /// Clause connectors and finite/existential markers that prove the span between the anchor
    /// and the cue is ordinary multi-clause prose rather than a discarded noun phrase.
    private static let repairSpanBreakers: Set<String> = [
        "and", "or", "but", "was", "is", "were", "are", "has", "have", "had", "there", "with", "without",
        "sin", "y", "e", "o", "u", "pero", "que", "quien", "nadie", "alguien",
        "hay", "hab\u{ED}a", "hubo", "nunca", "jam\u{E1}s", "tampoco"
    ]

    /// Right before a prose-ambiguous cue, one of these makes it a negation ("there's, no wait, ...").
    private static let proseContractions: Set<String> = [
        "there's", "here's", "it's", "that's", "he's", "she's",
        "isn't", "aren't", "wasn't", "weren't", "hasn't", "haven't", "hadn't",
        "don't", "doesn't", "didn't", "won't", "can't"
    ]

    private static let spanishDirectQuestionOpeners: Set<String> = [
        "cu\u{E1}ndo", "d\u{F3}nde", "ad\u{F3}nde", "qui\u{E9}n", "qui\u{E9}nes",
        "cu\u{E1}l", "cu\u{E1}les", "cu\u{E1}nto", "cu\u{E1}nta", "cu\u{E1}ntos", "cu\u{E1}ntas",
        "c\u{F3}mo"
    ]

    private static let spanishCuantoWords: Set<String> = [
        "cu\u{E1}nto", "cu\u{E1}nta", "cu\u{E1}ntos", "cu\u{E1}ntas"
    ]

    private static let spanishExclamatoryPronouns: Set<String> = [
        "te", "me", "nos", "le", "les", "la", "lo"
    ]

    private static let spanishQueVerbs: Set<String> = [
        "es", "son", "fue", "era", "eran", "ser\u{E1}", "pasa", "pas\u{F3}", "hay",
        "hago", "haces", "hace", "hacemos", "hacen", "hiciste", "hicieron",
        "dijo", "dijiste", "dijeron", "dice", "dicen", "quieres", "quiere", "queremos",
        "opinas", "opina", "significa", "falta", "sigue", "tenemos", "tienes", "tiene"
    ]

    private static let spanishPrepositionalQuestions: [(String, String)] = [
        ("para", "qu\u{E9}"), ("por", "qu\u{E9}"), ("de", "d\u{F3}nde"), ("a", "d\u{F3}nde"),
        ("con", "qui\u{E9}n"), ("para", "cu\u{E1}ndo"), ("hasta", "cu\u{E1}ndo"), ("en", "qu\u{E9}")
    ]

    private static let spanishShortInfinitives: Set<String> = ["ir", "ver", "dar", "ser"]

    private static let englishWhWords: Set<String> = [
        "what", "where", "when", "why", "how", "who"
    ]

    private static let englishTwoWordWhSecond: [String: Set<String>] = [
        "what": ["time"],
        "how": ["much", "many", "long", "often", "far"],
        "which": ["one", "ones"]
    ]

    private static let englishQuestionAuxiliaries: Set<String> = [
        "is", "are", "am", "was", "were", "do", "does", "did",
        "can", "could", "will", "would", "should", "shall", "has", "have", "had",
        "isn't", "aren't", "wasn't", "weren't", "don't", "doesn't", "didn't",
        "can't", "couldn't", "won't", "wouldn't", "shouldn't", "hasn't", "haven't"
    ]

    /// Second finite predicate markers that expose a subject wh-clause ("What is clear is...", "Who was there doesn't...").
    private static let englishSubjectClausePredicates: Set<String> = [
        "is", "was", "are", "were", "isn't", "wasn't", "aren't", "weren't",
        "doesn't", "don't", "didn't", "matters", "means", "remains", "depends"
    ]

    /// Collapses mid-clause conversational repairs ("en X, no espera, en Y" -> "en Y")
    /// only when a repeated preposition/article or "make it" anchors the replacement span.
    public static func applyingParallelRepairs(
        to rawText: String,
        claimed: (String) -> Bool = { _ in false },
        excludedRanges: [Range<String.Index>] = [],
        heard: String? = nil
    ) -> String {
        var unusedLiterals: [Range<String.Index>] = []
        return applyingParallelRepairs(
            to: rawText, claimed: claimed, excludedRanges: excludedRanges,
            heard: heard, shifting: &unusedLiterals)
    }

    static func applyingParallelRepairs(
        to rawText: String,
        claimed: (String) -> Bool = { _ in false },
        excludedRanges: [Range<String.Index>] = [],
        heard: String? = nil,
        shifting literalRanges: inout [Range<String.Index>]
    ) -> String {
        let active = parallelRepairCues.filter { !claimed($0.canonical) }
        guard !active.isEmpty, !rawText.isEmpty else { return rawText }
        var text = rawText.precomposedStringWithCanonicalMapping
        var exclusions = mapRanges(excludedRanges, from: rawText, to: text)
        var shiftedLiterals = mapRanges(literalRanges, from: rawText, to: text)
        let expression = active.count == parallelRepairCues.count
            ? defaultParallelRepairExpression
            : buildParallelRepairExpression(cues: active)
        guard let expression else { return rawText }

        var didMutate = false
        var searchStart = text.startIndex
        while searchStart < text.endIndex {
            let nsRange = NSRange(searchStart..<text.endIndex, in: text)
            guard let match = expression.firstMatch(in: text, range: nsRange),
                  let cueRange = Range(match.range, in: text) else { break }
            if exclusions.contains(where: { $0.overlaps(cueRange) })
                || shiftedLiterals.contains(where: { $0.overlaps(cueRange) })
                || isBlockedBeforeRepairCue(cueRange.lowerBound, in: text) {
                searchStart = cueRange.upperBound
                continue
            }
            var afterCue = cueRange.upperBound
            while afterCue < text.endIndex, ", \t".contains(text[afterCue]) {
                afterCue = text.index(after: afterCue)
            }
            guard afterCue < text.endIndex,
                  !".!?;:\u{2026}\n\r".contains(text[afterCue]),
                  !openingQuotes.contains(text[afterCue]),
                  let repair = locateParallelRepair(
                      cue: (cueRange, afterCue), in: text, claimed: claimed, exclusions: exclusions,
                      pausedAsHeard: hadPauseAsHeard(cueRange, in: text, heard: heard, cues: expression))
            else {
                searchStart = cueRange.upperBound
                continue
            }
            let exclusionOffsets = utf16Offsets(of: exclusions, in: text)
            let literalOffsets = utf16Offsets(of: shiftedLiterals, in: text)
            let shift = replace(
                repair.range, with: repair.replacement, in: &text,
                preserving: ShiftPreservation(start: repair.preservedStart, leadingUTF16: 0))
            exclusions = shift.applied(to: exclusionOffsets, in: text)
            shiftedLiterals = shift.applied(to: literalOffsets, in: text)
            didMutate = true
            searchStart = String.Index(utf16Offset: shift.editStart + repair.replacement.utf16.count, in: text)
        }
        if didMutate { literalRanges = shiftedLiterals }
        return didMutate ? text : rawText
    }

    /// Adds terminal `?` (and Spanish leading `¿`) to unambiguous single-sentence direct questions.
    public static func applyingImplicitQuestions(
        to rawText: String,
        claimed: (String) -> Bool = { _ in false },
        excludedRanges: [Range<String.Index>] = [],
        preservesCodeTokens: Bool = false
    ) -> String {
        var unusedLiterals: [Range<String.Index>] = []
        return applyingImplicitQuestions(
            to: rawText, claimed: claimed, excludedRanges: excludedRanges,
            preservesCodeTokens: preservesCodeTokens, shifting: &unusedLiterals)
    }

    static func applyingImplicitQuestions(
        to rawText: String,
        claimed: (String) -> Bool = { _ in false },
        excludedRanges: [Range<String.Index>] = [],
        preservesCodeTokens: Bool = false,
        shifting literalRanges: inout [Range<String.Index>]
    ) -> String {
        guard !preservesCodeTokens, !rawText.isEmpty else { return rawText }
        let text = rawText.precomposedStringWithCanonicalMapping
        guard !text.contains("\n"), !text.contains(":"), !text.contains(";") else { return rawText }
        let exclusions = mapRanges(excludedRanges, from: rawText, to: text)
        var shiftedLiterals = mapRanges(literalRanges, from: rawText, to: text)
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.first, let last = trimmed.last,
              first != "\u{A1}", !openingQuotes.contains(first),
              last != "!", last != "\u{2026}",
              !trimmed.contains("\","), !trimmed.contains("\u{201D},"), !trimmed.contains("',")
        else { return rawText }
        if !exclusions.isEmpty,
           let firstIdx = text.firstIndex(where: { !$0.isWhitespace }),
           let lastIdx = text.lastIndex(where: { !$0.isWhitespace }),
           exclusions.contains(where: { $0.contains(firstIdx) || $0.contains(lastIdx) }) {
            return rawText
        }
        guard !hasInternalSentenceBreak(in: trimmed) else { return rawText }
        let tokens = wordTokens(in: trimmed)
        guard tokens.count >= 3 else { return rawText }
        let words = tokens.map { trimmed[$0].lowercased().replacingOccurrences(of: "\u{2019}", with: "'") }
        if claimed(words[0]) || claimed("\(words[0]) \(words[1])") { return rawText }

        if isSpanishDirectQuestion(words: words) {
            let formatted = formatQuestion(text, addSpanishOpener: true, shifting: &shiftedLiterals)
            literalRanges = shiftedLiterals
            return formatted
        }
        if last != "?", isEnglishDirectQuestion(words: words) {
            let formatted = formatQuestion(text, addSpanishOpener: false, shifting: &shiftedLiterals)
            literalRanges = shiftedLiterals
            return formatted
        }
        return rawText
    }

    private struct RepairEdit {
        let range: Range<String.Index>
        let replacement: String
        let preservedStart: String.Index?
    }

    private static func buildParallelRepairExpression(
        cues: [(canonical: String, first: String, second: String)]
    ) -> NSRegularExpression? {
        let alternatives = cues.map {
            NSRegularExpression.escapedPattern(for: $0.first) + "[ \\t]*,?[ \\t]+"
                + NSRegularExpression.escapedPattern(for: $0.second)
        }.joined(separator: "|")
        let pattern = "(?<![\\p{L}\\p{N}])(?:\(alternatives))(?![\\p{L}\\p{N}])"
        return try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    private static func isBlockedBeforeRepairCue(_ cueStart: String.Index, in text: String) -> Bool {
        if cueStart > text.startIndex, openingQuotes.contains(text[text.index(before: cueStart)]) {
            return true
        }
        var cursor = cueStart
        while cursor > text.startIndex {
            let prev = text.index(before: cursor)
            if text[prev] == " " || text[prev] == "\t" { cursor = prev } else { break }
        }
        return cursor > text.startIndex && text[text.index(before: cursor)] == ":"
    }

    private static func hasCommaBeforeOrInsideCue(_ cueRange: Range<String.Index>, in text: String) -> Bool {
        text[cueRange].contains(",") || text[..<cueRange.lowerBound].last { $0 != " " && $0 != "\t" } == ","
    }

    private static func hasPauseBeforeOrInsideCue(_ cueRange: Range<String.Index>, in text: String) -> Bool {
        if hasCommaBeforeOrInsideCue(cueRange, in: text) { return true }
        let head = text[..<cueRange.lowerBound]
        guard let last = head.lastIndex(where: { $0 != " " && $0 != "\t" }) else { return false }
        let mark = head[...last]
        if ";\u{2014}\u{2013}\u{2026}".contains(text[last]) || mark.hasSuffix("...") || mark.hasSuffix("--") {
            return true
        }
        // A lone hyphen needs a space after it, so "anti-no" stays one word.
        return text[last] == "-" && text.index(after: last) < cueRange.lowerBound
    }

    /// Filler removal can take a cue's pause with it, so this looks for that pause in the words as heard.
    private static func hadPauseAsHeard(
        _ cueRange: Range<String.Index>, in text: String, heard: String?, cues: NSRegularExpression
    ) -> Bool {
        guard let heard else { return false }
        let words = words(around: cueRange, in: text)
        return cues.matches(in: heard, range: NSRange(heard.startIndex..., in: heard)).contains {
            guard let twin = Range($0.range, in: heard) else { return false }
            return Self.words(around: twin, in: heard) == words && hasPauseBeforeOrInsideCue(twin, in: heard)
        }
    }

    /// The cue with one word on each side, which identifies it across the two texts.
    private static func words(around cueRange: Range<String.Index>, in text: String) -> [String] {
        let tokens = wordTokens(in: text[..<cueRange.lowerBound]).suffix(1) + wordTokens(in: text[cueRange])
            + wordTokens(in: text[cueRange.upperBound...]).prefix(1)
        return tokens.map { text[$0].lowercased() }
    }

    /// How many discarded words the repeated anchor may reach across; nil when it cannot anchor a repair.
    private static func anchorReach(
        _ anchor: String, after cueRange: Range<String.Index>, isAmbiguous: Bool, pausedAsHeard: Bool,
        in text: String
    ) -> Int? {
        if repairPrepositions.contains(anchor) {
            return !isAmbiguous || pausedAsHeard || hasPauseBeforeOrInsideCue(cueRange, in: text) ? 4 : nil
        }
        guard repairArticles.contains(anchor) else { return nil }
        return !isAmbiguous || hasCommaBeforeOrInsideCue(cueRange, in: text) ? 2 : nil
    }

    private static func canonicalCueKey(for cueSlice: Substring) -> String {
        wordTokens(in: cueSlice).map { cueSlice[$0].lowercased() }.joined(separator: " ")
    }

    private static func locateParallelRepair(
        cue: (range: Range<String.Index>, end: String.Index), in text: String,
        claimed: (String) -> Bool, exclusions: [Range<String.Index>], pausedAsHeard: Bool
    ) -> RepairEdit? {
        let (cueRange, afterCue) = cue
        let cueStart = cueRange.lowerBound
        let clauseStart = startOfClauseOrColon(before: cueStart, in: text)
        let prefixTokens = wordTokens(in: text[clauseStart..<cueStart])
        guard !prefixTokens.isEmpty else { return nil }
        let postEnd = endOfPostClause(from: afterCue, in: text)
        let postTokens = wordTokens(in: text[afterCue..<postEnd])
        guard let firstPost = postTokens.first else { return nil }
        let firstWord = text[firstPost].lowercased()
        let cueKey = canonicalCueKey(for: text[cueRange])
        if postTokens.count >= 2, ["a", "un"].contains(firstWord),
           cueKey.hasSuffix("wait") || cueKey.hasSuffix("espera"),
           waitIdiomUnits.contains(text[postTokens[1]].lowercased()) {
            return nil
        }

        let isAmbiguous = proseAmbiguousCues.contains(cueKey)
        if isAmbiguous, let last = prefixTokens.last,
           proseContractions.contains(text[last].lowercased().replacingOccurrences(of: "\u{2019}", with: "'")) {
            return nil
        }
        // English "<prep> <wrong>, <cue>, make it <right>" keeps the earlier preposition.
        if firstWord == "make", postTokens.count >= 3,
           text[postTokens[1]].lowercased() == "it", !claimed("make it"),
           let match = lastMatchingAnchor(
               in: prefixTokens, text: text, matching: { makeItPrepositions.contains($0) }, maxWrongWords: 2) {
            var afterIt = postTokens[1].upperBound
            while afterIt < postEnd, ", \t".contains(text[afterIt]) {
                afterIt = text.index(after: afterIt)
            }
            let replaceRange = match.afterWordSpaces..<afterIt
            guard !exclusions.contains(where: { $0.overlaps(replaceRange) }) else { return nil }
            return RepairEdit(range: replaceRange, replacement: "", preservedStart: nil)
        }

        guard let maxWrongWords = anchorReach(
            firstWord, after: cueRange, isAmbiguous: isAmbiguous, pausedAsHeard: pausedAsHeard, in: text)
        else { return nil }
        guard let match = lastMatchingAnchor(
            in: prefixTokens, text: text, matching: { $0 == firstWord }, maxWrongWords: maxWrongWords)
        else { return nil }
        let replaceRange = match.range.lowerBound..<firstPost.upperBound
        guard !exclusions.contains(where: { $0.overlaps(replaceRange) }) else { return nil }
        var postWord = String(text[firstPost])
        if text[match.range.lowerBound].isUppercase, let head = postWord.first, head.isLowercase {
            postWord = head.uppercased() + postWord.dropFirst()
        }
        return RepairEdit(range: replaceRange, replacement: postWord, preservedStart: firstPost.lowerBound)
    }

    private struct AnchorMatch {
        let range: Range<String.Index>
        let afterWordSpaces: String.Index
    }

    private static func lastMatchingAnchor(
        in tokens: [Range<String.Index>], text: String,
        matching predicate: (String) -> Bool, maxWrongWords: Int
    ) -> AnchorMatch? {
        guard tokens.count >= 2 else { return nil }
        let minIndex = max(0, tokens.count - 1 - maxWrongWords)
        for idx in stride(from: tokens.count - 2, through: minIndex, by: -1) {
            let range = tokens[idx]
            guard predicate(text[range].lowercased()) else { continue }
            let wrongSpanHasBreaker = tokens[(idx + 1)..<tokens.count].contains {
                repairSpanBreakers.contains(text[$0].lowercased())
            }
            if wrongSpanHasBreaker { continue }
            var afterSpaces = range.upperBound
            while afterSpaces < text.endIndex, text[afterSpaces] == " " || text[afterSpaces] == "\t" {
                afterSpaces = text.index(after: afterSpaces)
            }
            return AnchorMatch(range: range, afterWordSpaces: afterSpaces)
        }
        return nil
    }

    private static func startOfClauseOrColon(before index: String.Index, in text: String) -> String.Index {
        let base = startOfPrecedingClause(before: index, in: text)
        if let colon = text[base..<index].lastIndex(of: ":") {
            var after = text.index(after: colon)
            while after < index, text[after] == " " || text[after] == "\t" {
                after = text.index(after: after)
            }
            return after
        }
        return base
    }

    static func endOfPostClause(from start: String.Index, in text: String) -> String.Index {
        var idx = start
        while idx < text.endIndex {
            let ch = text[idx]
            if "\n\r!?;:\u{2026}".contains(ch) { return idx }
            if ch == ".", !isNonSentencePeriod(at: idx, in: text) { return idx }
            idx = text.index(after: idx)
        }
        return text.endIndex
    }

    private static func hasInternalSentenceBreak(in trimmed: String) -> Bool {
        guard let lastIdx = trimmed.indices.last else { return false }
        for idx in trimmed.indices where idx < lastIdx {
            let ch = trimmed[idx]
            if ch == "!" || ch == "?" { return true }
            if ch == ".", !isNonSentencePeriod(at: idx, in: trimmed) { return true }
        }
        return false
    }

    private static func isSpanishDirectQuestion(words: [String]) -> Bool {
        if words[0] == "a", words[1] == "qu\u{E9}", words[2] == "hora" {
            return true
        }
        if spanishPrepositionalQuestions.contains(where: { $0.0 == words[0] && $0.1 == words[1] }) {
            return !isSpanishInfinitive(words[2])
        }
        if spanishDirectQuestionOpeners.contains(words[0]) {
            if spanishCuantoWords.contains(words[0]), spanishExclamatoryPronouns.contains(words[1]) {
                return false
            }
            return !isSpanishInfinitive(words[1])
        }
        if words[0] == "qu\u{E9}" {
            return spanishQueVerbs.contains(words[1])
        }
        return false
    }

    private static func isSpanishInfinitive(_ word: String) -> Bool {
        if spanishShortInfinitives.contains(word) { return true }
        guard word.count >= 4 else { return false }
        let suffixes = ["ar", "er", "ir", "arse", "erse", "irse", "arlo", "erlo", "irlo", "arla", "erla", "irla"]
        return suffixes.contains { word.hasSuffix($0) }
    }

    private static func isEnglishDirectQuestion(words: [String]) -> Bool {
        if englishWhWords.contains(words[0]), englishQuestionAuxiliaries.contains(words[1]) {
            if ["what", "who"].contains(words[0]), ["is", "was"].contains(words[1]),
               words.dropFirst(3).contains(where: { englishSubjectClausePredicates.contains($0) }) {
                return false
            }
            return true
        }
        if let allowedSecond = englishTwoWordWhSecond[words[0]], allowedSecond.contains(words[1]) {
            if englishQuestionAuxiliaries.contains(words[2]) { return true }
            if words[1] == "many", words.count >= 4, englishQuestionAuxiliaries.contains(words[3]) {
                return true
            }
        }
        return false
    }

    private static func formatQuestion(
        _ text: String, addSpanishOpener: Bool, shifting literalRanges: inout [Range<String.Index>]
    ) -> String {
        var out = text
        if let lastNonSpace = out.lastIndex(where: { !$0.isWhitespace }) {
            let ch = out[lastNonSpace]
            if ".,\u{2014}-".contains(ch) {
                replace(lastNonSpace..<out.index(after: lastNonSpace), with: "?", in: &out, shifting: &literalRanges)
            } else if ch != "?" {
                let next = out.index(after: lastNonSpace)
                replace(next..<next, with: "?", in: &out, shifting: &literalRanges)
            }
        }
        if addSpanishOpener, let firstNonSpace = out.firstIndex(where: { !$0.isWhitespace }),
           out[firstNonSpace] != "\u{BF}" {
            replace(firstNonSpace..<firstNonSpace, with: "\u{BF}", in: &out, shifting: &literalRanges)
        }
        return out
    }

    private static func wordTokens<S: StringProtocol>(in slice: S) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var idx = slice.startIndex
        while idx < slice.endIndex {
            let ch = slice[idx]
            if ch.isLetter || ch.isNumber {
                let start = idx
                idx = slice.index(after: idx)
                while idx < slice.endIndex {
                    let next = slice[idx]
                    if next.isLetter || next.isNumber || next == "'" || next == "\u{2019}" {
                        idx = slice.index(after: idx)
                    } else {
                        break
                    }
                }
                ranges.append(start..<idx)
            } else {
                idx = slice.index(after: idx)
            }
        }
        return ranges
    }
}
