import Foundation
import NaturalLanguage

/// Deterministic guard for a generative dictation rewrite: the polished text may fix
/// form, never facts. Any doubt keeps the clean text, so the checks favor refusal.
public enum DictationPolishFidelity {
    public enum Violation: Equatable, Sendable {
        case numbers
        case identifiers
        case protectedTerm
        case negation
        case length
        case list
        case language
        case preamble
        case empty
    }

    static let minimumLengthRatio = 0.6
    static let maximumLengthRatio = 1.4
    private static let languageCheckMinimumLetters = 40
    private static let languageConfidence = 0.8

    private static let negations: Set<String> = [
        "no", "not", "never", "none", "nobody", "nothing", "neither", "nor", "without", "cannot",
        "nunca", "jam\u{E1}s", "nada", "nadie", "ninguno", "ninguna", "ning\u{FA}n", "tampoco", "ni", "sin"
    ]
    private static let negativeConjunctions: Set<String> = ["ni", "nor"]
    private static let preambles = [
        "here is", "here's", "sure", "certainly", "rewritten", "polished", "corrected",
        "aqu\u{ED} est\u{E1}", "aqu\u{ED} tienes", "claro", "por supuesto", "texto corregido", "texto pulido"
    ]
    /// Clause-delimited self-correction cues with non-empty follow-up text, so prose
    /// ("actually no budget", "espera no pagar", "Actually no.") never matches.
    private static let selfCorrectionCuePattern =
        #"(?:^|[,;:.!?\x{2026}\x{2014}-][ \t]+)("# + selfCorrectionCues + #")(?=[,;:\x{2014}.][ \t]+\S)"#
    private static let selfCorrectionCues =
        #"actually\s+no|wait\s+no|no\s+wait|sorry\s+no|scratch\s+that|i\s+mean"#
        + #"|mejor\s+dicho|espera\s+no|perd[\x{F3}o]n\s+no|borra\s+eso|olvida\s+eso"#
    /// Any sign of a correction, even in prose: its discarded number must never become digits.
    private static let possibleCorrectionPattern =
        #"\b(?:"# + selfCorrectionCues + #"|no,?\s+espera|digo|perd[\x{F3}o]n|sorry|actually|rather)\b"#
    private static let noTermStopwords: Set<String> = [
        "es", "is", "us", "as", "te", "me", "se", "le", "de", "la",
        "el", "lo", "va", "he", "we", "be", "to", "do", "in", "on"
    ]
    /// "no. JS" is a pause artifact only where "no" cannot negate: after a preposition or article.
    private static let pauseArtifactPredecessors: Set<String> = [
        "with", "using", "use", "in", "on", "of", "for", "via", "from", "the", "a", "an",
        "con", "en", "de", "del", "para", "por", "usando", "usa", "usar", "sobre", "desde",
        "el", "la", "los", "las", "un", "una"
    ]

