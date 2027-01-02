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

    /// Returns the first rule the candidate breaks, or nil when it is safe to paste.
    /// `protectedTerms` are the user's own spellings (dictionary replacements and vocabulary).
    /// `literalPhrases` are words the user kept with "literal"; they may only gain the capital of a sentence.
    /// A recipe may restructure: its length is free and list markers are not numbers.
    /// Otherwise bullets stay as they are, unless `mayStartList` and the original speaks a list.
    public static func violation(
        original: String, candidate: String, protectedTerms: [String] = [], literalPhrases: [String] = [],
        allowsRestructuring: Bool = false, mayStartList: Bool = true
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
            proseCandidate: strippingIdentifiers(from: candidate),
            protectedTerms: protectedTerms, allowsRestructuring: allowsRestructuring) {
            return .negation
        }
        if !allowsRestructuring, let violation = formViolation(original: written, candidate: candidate) {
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

    private static func lengthMatches(original: String, candidate: String) -> Bool {
        let candidateWords = words(in: candidate)
        let originalWords = words(in: original)
        let candidateIdk = candidateWords.count { $0 == "idk" }
        let originalIdk = originalWords.count { $0 == "idk" }
        let candidateExpansions = countIdkExpansions(in: candidateWords)
        let originalExpansions = countIdkExpansions(in: originalWords)
        let expandedIdk = min(max(0, originalIdk - candidateIdk), max(0, candidateExpansions - originalExpansions))
        let candidateCount = Double(candidateWords.count)
        let originalCount = Double(max(originalWords.count + 2 * expandedIdk, 1))
        let baseRatio = candidateCount / originalCount
        if baseRatio >= minimumLengthRatio && baseRatio <= maximumLengthRatio { return true }
        let normalized = original.precomposedStringWithCanonicalMapping
        guard let cue = selfCorrectionCueRanges(in: normalized).last else { return false }
        let discardedStart = DictationCleanCommands.startOfPrecedingClause(before: cue.lowerBound, in: normalized)
        let surviving = String(normalized[..<discardedStart]) + " " + String(normalized[cue.upperBound...])
        let survivingWords = words(in: surviving)
        let survivingIdk = survivingWords.count { $0 == "idk" }
        let survivingExpansions = countIdkExpansions(in: survivingWords)
        let survivingExpandedIdk = min(
            max(0, survivingIdk - candidateIdk), max(0, candidateExpansions - survivingExpansions))
        let survivingCount = Double(max(survivingWords.count + 2 * survivingExpandedIdk, 1))
        let lowerBound = min(originalCount, survivingCount) * minimumLengthRatio
        let upperBound = max(originalCount, survivingCount) * maximumLengthRatio
        return candidateCount >= lowerBound && candidateCount <= upperBound
    }

    private static func countIdkExpansions(in tokens: [String]) -> Int {
        var count = 0
        var idx = 0
        while idx < tokens.count {
            if tokens[idx] == "i" {
                if idx + 2 < tokens.count && tokens[idx + 1] == "don't" && tokens[idx + 2] == "know" {
                    count += 1
                    idx += 3
                    continue
                }
                if idx + 3 < tokens.count && tokens[idx + 1] == "do"
                    && tokens[idx + 2] == "not" && tokens[idx + 3] == "know" {
                    count += 1
                    idx += 4
                    continue
                }
            }
            idx += 1
        }
        return count
    }

    private static func isSubsequence(_ superset: [String], sub: [String]) -> Bool {
        var remaining = sub[...]
        for item in superset where item == remaining.first { remaining.removeFirst() }
        return remaining.isEmpty
    }

    static func multisetContains(_ superset: [String], sub: [String]) -> Bool {
        var counts: [String: Int] = [:]
        for item in superset { counts[item, default: 0] += 1 }
        for item in sub {
            guard let remaining = counts[item], remaining > 0 else { return false }
            counts[item] = remaining - 1
        }
        return true
    }

    static func selfCorrectionCueRanges(in text: String) -> [Range<String.Index>] {
        guard let regex = try? NSRegularExpression(pattern: selfCorrectionCuePattern, options: [.caseInsensitive])
        else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range(at: 1), in: text) }
    }

    static func strippingSelfCorrectionCues(from text: String) -> String {
        var cleaned = text
        for cue in selfCorrectionCueRanges(in: text).reversed() { cleaned.replaceSubrange(cue, with: " ") }
        return cleaned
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

    private static func formViolation(original: String, candidate: String) -> Violation? {
        guard lengthMatches(original: original, candidate: candidate) else { return .length }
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

    public static func words(in text: String) -> [String] {
        text.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .split { !($0.isLetter || $0.isNumber || $0 == "'") }
            .map(String.init)
    }

    static func containsWord(_ term: String, in text: String, caseSensitive: Bool) -> Bool {
        wordMatchCount(term, in: text, caseSensitive: caseSensitive) > 0
    }

    static func wordMatchCount(_ term: String, in text: String, caseSensitive: Bool) -> Int {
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
