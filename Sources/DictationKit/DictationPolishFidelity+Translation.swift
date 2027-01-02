import Foundation

extension DictationPolishFidelity {
    /// A partial guard for a translation between English and Spanish: amounts, times and month days, minus signs,
    /// percent, common currencies, links with a scheme, mentions, absolute paths, protected terms, and a negation
    /// found on one side only. The user still has to read the preview.
    public static func translationViolation(
        original: String, candidate: String, source: String, protectedTerms: [String] = []
    ) -> Violation? {
        let candidate = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else { return .empty }
        let isSpanish = source == "es"
        let before = quantities(in: original, isSpanish: isSpanish, isOriginal: true)
        let after = quantities(in: candidate, isSpanish: !isSpanish)
        if !quantitiesMatch(before, after) || symbols(in: original) != symbols(in: candidate) { return .numbers }
        if paths(in: original) != paths(in: candidate) { return .identifiers }
        if let violation = identifierViolation(
            original: original, candidate: candidate, protectedTerms: protectedTerms) {
            return violation
        }
        return isNegated(original) == isNegated(candidate) ? nil : .negation
    }

    /// Links, mentions and the user's own spellings survive any rewrite or translation.
    static func identifierViolation(
        original: String, candidate: String, protectedTerms: [String]
    ) -> Violation? {
        if identifiers(in: original) != identifiers(in: candidate) { return .identifiers }
        let proseOriginal = strippingIdentifiers(from: original)
        let proseCandidate = strippingIdentifiers(from: candidate)
        let isLost = protectedTerms.contains {
            containsWord($0, in: proseOriginal, caseSensitive: true)
                && !containsWord($0, in: proseCandidate, caseSensitive: true)
        }
        return isLost ? .protectedTerm : nil
    }

    /// Replacements that look like names rather than prose: "Notion", "SwiftUI", "HTTP2", "Apple Intelligence".
    public static func nameLikeReplacements(_ replacements: [DictationReplacement]) -> [String] {
        replacements
            .map { $0.replacement.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { term in
                let words = term.split(whereSeparator: \.isWhitespace).count
                return words <= 2
                    && (term.contains(where: \.isNumber) || term.dropFirst().contains(where: \.isUppercase)
                        || (words == 1 && term.first?.isUppercase == true))
            }
    }

    /// Whether anything is negated, not how often: the two languages count negations differently.
    private static func isNegated(_ text: String) -> Bool {
        let prose = spellingOutNegations(in: strippingIdentifiers(from: text)).replacingOccurrences(
            of: #"\b(?:sin embargo|no obstante|de nada)\b"#, with: " ", options: [.regularExpression, .caseInsensitive])
        return !negationMarkers(in: prose).isEmpty
    }

    /// Paths that cannot be prose: "~/notes" and "/etc/hosts", but not "and/or".
    private static func paths(in text: String) -> [String] {
        let name = #"/[\p{L}\p{N}_.-]*[\p{L}\p{N}_-]"#
        return matches(
            of: #"(?<![\p{L}\p{N}_/:.~-])(?:(?:~|\.\.?)(?:\#(name))+|(?:\#(name)){2,})"#, in: text).sorted()
    }

    /// Every minus sign, and whether the text has a percentage and each currency, as symbols or words.
    private static func symbols(in text: String) -> [Int] {
        let text = NumberWords.folded(text[...])
        let numbers = NumberWords.values.keys.joined(separator: "|")
        let minus = #"(?<![\p{L}\p{N}])[-\x{2212}\x{2013}][$€£]?\d"#
            + #"|\b(?:minus|(?<!al )(?<!lo )(?<!o )menos) (?:\d|(?:\#(numbers))\b)"#
        let kinds = [
            #"%|\bper ?cent\b|\bpor ciento\b"#, #"\$|\b(?:dollars?|bucks?|dolar(?:es)?)\b"#, #"\bpesos\b"#,
            #"€|\beuros?\b"#, #"£|\b(?:pounds?|libras?)\b"#
        ]
        return [matches(of: minus, in: text).count] + kinds.map { matches(of: $0, in: text).isEmpty ? 0 : 1 }
    }
}