    /// Returns the first rule the candidate breaks, or nil when it is safe to paste.
    /// `protectedTerms` are the user's own spellings (dictionary replacements and vocabulary).
    /// `literalPhrases` are words the user kept with "literal"; they may only gain the capital of a sentence.
    /// A recipe may restructure: its length is free and list markers are not numbers.
    /// Otherwise bullets stay as they are, unless `mayStartList` and the original speaks a list.
    /// `contextTerms` are spelling hints, not protected: joining the spoken words of one is not a shortening.
    public static func violation(
        original: String, candidate: String, protectedTerms: [String] = [], literalPhrases: [String] = [],
        contextTerms: [String] = [], allowsRestructuring: Bool = false, mayStartList: Bool = true
    ) -> Violation? {
        var candidate = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else { return .empty }
        if let before = dominantLanguage(of: original), let after = dominantLanguage(of: candidate),
           before != after {
            return .language
        }
        if allowsRestructuring { candidate = strippingListMarkers(candidate) }
        // Clean capitalizes each item it writes, so spellings are still checked against the words as they were.
        let written = allowsRestructuring || !mayStartList
            ? original : writingSpokenList(in: original, as: candidate)
        if !numbersMatch(original: written, candidate: candidate, allowsRestructuring: allowsRestructuring) {
            return .numbers
        }
        if let violation = identifierViolation(
            original: original, candidate: candidate, protectedTerms: protectedTerms) {
            return violation
        }
        if literalPhrases.contains(where: { phrase in
            containsWord(phrase, in: original, caseSensitive: true)
                && !containsWord(phrase, in: candidate, caseSensitive: true)
                && !containsWord(phrase.prefix(1).uppercased() + phrase.dropFirst(), in: candidate, caseSensitive: true)
        }) {
            return .protectedTerm
        }
        if !negationsMatch(
            proseOriginal: strippingIdentifiers(from: written),
            proseCandidate: strippingIdentifiers(from: candidate), protectedTerms: protectedTerms) {
            return .negation
        }
        if !allowsRestructuring, let violation = formViolation(
            original: written, candidate: candidate, contextTerms: contextTerms) {
            return violation
        }
        if startsWithPreamble(candidate) && !startsWithPreamble(original) { return .preamble }
        return nil
    }

    private static func numbersMatch(original: String, candidate: String, allowsRestructuring: Bool) -> Bool {
        let covers = allowsRestructuring ? multisetContains : isSubsequence
        let original = original.precomposedStringWithCanonicalMapping
        let candidate = candidate.precomposedStringWithCanonicalMapping
        let before = amounts(in: original)
        let after = amounts(in: candidate)
        guard unitsMatch(before, in: original, after, in: candidate) else { return false }
        if digitsMatch(original: original, before.compactMap(\.digits), after.compactMap(\.digits), covers),
           numberWordsMatch(before, after, covers) {
            return true
        }
        return before.count == after.count
            && isConversion(before, after, allowsRestructuring: allowsRestructuring)
            && fractionWords(in: original) == fractionWords(in: candidate)
            && original.range(
                of: possibleCorrectionPattern, options: [.regularExpression, .caseInsensitive]) == nil
    }

    private static func digitsMatch(
        original: String, _ before: [String], _ after: [String], _ covers: ([String], [String]) -> Bool
    ) -> Bool {
        guard covers(before, after) else { return false }
        if before.count == after.count { return true }
        // When the speaker explicitly self-corrected ("at 3, actually no, at 4"),
        // Polish may drop superseded numbers inside the discarded clause right before the cue,
        // never numbers in earlier sentences or after the cue, and never invent new ones.
        let normalized = original.precomposedStringWithCanonicalMapping
        guard let cue = selfCorrectionCueRanges(in: normalized).last else { return false }
        let discardedStart = DictationCleanCommands.startOfPrecedingClause(before: cue.lowerBound, in: normalized)
        let requiredBefore = amounts(in: String(normalized[..<discardedStart])).compactMap(\.digits)
        let requiredAfter = amounts(in: String(normalized[cue.upperBound...])).compactMap(\.digits)
        return !requiredAfter.isEmpty && covers(after, requiredBefore + requiredAfter)
    }

    /// Repetitions, lists and corrections drop number words, but a new one changes the amount.
    private static func numberWordsMatch(
        _ before: [Amount], _ after: [Amount], _ covers: ([String], [String]) -> Bool
    ) -> Bool {
        func words(_ amounts: [Amount]) -> [String] { amounts.flatMap(\.words) }
        if covers(words(before), words(after)) { return true }
        // "pick it" may become "pick one" when no number went missing. The English "once" is not one.
        let said = words(before.filter { $0.run != ["once"] })
        return covers(words(after), said) && covers(said, words(after.filter { !$0.isProse }))
    }

    /// "cinco mil" and "5,000" replace each other only when every other amount is still there.
    private static func isConversion(_ before: [Amount], _ after: [Amount], allowsRestructuring: Bool) -> Bool {
        var remaining = before
        for amount in after {
            guard let index = remaining.firstIndex(where: { $0.isRewritten(as: amount) }),
                  index == 0 || allowsRestructuring else { return false }
            remaining.remove(at: index)
        }
        return true
    }

