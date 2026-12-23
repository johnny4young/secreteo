import Foundation

extension DictationPolishFidelity {
    /// Extracts normalized numeric tokens (digits and EN/ES cardinal words) in document order.
    static func numbers(in text: String) -> [String] {
        let normalized = text.precomposedStringWithCanonicalMapping
        return NumericParser.extract(from: normalized)
    }
}

private enum NumericVocabulary {
    static let englishUnits: [String: Int64] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
        "six": 6, "seven": 7, "eight": 8, "nine": 9
    ]
    static let englishTeens: [String: Int64] = [
        "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14,
        "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19
    ]
    static let englishTens: [String: Int64] = [
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50,
        "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90
    ]
    static let englishLargeScales: [String: Int64] = [
        "thousand": 1_000, "million": 1_000_000, "billion": 1_000_000_000
    ]
    static let englishOrdinalUnits: Set<String> = [
        "first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth"
    ]

    static let spanishUnits: [String: Int64] = [
        "uno": 1, "dos": 2, "tres": 3, "cuatro": 4, "cinco": 5,
        "seis": 6, "siete": 7, "ocho": 8, "nueve": 9
    ]
    static let spanishTeensAndTwenties: [String: Int64] = [
        "diez": 10, "once": 11, "doce": 12, "trece": 13, "catorce": 14, "quince": 15,
        "diecis\u{E9}is": 16, "dieciseis": 16, "diecisiete": 17, "dieciocho": 18, "diecinueve": 19,
        "veinte": 20, "veintiuno": 21, "veinti\u{FA}n": 21, "veintiun": 21, "veintiuna": 21,
        "veintid\u{F3}s": 22, "veintidos": 22, "veintitr\u{E9}s": 23, "veintitres": 23,
        "veinticuatro": 24, "veinticinco": 25, "veintis\u{E9}is": 26, "veintiseis": 26,
        "veintisiete": 27, "veintiocho": 28, "veintinueve": 29
    ]
    static let spanishTens: [String: Int64] = [
        "treinta": 30, "cuarenta": 40, "cincuenta": 50, "sesenta": 60,
        "setenta": 70, "ochenta": 80, "noventa": 90
    ]
    static let spanishHundreds: [String: Int64] = [
        "cien": 100, "ciento": 100,
        "doscientos": 200, "doscientas": 200, "trescientos": 300, "trescientas": 300,
        "cuatrocientos": 400, "cuatrocientas": 400, "quinientos": 500, "quinientas": 500,
        "seiscientos": 600, "seiscientas": 600, "setecientos": 700, "setecientas": 700,
        "ochocientos": 800, "ochocientas": 800, "novecientos": 900, "novecientas": 900
    ]
    static let spanishLargeScales: [String: Int64] = [
        "mil": 1_000, "mill\u{F3}n": 1_000_000, "millon": 1_000_000, "millones": 1_000_000
    ]

    static let spanishOncePredecessors: Set<String> = [
        "las", "son", "unos", "unas", "entre", "hasta", "con", "hay", "de", "los"
    ]
    static let spanishOnceUnits: Set<String> = [
        "pesos", "horas", "minutos", "d\u{ED}as", "dias", "veces", "meses", "a\u{F1}os", "anos"
    ]
    static let spanishTenFollowers: Set<String> = [
        "en", "cuidado", "paciencia", "presente", "fe", "calma", "suerte", "miedo", "claro", "cuenta"
    ]
    static let pronominalOnePredecessors: Set<String> = [
        "this", "that", "which", "each", "every", "another", "other", "any", "some", "no",
        "the", "a", "an", "cada", "el", "ni", "cualquier"
    ]
}

private enum NumericParser {
    struct ScanToken {
        let raw: String
        let lower: String
        let isDigit: Bool
        let range: Range<String.Index>
    }

    private enum PhraseLanguage { case english, spanish }
    private enum GroupState { case empty, zero, unitOrTeen, ten, hundred, exactHundred }

    private struct PhraseState {
        let language: PhraseLanguage
        var total: Int64 = 0
        var current: Int64 = 0
        var minLargeScale: Int64 = .max
        var groupState: GroupState = .empty
        var tokenCount: Int = 0
        var isStandaloneOne: Bool = false

