import Foundation

extension DictationPolishFidelity {
    private struct TranslationIdiom {
        let targetDigits: String
        let consumedDigit: String?
        let consumedWordRun: [String]?
    }

    private struct HourToken {
        let hour: Int
        let digit: String?
        let wordRun: [String]?
    }

    private static let englishHours: [String: Int] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6,
        "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12
    ]
    private static let spanishHours: [String: Int] = [
        "una": 1, "uno": 1, "dos": 2, "tres": 3, "cuatro": 4, "cinco": 5, "seis": 6,
        "siete": 7, "ocho": 8, "nueve": 9, "diez": 10, "once": 11, "doce": 12
    ]
    private static let ordinalCompoundPrefixes: Set<String> = [
        "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"
    ]

    /// Cross-language fidelity check for Rewrite Selection translations: preserves digits,
    /// scaled amounts, identifiers and protected terms while allowing language, negation
    /// and phrasing to change across English and Spanish.
    public static func translationViolation(
        original: String, candidate: String, protectedTerms: [String] = []
    ) -> Violation? {
        let candidate = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else { return .empty }
        if !translationNumbersMatch(original: original, candidate: candidate) { return .numbers }
        if identifiers(in: original) != identifiers(in: candidate) { return .identifiers }
        let proseOriginal = strippingIdentifiers(from: original)
        let proseCandidate = strippingIdentifiers(from: candidate)
        for term in protectedTerms where containsWord(term, in: proseOriginal, caseSensitive: true) {
            if !containsWord(term, in: proseCandidate, caseSensitive: true) { return .protectedTerm }
        }
        return nil
    }

    /// Replacements that look like proper names, acronyms or versioned identifiers rather than prose.
    public static func nameLikeReplacements(_ replacements: [DictationReplacement]) -> [String] {
        replacements
            .map { $0.replacement.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter(isNameLikeTerm)
    }

    static func isNameLikeTerm(_ term: String) -> Bool {
        guard !term.isEmpty else { return false }
        guard term.split(whereSeparator: \.isWhitespace).count <= 2 else { return false }
        return term.contains(where: \.isNumber) || term.dropFirst().contains(where: \.isUppercase)
    }

    static func translationNumbersMatch(original: String, candidate: String) -> Bool {
        var before = amounts(in: original)
        var after = amounts(in: candidate)
        consumeIdioms(from: original, removingFrom: &before, matchingIn: &after)
        consumeIdioms(from: candidate, removingFrom: &after, matchingIn: &before)

        var beforeDigits = before.filter { $0.digits != nil }
        var beforeWords = before.filter { $0.digits == nil }
        var afterDigits = after.filter { $0.digits != nil }
        var afterWords = after.filter { $0.digits == nil }

        var remainingBeforeDigits: [Amount] = []
        for amount in beforeDigits {
            if let matchIndex = afterDigits.firstIndex(where: { digitAmountsMatch(amount, $0) }) {
                afterDigits.remove(at: matchIndex)
            } else {
                remainingBeforeDigits.append(amount)
            }
        }
        beforeDigits = remainingBeforeDigits

        for amount in beforeDigits {
            guard amount.isExact, !amount.mayBeDecimal,
                  let wordIndex = afterWords.firstIndex(where: {
                      $0.isExact && amount.spellings.contains($0.run)
                  }) else { return false }
            afterWords.remove(at: wordIndex)
        }

        for amount in afterDigits {
            guard amount.isExact,
                  let wordIndex = beforeWords.firstIndex(where: {
                      $0.isExact && amount.spellings.contains($0.run)
                  }) else { return false }
            beforeWords.remove(at: wordIndex)
        }

        return true
    }

    private static func digitAmountsMatch(_ lhs: Amount, _ rhs: Amount) -> Bool {
        if let lhsValue = lhs.value, let rhsValue = rhs.value {
            return lhsValue == rhsValue
        }
        if lhs.run.isEmpty && rhs.run.isEmpty {
            return lhs.digits == rhs.digits
        }
        if lhs.value == nil && rhs.value == nil,
           lhs.digits == rhs.digits,
           let lhsScale = canonicalScale(lhs.run),
           let rhsScale = canonicalScale(rhs.run) {
            return lhsScale == rhsScale
        }
        return false
    }

    private static func canonicalScale(_ run: [String]) -> Int? {
        switch run {
        case ["hundred"], ["cien"], ["ciento"]: 100
        case ["thousand"], ["mil"]: 1_000
        case ["million"], ["millon"]: 1_000_000
        case ["billion"], ["mil", "millon"]: 1_000_000_000
        default: nil
        }
    }

    private static func consumeIdioms(
        from text: String, removingFrom source: inout [Amount], matchingIn target: inout [Amount]
    ) {
        for idiom in idioms(in: text) {
            guard let targetIndex = target.firstIndex(where: {
                $0.digits == idiom.targetDigits && $0.run.isEmpty
            }) else { continue }
            target.remove(at: targetIndex)
            if let digit = idiom.consumedDigit,
               let sourceIndex = source.firstIndex(where: { $0.digits == digit && $0.run.isEmpty }) {
                source.remove(at: sourceIndex)
            } else if let wordRun = idiom.consumedWordRun,
                      let sourceIndex = source.firstIndex(where: { $0.digits == nil && $0.run == wordRun }) {
                source.remove(at: sourceIndex)
            }
        }
    }

    private static func idioms(in text: String) -> [TranslationIdiom] {
        let tokens = text.precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split { !($0.isLetter || $0.isNumber) }
            .map(String.init)
        var results: [TranslationIdiom] = []
        for index in tokens.indices {
            if let clock = clockIdiom(in: tokens, at: index) {
                results.append(clock)
            } else if ["first", "primero", "primera"].contains(tokens[index]),
                      index == 0 || !ordinalCompoundPrefixes.contains(tokens[index - 1]) {
                results.append(TranslationIdiom(targetDigits: "1", consumedDigit: nil, consumedWordRun: nil))
            }
        }
        return results
    }

    private static func clockIdiom(in tokens: [String], at index: Int) -> TranslationIdiom? {
        if index + 2 < tokens.count {
            if tokens[index] == "half", tokens[index + 1] == "past", let hour = hourToken(tokens[index + 2]) {
                return idiom(hour: hour, minutes: "30", offset: 0)
            }
            if tokens[index] == "quarter", tokens[index + 1] == "past", let hour = hourToken(tokens[index + 2]) {
                return idiom(hour: hour, minutes: "15", offset: 0)
            }
            if tokens[index] == "quarter", tokens[index + 1] == "to", let hour = hourToken(tokens[index + 2]) {
                return idiom(hour: hour, minutes: "45", offset: -1)
            }
            if let hour = hourToken(tokens[index]), tokens[index + 1] == "y", tokens[index + 2] == "media" {
                return idiom(hour: hour, minutes: "30", offset: 0)
            }
            if let hour = hourToken(tokens[index]), tokens[index + 1] == "y", tokens[index + 2] == "cuarto" {
                return idiom(hour: hour, minutes: "15", offset: 0)
            }
            if let hour = hourToken(tokens[index]), tokens[index + 1] == "menos", tokens[index + 2] == "cuarto" {
                return idiom(hour: hour, minutes: "45", offset: -1)
            }
        }
        if index + 3 < tokens.count, tokens[index] == "cuarto", tokens[index + 1] == "para",
           ["la", "las"].contains(tokens[index + 2]), let hour = hourToken(tokens[index + 3]) {
            return idiom(hour: hour, minutes: "45", offset: -1)
        }
        return nil
    }

    private static func idiom(hour: HourToken, minutes: String, offset: Int) -> TranslationIdiom {
        let resolvedHour = offset == -1 ? (hour.hour == 1 ? 12 : hour.hour - 1) : hour.hour
        return TranslationIdiom(
            targetDigits: "\(resolvedHour).\(minutes)",
            consumedDigit: hour.digit,
            consumedWordRun: hour.wordRun)
    }

    private static func hourToken(_ word: String) -> HourToken? {
        if let value = Int(word), (1...12).contains(value) {
            return HourToken(hour: value, digit: "\(value)", wordRun: nil)
        }
        if let value = englishHours[word] {
            return HourToken(hour: value, digit: nil, wordRun: [word])
        }
        if let value = spanishHours[word] {
            let canonical = word == "una" ? "uno" : word
            return HourToken(hour: value, digit: nil, wordRun: [canonical])
        }
        return nil
    }
}