    private static func negationsMatch(
        proseOriginal: String, proseCandidate: String, protectedTerms: [String]
    ) -> Bool {
        let before = negationMarkers(in: proseOriginal)
        let after = negationMarkers(in: proseCandidate)
        // Candidate must never invent a negation, and must keep every one the speaker still means.
        guard multisetContains(before, sub: after) else { return false }
        if before.count == after.count { return true }
        var kept = proseOriginal.precomposedStringWithCanonicalMapping
        // In order, so each clause is compared with what replaced it. The cues after it never move from the end.
        for later in selfCorrectionCueRanges(in: kept).indices.reversed() {
            let cue = selfCorrectionCueRanges(in: kept).suffix(later + 1).first
            if let cue, let clause = restatedNegationRange(before: cue, in: kept) {
                kept.replaceSubrange(clause, with: " ")
            }
        }
        kept = strippingSafeNegationArtifacts(from: kept, candidate: proseCandidate, protectedTerms: protectedTerms)
        kept = collapsingNegatedFalseStarts(in: kept, candidate: proseCandidate)
        return multisetContains(after, sub: negationMarkers(in: kept))
    }

    /// The clause a self-correction discards and its cue, when the replacement negates the same words again
    /// or opens with the only negation of the clause.
    private static func restatedNegationRange(
        before cue: Range<String.Index>, in text: String
    ) -> Range<String.Index>? {
        let start = DictationCleanCommands.startOfPrecedingClause(before: cue.lowerBound, in: text)
        let replacementStart = text[cue.upperBound...].firstIndex { $0.isLetter || $0.isNumber } ?? text.endIndex
        let replacementEnd = DictationCleanCommands.endOfPostClause(from: replacementStart, in: text)
        let discarded = strippingSelfCorrectionCues(from: String(text[start..<cue.lowerBound]))
        let replacement = String(text[replacementStart..<replacementEnd])
        let isRestated = multisetContains(negatedWords(in: replacement), sub: negatedWords(in: discarded))
            || negationMarkers(in: discarded) == words(in: replacement).prefix(1).map { negationMarker(for: $0) }
        return isRestated ? start..<cue.upperBound : nil
    }

    /// Each negation with the word after it: "no canceles".
    private static func negatedWords(in text: String) -> [String] {
        let words = words(in: text)
        return zip(words, words.dropFirst() + [""]).compactMap { word, next in
            negationMarker(for: word).map { $0 + " " + next }
        }
    }

    /// "I don't, I don't think so" negates once. In "no, no canceles" the first "no" may be an answer,
    /// so a lone negation before a word collapses only when the candidate still negates that word.
    private static func collapsingNegatedFalseStarts(in text: String, candidate: String) -> String {
        let candidate = candidate.precomposedStringWithCanonicalMapping.replacingOccurrences(of: "\u{2019}", with: "'")
        var collapsed = text.replacingOccurrences(of: "\u{2019}", with: "'")
        let pattern = #"(?<![\p{L}\p{N}'])((?:[\p{L}']++[ \t]+){0,7}[\p{L}']++)"#
            + #"(?:(?:[ \t,;\x{2026}\x{2013}\x{2014}-]|\.{2,}+)++\1)+(?![\p{L}\p{N}'])"#
            + #"(?:[ \t]+[^\p{L}\p{N}\s,;.:!?\x{2026}\x{2013}\x{2014}-]*([\p{L}\p{N}]+))?"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
        let matches = regex.matches(in: collapsed, range: NSRange(collapsed.startIndex..., in: collapsed))
        for match in matches.reversed() {
            guard let full = Range(match.range, in: collapsed),
                  let start = Range(match.range(at: 1), in: collapsed) else { continue }
            let phrase = String(collapsed[start])
            guard !negationMarkers(in: phrase).isEmpty else { continue }
            let next = Range(match.range(at: 2), in: collapsed).map { " " + collapsed[$0] } ?? ""
            if words(in: phrase).count == 1,
               !containsWord(phrase + next, in: candidate, caseSensitive: false) { continue }
            collapsed.replaceSubrange(full, with: phrase + next)
        }
        return collapsed
    }

