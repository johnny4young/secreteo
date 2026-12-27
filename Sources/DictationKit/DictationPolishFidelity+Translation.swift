import Foundation

extension DictationPolishFidelity {
    private struct TranslationIdiom {
        let targetDigits: String
        let consumedDigit: String?
        let consumedWordRun: [String]?
        let isDateOrdinal: Bool
    }

    private struct HourToken {
        let hour: Int
        let digit: String?
        let wordRun: [String]?
    }

    private struct WordValues {
        var required: [Int] = []
        var optional: [Int] = []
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
        "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety",
        "decimo", "decima", "vigesimo", "vigesima", "trigesimo", "trigesima"
    ]
    private static let englishTens: Set<String> = [
        "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"
    ]
    private static let englishSimpleOrdinals: Set<String> = [
        "first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth"
    ]
    private static let monthNames: Set<String> = [
        "january", "february", "march", "april", "may", "june",
        "july", "august", "september", "october", "november", "december",
        "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec",
        "enero", "febrero", "marzo", "abril", "mayo", "junio",
        "julio", "agosto", "septiembre", "setiembre", "octubre", "noviembre", "diciembre",
        "ene", "abr", "ago", "dic"
    ]
    private static let wordUnits: [String: Int] = [
        "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7,
        "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14,
        "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19,
        "cero": 0, "uno": 1, "dos": 2, "tres": 3, "cuatro": 4, "cinco": 5, "seis": 6, "siete": 7,
        "ocho": 8, "nueve": 9, "diez": 10, "once": 11, "doce": 12, "trece": 13, "catorce": 14,
        "quince": 15, "dieciseis": 16, "diecisiete": 17, "dieciocho": 18, "diecinueve": 19,
        "veinte": 20, "veintiuno": 21, "veintidos": 22, "veintitres": 23, "veinticuatro": 24,
        "veinticinco": 25, "veintiseis": 26, "veintisiete": 27, "veintiocho": 28, "veintinueve": 29
    ]
    private static let wordTens: [String: Int] = [
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60,
        "seventy": 70, "eighty": 80, "ninety": 90,
        "treinta": 30, "cuarenta": 40, "cincuenta": 50, "sesenta": 60,
        "setenta": 70, "ochenta": 80, "noventa": 90
    ]
    private static let wordHundreds: [String: Int] = [
        "cien": 100, "ciento": 100, "doscientos": 200, "trescientos": 300, "cuatrocientos": 400,
        "quinientos": 500, "seiscientos": 600, "setecientos": 700, "ochocientos": 800, "novecientos": 900
    ]
    private static let rangeConnectors: Set<String> = ["or", "o", "u", "to", "a"]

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
        var beforeIdioms = idioms(in: original)
        var afterIdioms = idioms(in: candidate)
        pairDateOrdinalIdioms(&beforeIdioms, &afterIdioms)
        consumeIdioms(beforeIdioms, removingFrom: &before, matchingIn: &after)
        consumeIdioms(afterIdioms, removingFrom: &after, matchingIn: &before)

        var beforeDigits = before.filter { $0.digits != nil }
        var beforeWords = before.filter { $0.digits == nil }
        var afterDigits = after.filter { $0.digits != nil }
        var afterWords = after.filter { $0.digits == nil }

        pairDigitAmounts(&beforeDigits, &afterDigits)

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

