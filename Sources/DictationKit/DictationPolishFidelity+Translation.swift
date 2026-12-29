import Foundation

extension DictationPolishFidelity {
    /// The guard for a translation between English and Spanish: numbers, identifiers and protected
    /// terms must survive, while the language, the negation words and the phrasing may change.
    public static func translationViolation(
        original: String, candidate: String, protectedTerms: [String] = []
    ) -> Violation? {
        let candidate = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else { return .empty }
        if !translationNumbersMatch(original: original, candidate: candidate) { return .numbers }
        return identifierViolation(original: original, candidate: candidate, protectedTerms: protectedTerms)
    }

    /// Links, mentions, paths and the user's own spellings survive any rewrite or translation.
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

    /// Replacements that look like proper names, acronyms or versioned identifiers rather than prose.
    public static func nameLikeReplacements(_ replacements: [DictationReplacement]) -> [String] {
        replacements
            .map { $0.replacement.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { term in
                term.split(whereSeparator: \.isWhitespace).count <= 2
                    && (term.contains(where: \.isNumber) || term.dropFirst().contains(where: \.isUppercase))
            }
    }

    /// One amount by value, so "dos mil" and "two thousand" are the same.
    private struct Quantity {
        let value: String
        let isDigits: Bool
        /// Digits and words replace each other only when both state the whole amount.
        var isExact = true
        /// "one", "uno", "ten" and "once" may not be numbers, so they need no counterpart.
        var isOptional = false
        var mayBeDecimal = false

        func isTranslated(as other: Self) -> Bool {
            value == other.value
                && (isDigits == other.isDigits || (isExact && other.isExact && !mayBeDecimal))
        }
    }

    /// Word for word first, then with idioms read for what they mean.
    private static func translationNumbersMatch(original: String, candidate: String) -> Bool {
        let before = foldedForTranslation(original)
        let after = foldedForTranslation(candidate)
        return quantitiesMatch(before, after) || quantitiesMatch(readingIdioms(in: before), readingIdioms(in: after))
    }

    private static func quantitiesMatch(_ original: String, _ candidate: String) -> Bool {
        var before = quantities(in: original)
        var after = quantities(in: candidate)
        // The surest pairs first, so an ambiguous word never takes the counterpart of a real amount.
        let pairings: [(Quantity, Quantity) -> Bool] = [
            { $0.isDigits && $1.isDigits },
            { $0.isDigits != $1.isDigits },
            { !$0.isOptional && !$1.isOptional },
            { _, _ in true }
        ]
        for mayPair in pairings {
            before.removeAll { amount in
                guard let index = after.firstIndex(where: { mayPair(amount, $0) && amount.isTranslated(as: $0) })
                else { return false }
                after.remove(at: index)
                return true
            }
        }
        return (before + after).allSatisfy(\.isOptional)
    }

    private static func quantities(in text: String) -> [Quantity] {
        amounts(in: text).flatMap { amount -> [Quantity] in
            if let digits = amount.digits {
                let value = amount.value ?? "\(digits) x \(NumberWords.value(of: amount.run))"
                return [Quantity(
                    value: value, isDigits: true, isExact: amount.isExact, mayBeDecimal: amount.mayBeDecimal)]
            }
            return amount.run.split { ["or", "o", "u", "to", "a"].contains($0) }.map { run in
                Quantity(
                    value: "\(NumberWords.value(of: Array(run)))", isDigits: false,
                    isExact: amount.isExact && NumberWords.isSpelledOut(Array(run)), isOptional: amount.isProse)
            }
        }
    }

    /// Folded text where the article of "una o dos horas" counts as a number, as "one or two hours" does.
    private static func foldedForTranslation(_ text: String) -> String {
        NumberWords.folded(text.precomposedStringWithCanonicalMapping[...])
            .replacing(/\buna?( (?:o|u|a) )(\p{L}+)/) { match in
                let isRange = NumberWords.language(of: String(match.2)) == NumberWords.language(of: "uno")
                    && !["un", "una"].contains(match.2)
                return isRange ? "uno\(match.1)\(match.2)" : String(match.0)
            }
    }

    /// "Tres y media" is 3:30, "primero de mayo" is May 1, and "mil gracias" or "twenty-first" hold no amount.
    private static func readingIdioms(in text: String) -> String {
        let ordinal = "(?:first|primer[oa]?)"
        return text
            .replacing(/\bmil gracias\b/, with: "")
            .replacing(
                /\b\p{L}+(?:ty|im[oa])[ \-](?:first|second|third|(?:four|fif|six|seven|eigh|nin)th|primer[oa]?)\b/,
                with: "")
            .replacingOccurrences(
                of: #"\b\#(ordinal) (?=(?:(?:of|de) )?(?:\#(months))\b)"#, with: "1 ", options: .regularExpression)
            .replacingOccurrences(
                of: #"\b(\#(months)) \#(ordinal)\b"#, with: "$1 1", options: .regularExpression)
            .replacing(/\b(\d{1,2}):(\d{2})\b/) { clock($0.1, minutes: Int($0.2) ?? 0) ?? String($0.0) }
            .replacing(/\b(half past|quarter past|quarter to|cuarto para las?) (\w+)/) {
                clock($0.2, minutes: ["half past": 30, "quarter past": 15][$0.1] ?? -15) ?? String($0.0)
            }
            .replacing(/\b(\w+) (y media|y cuarto|menos cuarto)\b/) {
                clock($0.1, minutes: ["y media": 30, "y cuarto": 15][$0.2] ?? -15) ?? String($0.0)
            }
    }

    /// Seconds keep a time apart from a decimal: "$3.30" is not half past three.
    private static func clock(_ hour: Substring, minutes: Int) -> String? {
        guard let hour = Int(hour) ?? NumberWords.values[NumberWords.canonical(String(hour))], hour < 24
        else { return nil }
        guard minutes < 0 else { return "\(hour):\(minutes):00" }
        return "\(hour == 1 ? 12 : hour - 1):\(60 + minutes):00"
    }

    private static let months = ["en_US", "es_MX"].flatMap { identifier in
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: identifier)
        return formatter.monthSymbols + formatter.shortMonthSymbols
    }
    .map { NumberWords.folded($0[...]).filter(\.isLetter) }
    .joined(separator: "|")
}