    private static func lengthMatches(original: String, candidate: String, contextTerms: [String]) -> Bool {
        let count = words(in: candidate).count
        if lengthMatches(original: original, candidateCount: Double(count)) { return true }
        let joined = joinedContextWords(original: original, candidate: candidate, contextTerms: contextTerms)
        return joined > 0 && lengthMatches(original: original, candidateCount: Double(count + joined))
    }

    private static func lengthMatches(original: String, candidateCount: Double) -> Bool {
        let originalCount = Double(max(words(in: original).count, 1))
        let baseRatio = candidateCount / originalCount
        if baseRatio >= minimumLengthRatio && baseRatio <= maximumLengthRatio { return true }
        let normalized = original.precomposedStringWithCanonicalMapping
        guard let cue = selfCorrectionCueRanges(in: normalized).last else { return false }
        let discardedStart = DictationCleanCommands.startOfPrecedingClause(before: cue.lowerBound, in: normalized)
        let surviving = String(normalized[..<discardedStart]) + " " + String(normalized[cue.upperBound...])
        let survivingCount = Double(max(words(in: surviving).count, 1))
        let lowerBound = min(originalCount, survivingCount) * minimumLengthRatio
        let upperBound = max(originalCount, survivingCount) * maximumLengthRatio
        return candidateCount >= lowerBound && candidateCount <= upperBound
    }

    private static func isSubsequence(_ superset: [String], sub: [String]) -> Bool {
        var remaining = sub[...]
        for item in superset where item == remaining.first { remaining.removeFirst() }
        return remaining.isEmpty
    }

    private static func multisetContains(_ superset: [String], sub: [String]) -> Bool {
        var counts: [String: Int] = [:]
        for item in superset { counts[item, default: 0] += 1 }
        for item in sub {
            guard let remaining = counts[item], remaining > 0 else { return false }
            counts[item] = remaining - 1
        }
        return true
    }