        var finalValue: String? {
            let (sum, overflow) = total.addingReportingOverflow(current)
            return overflow ? nil : String(sum)
        }
    }

    // Digit runs keep no letter-boundary exclusion so affixed numbers (v1.2, 3pm, 21st) still match.
    private static let tokenPattern =
        #"\d(?:[\d.,:/]*\d)?|(?<![\p{L}\p{N}])[\p{L}]+(?:['\x{2019}][\p{L}]+)*(?![\p{L}\p{N}])"#

    static func extract(from text: String) -> [String] {
        let tokens = tokenize(text)
        var results: [String] = []
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            if token.isDigit {
                let (value, nextIndex) = consumeDigit(at: index, in: tokens, text: text)
                results.append(value)
                index = nextIndex
            } else {
                let (value, nextIndex) = consumeWordPhrase(at: index, in: tokens, text: text)
                if let value { results.append(value) }
                index = nextIndex
            }
        }
        return results
    }

    private static func tokenize(_ text: String) -> [ScanToken] {
        guard let regex = try? NSRegularExpression(pattern: tokenPattern) else { return [] }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        return matches.compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            let raw = String(text[range])
            let isDigit = raw.first?.isNumber == true
            let lower = isDigit ? raw : raw.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            return ScanToken(raw: raw, lower: lower, isDigit: isDigit, range: range)
        }
    }

    static func normalizeDigitToken(_ token: String) -> String {
        if token.contains(":") || token.contains("/") { return token }
        let dotCount = token.reduce(0) { $0 + ($1 == "." ? 1 : 0) }
        let commaCount = token.reduce(0) { $0 + ($1 == "," ? 1 : 0) }
        if dotCount == 0 && commaCount == 0 { return token }
        if dotCount > 0 && commaCount > 0 {
            return normalizeMixedSeparators(token, dotCount: dotCount, commaCount: commaCount)
        }
        let separator: Character = dotCount > 0 ? "." : ","
        let parts = token.split(separator: separator, omittingEmptySubsequences: false)
        if isValidThousandsGrouping(parts) { return parts.joined() }
        if parts.count == 2 { return "\(parts[0]).\(parts[1])" }
        return token
    }

    private static func normalizeMixedSeparators(_ token: String, dotCount: Int, commaCount: Int) -> String {
        guard let decimalSep = token.last(where: { $0 == "." || $0 == "," }) else { return token }
        let decimalCount = decimalSep == "." ? dotCount : commaCount
        guard decimalCount == 1 else { return token }
        let groupSep: Character = decimalSep == "." ? "," : "."
        let split = token.split(separator: decimalSep, omittingEmptySubsequences: false)
        guard split.count == 2 else { return token }
        let groupParts = split[0].split(separator: groupSep, omittingEmptySubsequences: false)
        guard isValidThousandsGrouping(groupParts) else { return token }
        return "\(groupParts.joined()).\(split[1])"
    }

    private static func isValidThousandsGrouping(_ parts: [Substring]) -> Bool {
        guard parts.count >= 2, let first = parts.first,
              (1...3).contains(first.count),
              let leading = first.first, leading >= "1" && leading <= "9",
              first.allSatisfy(\.isNumber) else { return false }
        return parts.dropFirst().allSatisfy { $0.count == 3 && $0.allSatisfy(\.isNumber) }
    }

    private static func consumeDigit(at index: Int, in tokens: [ScanToken], text: String) -> (String, Int) {
        let normalized = normalizeDigitToken(tokens[index].raw)
        if index + 1 < tokens.count,
           !tokens[index + 1].isDigit,
           isWhitespaceGap(between: index, and: index + 1, in: tokens, text: text),
           let scale = digitScaleValue(for: tokens[index + 1].lower),
           let scaled = multiplyDecimalToken(normalized, by: scale) {
            return (scaled, index + 2)
        }
        return (normalized, index + 1)
    }

    private static func digitScaleValue(for word: String) -> Int64? {
        if word == "hundred" { return 100 }
        return NumericVocabulary.englishLargeScales[word] ?? NumericVocabulary.spanishLargeScales[word]
    }

    private static func multiplyDecimalToken(_ normalizedDigit: String, by scale: Int64) -> String? {
        guard !normalizedDigit.contains(":"), !normalizedDigit.contains("/"),
              normalizedDigit.reduce(0, { $0 + ($1 == "." ? 1 : 0) }) <= 1,
              let base = Decimal(string: normalizedDigit, locale: Locale(identifier: "en_US_POSIX")),
              base >= 0 else { return nil }
        var lhs = base
        var rhs = Decimal(scale)
        var product = Decimal()
        guard NSDecimalMultiply(&product, &lhs, &rhs, .plain) == .noError else { return nil }
        var rounded = Decimal()
        NSDecimalRound(&rounded, &product, 0, .plain)
        guard product == rounded, rounded <= Decimal(Int64.max) else { return nil }
        NSDecimalCompact(&rounded)
        guard let exact = Int64(rounded.description) else { return nil }
        return String(exact)
    }

    private static func consumeWordPhrase(at start: Int, in tokens: [ScanToken], text: String) -> (String?, Int) {
        if isEnglishOrdinalPair(at: start, in: tokens, text: text) {
            return (nil, start + 2)
        }
        guard var (state, cursor) = startPhrase(at: start, in: tokens, text: text) else {
            return (nil, start + 1)
        }
        while cursor < tokens.count {
            let next: Int? = state.language == .english
                ? stepEnglish(&state, at: cursor, in: tokens, text: text)
                : stepSpanish(&state, at: cursor, in: tokens, text: text)
            guard let advanced = next else { break }
            cursor = advanced
        }
        if state.isStandaloneOne && state.tokenCount == 1,
           isExcludedStandaloneOne(at: start, in: tokens, text: text) {
            return (nil, cursor)
        }
        return (state.finalValue, cursor)
    }

    private static func startPhrase(at index: Int, in tokens: [ScanToken], text: String) -> (PhraseState, Int)? {
        if let english = startEnglishPhrase(at: index, in: tokens, text: text) { return english }
        return startSpanishPhrase(at: index, in: tokens, text: text)
    }

    private static func startEnglishPhrase(at index: Int, in tokens: [ScanToken], text: String) -> (PhraseState, Int)? {
        let word = tokens[index].lower
        if word == "a" {
            return startEnglishArticleScale(at: index, in: tokens, text: text)
        }
        if word == "zero" {
            return (PhraseState(language: .english, current: 0, groupState: .zero, tokenCount: 1), index + 1)
        }
        if let value = NumericVocabulary.englishUnits[word] {
            return (PhraseState(
                language: .english, current: value, groupState: .unitOrTeen,
                tokenCount: 1, isStandaloneOne: word == "one"), index + 1)
        }
        if let value = NumericVocabulary.englishTeens[word] {
            if word == "ten", isSpanishTenIdiom(at: index, in: tokens, text: text) { return nil }
            return (PhraseState(language: .english, current: value, groupState: .unitOrTeen, tokenCount: 1), index + 1)
        }
        if let value = NumericVocabulary.englishTens[word] {
            return (PhraseState(language: .english, current: value, groupState: .ten, tokenCount: 1), index + 1)
        }
        if word == "hundred" {
            return (PhraseState(language: .english, current: 100, groupState: .hundred, tokenCount: 1), index + 1)
        }
        if let scale = NumericVocabulary.englishLargeScales[word] {
            return (PhraseState(
                language: .english, total: scale, minLargeScale: scale, groupState: .empty, tokenCount: 1), index + 1)
        }
        return nil
    }

    private static func startEnglishArticleScale(
        at index: Int, in tokens: [ScanToken], text: String
    ) -> (PhraseState, Int)? {
        guard index + 1 < tokens.count, !tokens[index + 1].isDigit,
              isWhitespaceGap(between: index, and: index + 1, in: tokens, text: text) else { return nil }
        let next = tokens[index + 1].lower
        if next == "hundred" {
            return (PhraseState(language: .english, current: 100, groupState: .hundred, tokenCount: 2), index + 2)
        }
        if let scale = NumericVocabulary.englishLargeScales[next] {
            return (PhraseState(
                language: .english, total: scale, minLargeScale: scale, groupState: .empty, tokenCount: 2), index + 2)
        }
        return nil
    }

    private static func startSpanishPhrase(at index: Int, in tokens: [ScanToken], text: String) -> (PhraseState, Int)? {
        let word = tokens[index].lower
        if word == "un" || word == "una" {
            return startSpanishUnScale(at: index, in: tokens, text: text)
        }
        if word == "cero" {
            return (PhraseState(language: .spanish, current: 0, groupState: .zero, tokenCount: 1), index + 1)
        }
        if let value = NumericVocabulary.spanishUnits[word] {
            return (PhraseState(
                language: .spanish, current: value, groupState: .unitOrTeen,
                tokenCount: 1, isStandaloneOne: word == "uno"), index + 1)
        }
        if let value = NumericVocabulary.spanishTeensAndTwenties[word] {
            if word == "once", !hasSpanishOnceEvidence(at: index, in: tokens, text: text) { return nil }
            return (PhraseState(language: .spanish, current: value, groupState: .unitOrTeen, tokenCount: 1), index + 1)
        }
        if let value = NumericVocabulary.spanishTens[word] {
            return (PhraseState(language: .spanish, current: value, groupState: .ten, tokenCount: 1), index + 1)
        }
        if let value = NumericVocabulary.spanishHundreds[word] {
            if word == "ciento", isPrecededByWord("por", at: index, in: tokens, text: text) { return nil }
            let state: GroupState = word == "cien" ? .exactHundred : .hundred
            return (PhraseState(language: .spanish, current: value, groupState: state, tokenCount: 1), index + 1)
        }
        if word == "mil" {
            return (PhraseState(
                language: .spanish, total: 1_000, minLargeScale: 1_000, groupState: .empty, tokenCount: 1), index + 1)
        }
        return nil
    }

    private static func startSpanishUnScale(
        at index: Int, in tokens: [ScanToken], text: String
    ) -> (PhraseState, Int)? {
        guard index + 1 < tokens.count, !tokens[index + 1].isDigit,
              isWhitespaceGap(between: index, and: index + 1, in: tokens, text: text),
              let scale = NumericVocabulary.spanishLargeScales[tokens[index + 1].lower] else { return nil }
        return (PhraseState(
            language: .spanish, total: scale, minLargeScale: scale, groupState: .empty, tokenCount: 2), index + 2)
    }

    private static func stepEnglish(
        _ state: inout PhraseState, at cursor: Int, in tokens: [ScanToken], text: String
    ) -> Int? {
        guard !tokens[cursor].isDigit else { return nil }
        let word = tokens[cursor].lower
        let isSpace = isWhitespaceGap(between: cursor - 1, and: cursor, in: tokens, text: text)
        let isHyphen = isHyphenGap(between: cursor - 1, and: cursor, in: tokens, text: text)
        if state.groupState == .ten, isHyphen || isSpace, let unit = NumericVocabulary.englishUnits[word] {
            return addToCurrent(&state, unit, nextState: .unitOrTeen, nextCursor: cursor + 1)
        }
        guard isSpace else { return nil }
        if word == "and" { return stepEnglishAnd(&state, at: cursor, in: tokens, text: text) }
        if word == "hundred" { return stepEnglishHundred(&state, nextCursor: cursor + 1) }
        if let scale = NumericVocabulary.englishLargeScales[word] {
            return applyLargeScale(&state, scale: scale, allowImplicitOne: false, nextCursor: cursor + 1)
        }
        return stepEnglishAddend(&state, at: cursor, in: tokens, text: text)
    }

    private static func stepEnglishAnd(
        _ state: inout PhraseState, at cursor: Int, in tokens: [ScanToken], text: String
    ) -> Int? {
        let canBridge = state.groupState == .hundred || (state.groupState == .empty && state.total > 0)
        guard canBridge, cursor + 1 < tokens.count, !tokens[cursor + 1].isDigit,
              isWhitespaceGap(between: cursor, and: cursor + 1, in: tokens, text: text) else { return nil }
        guard let advanced = stepEnglishAddend(&state, at: cursor + 1, in: tokens, text: text) else { return nil }
        state.tokenCount += 1
        return advanced
    }

    private static func stepEnglishHundred(_ state: inout PhraseState, nextCursor: Int) -> Int? {
        guard state.groupState == .unitOrTeen, (1...19).contains(state.current) else { return nil }
        let (product, overflow) = state.current.multipliedReportingOverflow(by: 100)
        guard !overflow else { return nil }
        state.current = product
        state.groupState = .hundred
        state.tokenCount += 1
        return nextCursor
    }

    private static func stepEnglishAddend(
        _ state: inout PhraseState, at cursor: Int, in tokens: [ScanToken], text: String
    ) -> Int? {
        guard state.groupState == .hundred || (state.groupState == .empty && state.total > 0) else { return nil }
        let word = tokens[cursor].lower
        if let value = NumericVocabulary.englishUnits[word] {
            return addToCurrent(&state, value, nextState: .unitOrTeen, nextCursor: cursor + 1)
        }
        if let value = NumericVocabulary.englishTeens[word] {
            if word == "ten", isSpanishTenIdiom(at: cursor, in: tokens, text: text) { return nil }
            return addToCurrent(&state, value, nextState: .unitOrTeen, nextCursor: cursor + 1)
        }
        if let value = NumericVocabulary.englishTens[word], !isEnglishOrdinalPair(at: cursor, in: tokens, text: text) {
            return addToCurrent(&state, value, nextState: .ten, nextCursor: cursor + 1)
        }
        return nil
    }

    private static func stepSpanish(
        _ state: inout PhraseState, at cursor: Int, in tokens: [ScanToken], text: String
    ) -> Int? {
        guard !tokens[cursor].isDigit,
              isWhitespaceGap(between: cursor - 1, and: cursor, in: tokens, text: text) else { return nil }
        let word = tokens[cursor].lower
        if word == "y" { return stepSpanishConjunction(&state, at: cursor, in: tokens, text: text) }
        if word == "un" || word == "una", state.groupState == .hundred {
            return addToCurrent(&state, 1, nextState: .unitOrTeen, nextCursor: cursor + 1)
        }
        if let scale = NumericVocabulary.spanishLargeScales[word] {
            return applyLargeScale(&state, scale: scale, allowImplicitOne: word == "mil", nextCursor: cursor + 1)
        }
        return stepSpanishAddend(&state, word: word, nextCursor: cursor + 1)
    }

    private static func stepSpanishConjunction(
        _ state: inout PhraseState, at cursor: Int, in tokens: [ScanToken], text: String
    ) -> Int? {
        guard state.groupState == .ten, cursor + 1 < tokens.count, !tokens[cursor + 1].isDigit,
              isWhitespaceGap(between: cursor, and: cursor + 1, in: tokens, text: text) else { return nil }
        let nextWord = tokens[cursor + 1].lower
        let unitValue: Int64? = (nextWord == "un" || nextWord == "una") ? 1 : NumericVocabulary.spanishUnits[nextWord]
        guard let unit = unitValue else { return nil }
        state.tokenCount += 1
        return addToCurrent(&state, unit, nextState: .unitOrTeen, nextCursor: cursor + 2)
    }

    private static func stepSpanishAddend(_ state: inout PhraseState, word: String, nextCursor: Int) -> Int? {
        if let value = NumericVocabulary.spanishHundreds[word], state.groupState == .empty, state.total > 0 {
            let nextState: GroupState = word == "cien" ? .exactHundred : .hundred
            return addToCurrent(&state, value, nextState: nextState, nextCursor: nextCursor)
        }
        guard state.groupState == .hundred || (state.groupState == .empty && state.total > 0) else { return nil }
        if let value = NumericVocabulary.spanishTens[word] {
            return addToCurrent(&state, value, nextState: .ten, nextCursor: nextCursor)
        }
        if let value = NumericVocabulary.spanishUnits[word] ?? NumericVocabulary.spanishTeensAndTwenties[word] {
            return addToCurrent(&state, value, nextState: .unitOrTeen, nextCursor: nextCursor)
        }
        return nil
    }

    private static func addToCurrent(
        _ state: inout PhraseState, _ value: Int64, nextState: GroupState, nextCursor: Int
    ) -> Int? {
        let (sum, overflow) = state.current.addingReportingOverflow(value)
        guard !overflow else { return nil }
        state.current = sum
        state.groupState = nextState
        state.tokenCount += 1
        return nextCursor
    }

    private static func applyLargeScale(
        _ state: inout PhraseState, scale: Int64, allowImplicitOne: Bool, nextCursor: Int
    ) -> Int? {
        guard scale < state.minLargeScale else { return nil }
        let multiplier: Int64
        if state.current > 0 {
            multiplier = state.current
        } else if allowImplicitOne && state.total > 0 {
            multiplier = 1
        } else {
            return nil
        }
        let (scaled, mulOverflow) = multiplier.multipliedReportingOverflow(by: scale)
        guard !mulOverflow else { return nil }
        let (sum, addOverflow) = state.total.addingReportingOverflow(scaled)
        guard !addOverflow else { return nil }
        state.total = sum
        state.current = 0
        state.minLargeScale = scale
        state.groupState = .empty
        state.tokenCount += 1
        return nextCursor
    }
}