        return remainingWordAmountsMatch(beforeWords, afterWords)
    }

    private static func pairDigitAmounts(_ beforeDigits: inout [Amount], _ afterDigits: inout [Amount]) {
        var remaining: [Amount] = []
        for amount in beforeDigits {
            if let matchIndex = afterDigits.firstIndex(where: { digitAmountsMatch(amount, $0) }) {
                afterDigits.remove(at: matchIndex)
            } else {
                remaining.append(amount)
            }
        }
        beforeDigits = remaining
    }

    private static func remainingWordAmountsMatch(_ beforeWords: [Amount], _ afterWords: [Amount]) -> Bool {
        guard let before = extractWordValues(from: beforeWords),
              let after = extractWordValues(from: afterWords) else { return false }
        var beforeReq = before.required
        var afterReq = after.required
        var unmatchedBeforeReq: [Int] = []
        for value in beforeReq {
            if let index = afterReq.firstIndex(of: value) {
                afterReq.remove(at: index)
            } else {
                unmatchedBeforeReq.append(value)
            }
        }
        beforeReq = unmatchedBeforeReq

        var afterOpt = after.optional
        for value in beforeReq {
            guard let index = afterOpt.firstIndex(of: value) else { return false }
            afterOpt.remove(at: index)
        }
        var beforeOpt = before.optional
        for value in afterReq {
            guard let index = beforeOpt.firstIndex(of: value) else { return false }
            beforeOpt.remove(at: index)
        }
        return true
    }

    /// Ambiguous prose words ("one", "uno", "ten", "once") and contiguous translation idioms
    /// ("mil gracias", "twenty-first") stay optional so they can pair with an explicit translation
    /// while remaining harmless when unpaired.
    private static func extractWordValues(from amounts: [Amount]) -> WordValues? {
        var values = WordValues()
        for amount in amounts {
            if amount.hasLeadingSpanishRangeOne { values.required.append(1) }
            let subruns = amount.run.split(whereSeparator: { rangeConnectors.contains($0) }).map(Array.init)
            guard !subruns.isEmpty else { return nil }
            let amountIsOptional = !amount.hasLeadingSpanishRangeOne
                && (amount.isProse || isTranslationOptionalIdiom(amount))
            for run in subruns {
                guard let value = wordRunValue(run) else { return nil }
                if amountIsOptional {
                    values.optional.append(value)
                } else {
                    values.required.append(value)
                }
            }
        }
        return values
    }

    private static func isTranslationOptionalIdiom(_ amount: Amount) -> Bool {
        guard amount.nextContinues, amount.neighbors.count >= 2, let next = amount.neighbors[1] else { return false }
        if amount.run == ["mil"], next == "gracias" { return true }
        return amount.run.count == 1
            && englishTens.contains(amount.run[0])
            && englishSimpleOrdinals.contains(next)
    }

    private static func wordRunValue(_ run: [String]) -> Int? {
        var total = 0
        var current = 0
        var index = 0
        while index < run.count {
            let word = run[index]
            if word == "and" || word == "y" {
                index += 1
                continue
            }
            if let value = wordUnits[word] ?? wordTens[word] ?? wordHundreds[word] {
                let (next, overflow) = current.addingReportingOverflow(value)
                if overflow { return nil }
                current = next
            } else if word == "hundred" {
                let (next, overflow) = (current == 0 ? 1 : current).multipliedReportingOverflow(by: 100)
                if overflow { return nil }
                current = next
            } else if let scale = scaleMultiplier(in: run, at: &index) {
                let (scaled, mulOverflow) = (current == 0 ? 1 : current).multipliedReportingOverflow(by: scale)
                if mulOverflow { return nil }
                let (nextTotal, addOverflow) = total.addingReportingOverflow(scaled)
                if addOverflow { return nil }
                total = nextTotal
                current = 0
            } else {
                return nil
            }
            index += 1
        }
        let (result, overflow) = total.addingReportingOverflow(current)
        return overflow ? nil : result
    }

    private static func scaleMultiplier(in run: [String], at index: inout Int) -> Int? {
        switch run[index] {
        case "mil":
            if index + 1 < run.count, run[index + 1] == "millon" {
                index += 1
                return 1_000_000_000
            }
            return 1_000
        case "thousand": return 1_000
        case "million", "millon": return 1_000_000
        case "billion": return 1_000_000_000
        default: return nil
        }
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

    /// Pairs matching date-ordinal idioms across both sides first so they cannot also consume digits.
    private static func pairDateOrdinalIdioms(
        _ before: inout [TranslationIdiom], _ after: inout [TranslationIdiom]
    ) {
        var remainingBefore: [TranslationIdiom] = []
        for idiom in before {
            if idiom.isDateOrdinal,
               let matchIndex = after.firstIndex(where: { $0.isDateOrdinal && $0.targetDigits == idiom.targetDigits }) {
                after.remove(at: matchIndex)
            } else {
                remainingBefore.append(idiom)
            }
        }
        before = remainingBefore
    }

    private static func consumeIdioms(
        _ idioms: [TranslationIdiom], removingFrom source: inout [Amount], matchingIn target: inout [Amount]
    ) {
        for idiom in idioms {
            guard let targetIndex = target.firstIndex(where: {
                $0.digits == idiom.targetDigits && $0.run.isEmpty && $0.isExact
            }) else { continue }
            target.remove(at: targetIndex)
            if let digit = idiom.consumedDigit,
               let sourceIndex = source.firstIndex(where: {
                   $0.digits == digit && $0.run.isEmpty && $0.isExact
               }) {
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
            } else if isDateFirstOrdinal(in: tokens, at: index) {
                results.append(TranslationIdiom(
                    targetDigits: "1", consumedDigit: nil, consumedWordRun: nil, isDateOrdinal: true))
            }
        }
        return results
    }

    private static func isDateFirstOrdinal(in tokens: [String], at index: Int) -> Bool {
        guard ["first", "primero", "primera"].contains(tokens[index]) else { return false }
        if index > 0, ordinalCompoundPrefixes.contains(tokens[index - 1]) { return false }
        if index > 0, monthNames.contains(tokens[index - 1]) { return true }
        if index + 1 < tokens.count, monthNames.contains(tokens[index + 1]) { return true }
        if index + 2 < tokens.count, ["of", "de"].contains(tokens[index + 1]),
           monthNames.contains(tokens[index + 2]) { return true }
        return false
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
            consumedWordRun: hour.wordRun,
            isDateOrdinal: false)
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