    private static func selfCorrectionCueRanges(in text: String) -> [Range<String.Index>] {
        guard let regex = try? NSRegularExpression(pattern: selfCorrectionCuePattern, options: [.caseInsensitive])
        else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range(at: 1), in: text) }
    }

    private static func strippingSelfCorrectionCues(from text: String) -> String {
        var cleaned = text
        for cue in selfCorrectionCueRanges(in: text).reversed() { cleaned.replaceSubrange(cue, with: " ") }
        return cleaned
    }

    /// Removes negation words that belong strictly to a clause-delimited self-correction cue
    /// or to a phonetic "no <frag>" mishearing resolved into a newly introduced `No*` vocabulary term.
    private static func strippingSafeNegationArtifacts(
        from original: String, candidate: String, protectedTerms: [String]
    ) -> String {
        var cleaned = strippingSelfCorrectionCues(from: original.precomposedStringWithCanonicalMapping)
        var termBudgets: [(term: String, remaining: Int)] = []
        for term in protectedTerms {
            let folded = term.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            guard folded.hasPrefix("no"), folded.count >= 4,
                  !containsWord(term, in: original, caseSensitive: false) else { continue }
            let introducedCount = wordMatchCount(term, in: candidate, caseSensitive: true)
            if introducedCount > 0 { termBudgets.append((term, introducedCount)) }
        }
        guard !termBudgets.isEmpty,
              let regex = try? NSRegularExpression(
                pattern: #"(?<![\p{L}\p{N}])no([.,]?)\s+([\p{L}\p{N}]+)(?![\p{L}\p{N}])"#,
                options: [.caseInsensitive]) else { return cleaned }
        let matches = regex.matches(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned))
        for match in matches.reversed() {
            guard let full = Range(match.range, in: cleaned),
                  let second = Range(match.range(at: 2), in: cleaned) else { continue }
            if match.range(at: 1).length > 0,
               !pauseArtifactPredecessors.contains(word(before: full.lowerBound, in: cleaned)) {
                continue
            }
            let fragment = cleaned[second].lowercased()
            if let index = termBudgets.firstIndex(where: {
                $0.remaining > 0 && matchesNoTermTail(fragment: fragment, term: $0.term)
            }) {
                termBudgets[index].remaining -= 1
                cleaned.replaceSubrange(full, with: " ")
            }
        }
        return cleaned
    }

    private static func word(before index: String.Index, in text: String) -> String {
        let prefix = text[..<index]
        guard let range = prefix.range(of: #"\p{L}+[ \t]+$"#, options: .regularExpression) else { return "" }
        return prefix[range].trimmingCharacters(in: .whitespaces).lowercased()
    }

    private static func matchesNoTermTail(fragment: String, term: String) -> Bool {
        guard !noTermStopwords.contains(fragment) else { return false }
        let folded = term.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let parts = folded.split { !($0.isLetter || $0.isNumber) }.map(String.init)
        if parts.count >= 2, let tail = parts.last, tail.count >= 2 {
            if fragment == tail || isShortPhoneticTailMatch(fragment: fragment, tail: tail) {
                return true
            }
            if tail.count >= 4,
               DictationVocabularyNormalizer.damerauLevenshteinDistance(fragment, tail, limit: 1) <= 1 {
                return true
            }
        }
        let remainder = String(folded.dropFirst(2))
        guard remainder.count >= 2 else { return false }
        if fragment == remainder { return true }
        return remainder.count >= 4
            && DictationVocabularyNormalizer.damerauLevenshteinDistance(fragment, remainder, limit: 1) <= 1
    }

    /// Allows Spanish/English phonetic j/g swap on short tails (e.g. "gs" for "js" in Node.js)
    /// without opening distance-1 matching to unrelated 2-letter words like "es" or "te".
    private static func isShortPhoneticTailMatch(fragment: String, tail: String) -> Bool {
        guard fragment.count == tail.count, fragment.count >= 2,
              let fFirst = fragment.first, let tFirst = tail.first,
              fragment.dropFirst() == tail.dropFirst() else { return false }
        return (fFirst == "g" && tFirst == "j") || (fFirst == "j" && tFirst == "g")
    }

    /// URLs, emails, @mentions and #tags must survive byte for byte.
    static func identifiers(in text: String) -> [String] {
        matches(of: identifierPattern, in: text).sorted()
    }

    private static let identifierPattern = #"(?:https?://|www\.)[^\s]+[^\s.,;:!?)\]]"#
        + #"|(?:(?<![\w.+-])|\G)[\w.+-]+@[\w-]+(?:\.[\w-]+)+"#
        + #"|(?<![\w@])[@#]\.?[\p{L}\p{N}_]+(?:(?:/\.?|[.+-])[\p{L}\p{N}_]+)*"#

    /// Names start only where a word does, so a long run without spaces is read once.
    private static let pathPattern = #"(?:~|\.\.?|(?:(?<![\p{L}\p{N}_-])|\G)[\p{L}\p{N}_-]+)?(?:/[\p{L}\p{N}_.-]+){2,}"#
        + #"|(?:~|\.\.?)/[\p{L}\p{N}_.-]+"#
        + #"|/[\p{L}\p{N}_.-]+"#

    /// Masks identifiers and file paths before checking protected spellings so
    /// a lowercase token inside a URL or path never conflicts with exact-case terms.
    static func strippingIdentifiers(from text: String) -> String {
        let pattern = identifierPattern + "|" + pathPattern
        return text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
    }

    /// "1. ", "2) " or "- " at a line start: list structure a recipe may add.
    static func strippingListMarkers(_ text: String) -> String {
        text.replacingOccurrences(
            of: #"(?m)^[ \t]*(?:\d{1,2}[.)]|[-*\x{2022}])[ \t]+"#, with: "", options: .regularExpression)
    }

    private static func formViolation(original: String, candidate: String, contextTerms: [String]) -> Violation? {
        guard lengthMatches(original: original, candidate: candidate, contextTerms: contextTerms) else {
            return .length
        }
        return bulletCount(in: original) == bulletCount(in: candidate) ? nil : .list
    }

    /// When the candidate wrote every item as a bullet, the list it must match no longer has the spoken cues.
    private static func writingSpokenList(in original: String, as candidate: String) -> String {
        let bullets = bulletCount(in: candidate)
        guard bullets > 0 else { return original }
        let listed = DictationCleanLists.applying(to: original)
        return bulletCount(in: listed) == bullets ? listed : original
    }

    private static func bulletCount(in text: String) -> Int {
        text.split(whereSeparator: \.isNewline).count {
            $0.range(of: #"^[ \t]*[-*\x{2022}][ \t]+\S"#, options: .regularExpression) != nil
        }
    }

    /// "ni" and "nor" count once, because "ni pan ni agua" and "pan ni agua" negate the same.
    static func negationMarkers(in text: String) -> [String] {
        var seenConjunctions: Set<String> = []
        return words(in: text).compactMap(negationMarker).filter { marker in
            !negativeConjunctions.contains(marker) || seenConjunctions.insert(marker).inserted
        }
    }

    private static func negationMarker(for word: String) -> String? {
        if word.hasSuffix("n't") || word == "cannot" { return "not" }
        return negations.contains(word) ? word : nil
    }

    public static func words(in text: String) -> [String] {
        text.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .split { !($0.isLetter || $0.isNumber || $0 == "'") }
            .map(String.init)
    }

    static func containsWord(_ term: String, in text: String, caseSensitive: Bool) -> Bool {
        wordMatchCount(term, in: text, caseSensitive: caseSensitive) > 0
    }

    private static func wordMatchCount(_ term: String, in text: String, caseSensitive: Bool) -> Int {
        let trimmed = term.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return 0 }
        let pattern = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: trimmed) + "(?![\\p{L}\\p{N}])"
        let options: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return 0 }
        return regex.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
    }

    private static func startsWithPreamble(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return preambles.contains { lowered.hasPrefix($0) }
    }

    /// Only a long, clearly single-language text has a language to keep; code-switched
    /// dictation stays below the confidence bar and is never refused for it.
    private static func dominantLanguage(of text: String) -> NLLanguage? {
        guard text.filter(\.isLetter).count >= languageCheckMinimumLetters else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first,
              confidence >= languageConfidence else { return nil }
        return language
    }

    static func matches(of pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text).map { String(text[$0]) } }
    }
}