private extension NumericParser {
    static func isEnglishOrdinalPair(at index: Int, in tokens: [ScanToken], text: String) -> Bool {
        guard NumericVocabulary.englishTens[tokens[index].lower] != nil,
              index + 1 < tokens.count, !tokens[index + 1].isDigit else { return false }
        let validGap = isWhitespaceGap(between: index, and: index + 1, in: tokens, text: text)
            || isHyphenGap(between: index, and: index + 1, in: tokens, text: text)
        return validGap && NumericVocabulary.englishOrdinalUnits.contains(tokens[index + 1].lower)
    }

    static func isSpanishTenIdiom(at index: Int, in tokens: [ScanToken], text: String) -> Bool {
        guard index + 1 < tokens.count, !tokens[index + 1].isDigit,
              isWhitespaceGap(between: index, and: index + 1, in: tokens, text: text) else { return false }
        return NumericVocabulary.spanishTenFollowers.contains(tokens[index + 1].lower)
    }

    static func hasSpanishOnceEvidence(at index: Int, in tokens: [ScanToken], text: String) -> Bool {
        if index > 0, !tokens[index - 1].isDigit,
           isWhitespaceGap(between: index - 1, and: index, in: tokens, text: text) {
            let prev = tokens[index - 1].lower
            if NumericVocabulary.spanishOncePredecessors.contains(prev)
                || NumericVocabulary.spanishHundreds[prev] != nil
                || NumericVocabulary.spanishLargeScales[prev] != nil {
                return true
            }
        }
        guard index + 1 < tokens.count, !tokens[index + 1].isDigit,
              isWhitespaceGap(between: index, and: index + 1, in: tokens, text: text) else { return false }
        let next = tokens[index + 1].lower
        if NumericVocabulary.spanishLargeScales[next] != nil
            || NumericVocabulary.spanishOnceUnits.contains(next) {
            return true
        }
        return next == "por" && index + 2 < tokens.count
            && isWhitespaceGap(between: index + 1, and: index + 2, in: tokens, text: text)
            && tokens[index + 2].lower == "ciento"
    }