extension DictationPolishFidelity {
    /// Words the rewrite joined by spelling a context term the dictation did not contain:
    /// "dictation capsule view" as `DictationCapsuleView` counts two.
    private static func joinedContextWords(original: String, candidate: String, contextTerms: [String]) -> Int {
        var seen = Set<String>()
        return contextTerms.reduce(0) { total, rawTerm in
            let term = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty, seen.insert(term.lowercased()).inserted,
                  !containsWord(term, in: original, caseSensitive: false) else { return total }
            let joined = segmentCount(of: term) - words(in: term).count
            return total + joined * wordMatchCount(term, in: candidate, caseSensitive: false)
        }
    }

    private static let camelBoundaryRegex = try? NSRegularExpression(
        pattern: #"(?<=[\p{Ll}\p{N}])(?=\p{Lu})|(?<=\p{Lu})(?=\p{Lu}\p{Ll})"#)

    private static func segmentCount(of term: String) -> Int {
        let chunks = term.replacingOccurrences(of: "\u{2019}", with: "'")
            .split { !($0.isLetter || $0.isNumber || $0 == "'") }
        guard let regex = camelBoundaryRegex else { return chunks.count }
        return chunks.reduce(0) { total, chunk in
            let text = String(chunk)
            return total + 1 + regex.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
        }
    }
}