    static func isExcludedStandaloneOne(at index: Int, in tokens: [ScanToken], text: String) -> Bool {
        if index > 0, !tokens[index - 1].isDigit {
            let adjacent = isWhitespaceGap(between: index - 1, and: index, in: tokens, text: text)
                || isHyphenGap(between: index - 1, and: index, in: tokens, text: text)
            if adjacent && NumericVocabulary.pronominalOnePredecessors.contains(tokens[index - 1].lower) {
                return true
            }
        }
        if index + 1 < tokens.count, !tokens[index + 1].isDigit,
           isWhitespaceGap(between: index, and: index + 1, in: tokens, text: text) {
            let next = tokens[index + 1].lower
            if next == "of" || next == "de" { return true }
        }
        return false
    }

    static func isPrecededByWord(_ word: String, at index: Int, in tokens: [ScanToken], text: String) -> Bool {
        guard index > 0, !tokens[index - 1].isDigit,
              isWhitespaceGap(between: index - 1, and: index, in: tokens, text: text) else { return false }
        return tokens[index - 1].lower == word
    }

    static func isWhitespaceGap(
        between first: Int, and second: Int, in tokens: [ScanToken], text: String
    ) -> Bool {
        let gap = text[tokens[first].range.upperBound..<tokens[second].range.lowerBound]
        return !gap.isEmpty && gap.allSatisfy { $0 == " " || $0 == "\t" }
    }

    static func isHyphenGap(between first: Int, and second: Int, in tokens: [ScanToken], text: String) -> Bool {
        text[tokens[first].range.upperBound..<tokens[second].range.lowerBound] == "-"
    }
}
