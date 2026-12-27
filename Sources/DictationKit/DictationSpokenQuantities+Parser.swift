import Foundation

extension DictationSpokenQuantities {
    enum ScaleSuffix: String {
        case kilo = "K"
        case mega = "M"
        case giga = "B"

        var divisor: Decimal {
            switch self {
            case .kilo: Decimal(1_000)
            case .mega: Decimal(1_000_000)
            case .giga: Decimal(1_000_000_000)
            }
        }
    }

    struct QuantityToken {
        let range: Range<String.Index>
        let raw: String
        let folded: String
        let gap: Substring
        let isDigits: Bool

        var spaceContinues: Bool { !gap.isEmpty && gap.allSatisfy { $0 == " " || $0 == "\t" } }
        var hyphenContinues: Bool { gap == "-" || gap == "\u{2010}" || gap == "\u{2011}" }
        var wordContinues: Bool { spaceContinues || hyphenContinues }
    }

    struct ParsedNumber {
        let value: Decimal
        let startIndex: Int
        let endIndex: Int
        let isSpanish: Bool
        let hasDecimalPart: Bool
        let fractionalDigits: String?
        let scale: ScaleSuffix?
    }

    private static let tokenExpression = try? NSRegularExpression(pattern: #"\d(?:[\d.,:/]*\d)?|\p{L}+"#)
    private static let ambiguousThreeDigit = #"^\d{1,3}[.,]\d{3}$"#
    private static let plainIntegerDigits = #"^\d{1,12}$"#
    private static let groupedIntegerDigits = #"^\d{1,3}(?:,\d{3}){2,4}$"#
    private static let decimalDigitsPattern = #"^\d{1,12}[.,](\d{1,2})$"#
    private static let groupedDecimalPattern = #"^\d{1,3}(?:,\d{3}){2,4}\.(\d{1,2})$"#
    private static let kiloScalableDigits = #"^\d{1,3}(?:[.,]\d{1,2})?$"#

    static let blockedPrefixWords: Set<String> = [
        "half", "quarter", "third", "several", "medio", "media", "varios", "varias"
    ]
    static let guardedScaleWords: Set<String> = ["billon", "billones"]
    private static let rangeApproximators: Set<String> = [
        "about", "approximately", "around", "unos", "unas", "aproximadamente"
    ]

    private static let englishUnits: [String: Int] = [
        "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4,
        "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9
    ]
    private static let englishTeens: [String: Int] = [
        "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14,
        "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19
    ]
    private static let englishTens: [String: Int] = [
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50,
        "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90
    ]

    private static let spanishUnits: [String: Int] = [
        "cero": 0, "un": 1, "una": 1, "uno": 1, "dos": 2, "tres": 3, "cuatro": 4,
        "cinco": 5, "seis": 6, "siete": 7, "ocho": 8, "nueve": 9
    ]
    private static let spanishTeens: [String: Int] = [
        "diez": 10, "once": 11, "doce": 12, "trece": 13, "catorce": 14, "quince": 15,
        "dieciseis": 16, "diecisiete": 17, "dieciocho": 18, "diecinueve": 19
    ]
    private static let spanishTwenties: [String: Int] = [
        "veinte": 20, "veintiun": 21, "veintiuna": 21, "veintiuno": 21,
        "veintidos": 22, "veintitres": 23, "veinticuatro": 24, "veinticinco": 25,
        "veintiseis": 26, "veintisiete": 27, "veintiocho": 28, "veintinueve": 29
    ]
    private static let spanishTens: [String: Int] = [
        "treinta": 30, "cuarenta": 40, "cincuenta": 50, "sesenta": 60,
        "setenta": 70, "ochenta": 80, "noventa": 90
    ]
    private static let spanishHundreds: [String: Int] = [
        "cien": 100, "ciento": 100, "doscientos": 200, "doscientas": 200,
        "trescientos": 300, "trescientas": 300, "cuatrocientos": 400, "cuatrocientas": 400,
        "quinientos": 500, "quinientas": 500, "seiscientos": 600, "seiscientas": 600,
        "setecientos": 700, "setecientas": 700, "ochocientos": 800, "ochocientas": 800,
        "novecientos": 900, "novecientas": 900
    ]

    static func tokenize(_ text: String) -> [QuantityToken] {
        guard let tokenExpression else { return [] }
        var previousEnd = text.startIndex
        return tokenExpression.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            let raw = String(text[range])
            let gap = text[previousEnd..<range.lowerBound]
            previousEnd = range.upperBound
            let folded = raw.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            return QuantityToken(
                range: range, raw: raw, folded: folded, gap: gap, isDigits: raw.first?.isNumber == true)
        }
    }

    /// Marks every token inside a paired range or alternative ("between X and Y", "de X a Y",
    /// "two or three hundred", "10-20") so neither side is formatted.
    static func rangeAndAlternativeSkippedIndices(in tokens: [QuantityToken], text: String) -> Set<Int> {
        var skipped = Set<Int>()
        var index = 0
        while index < tokens.count {
            if let end = matchPairedRange(at: index, in: tokens, text: text) {
                for pos in index..<end { skipped.insert(pos) }
                index = end
                continue
            }
            if let end = matchAlternativeNumbers(at: index, in: tokens, text: text) {
                for pos in index..<end { skipped.insert(pos) }
                index = end
                continue
            }
            index += 1
        }
        return skipped
    }

    private static func matchPairedRange(at index: Int, in tokens: [QuantityToken], text: String) -> Int? {
        let opener = tokens[index].folded
        guard let connectors = pairedRangeConnectors(for: opener),
              let firstStart = rangeOperandStart(after: index, in: tokens),
              let first = parseNumber(
                  at: firstStart, in: tokens, text: text,
                  allowRangeCheck: false, allowConjunctionAnd: opener != "between") else {
            return nil
        }
        let connIndex = first.endIndex
        guard connIndex < tokens.count, tokens[connIndex].spaceContinues,
              connectors.contains(tokens[connIndex].folded),
              let secondStart = rangeOperandStart(after: connIndex, in: tokens),
              let second = parseNumber(at: secondStart, in: tokens, text: text, allowRangeCheck: false) else {
            return nil
        }
        return second.endIndex
    }

    private static func pairedRangeConnectors(for opener: String) -> Set<String>? {
        switch opener {
        case "de", "desde": ["a", "hasta"]
        case "from": ["to"]
        case "between": ["and"]
        case "entre": ["y"]
        default: nil
        }
    }

    private static func rangeOperandStart(after index: Int, in tokens: [QuantityToken]) -> Int? {
        var next = index + 1
        guard next < tokens.count, tokens[next].spaceContinues else { return nil }
        if rangeApproximators.contains(tokens[next].folded) {
            next += 1
            guard next < tokens.count, tokens[next].spaceContinues else { return nil }
        }
        return next
    }

    private static func matchAlternativeNumbers(at index: Int, in tokens: [QuantityToken], text: String) -> Int? {
        guard let first = parseNumber(at: index, in: tokens, text: text, allowRangeCheck: false) else { return nil }
        let next = first.endIndex
        guard next < tokens.count else { return nil }
        // Digit-hyphen-digit range like "10-20 dollars".
        if tokens[index].isDigits, tokens[next].isDigits, tokens[next].hyphenContinues,
           let second = parseNumber(at: next, in: tokens, text: text, allowRangeCheck: false) {
            return second.endIndex
        }
        let altConnectors: Set<String> = ["or", "o", "u", "to", "a"]
        guard tokens[next].spaceContinues, altConnectors.contains(tokens[next].folded) else { return nil }
        let secondStart = next + 1
        guard secondStart < tokens.count, tokens[secondStart].spaceContinues,
              let second = parseNumber(at: secondStart, in: tokens, text: text, allowRangeCheck: false) else {
            return nil
        }
        return second.endIndex
    }

    static func parseNumber(
        at start: Int,
        in tokens: [QuantityToken],
        text: String,
        allowRangeCheck: Bool = true,
        allowConjunctionAnd: Bool = true
    ) -> ParsedNumber? {
        guard start < tokens.count else { return nil }
        if allowRangeCheck, hasBlockedPrefix(before: start, in: tokens, text: text) { return nil }
        if tokens[start].isDigits {
            return parseDigitNumber(at: start, in: tokens, text: text)
        }
        let first = tokens[start].folded
        if first == "ciento", isPercentCiento(at: start, in: tokens) { return nil }
        if isSpanishNumberStart(first) {
            return parseSpanishNumber(at: start, in: tokens)
        }
        if isEnglishNumberStart(first) {
            return parseEnglishNumber(at: start, in: tokens, allowConjunctionAnd: allowConjunctionAnd)
        }
        return nil
    }

    /// Advances past a full contiguous rejected numeric run ("half a hundred and fifty", "-treinta y cinco",
    /// "1.500 mil") so its trailing suffix cannot be formatted on a later loop iteration.
    static func endOfRejectedNumberRun(from start: Int, in tokens: [QuantityToken]) -> Int {
        guard isNumberRunStarter(at: start, in: tokens) else { return start + 1 }
        var cursor = start + 1
        while cursor < tokens.count, tokens[cursor].wordContinues {
            let word = tokens[cursor].folded
            if isNumberRunWord(word) || tokens[cursor].isDigits {
                cursor += 1
            } else if ["and", "y", "point", "punto", "coma"].contains(word),
                      cursor + 1 < tokens.count, tokens[cursor + 1].wordContinues,
                      isNumberRunWord(tokens[cursor + 1].folded) || tokens[cursor + 1].isDigits {
                cursor += 2
            } else {
                break
            }
        }
        return cursor
    }

    private static func isNumberRunStarter(at index: Int, in tokens: [QuantityToken]) -> Bool {
        if tokens[index].isDigits { return true }
        let word = tokens[index].folded
        if word == "a" {
            return index + 1 < tokens.count && tokens[index + 1].spaceContinues
                && ["hundred", "thousand", "million", "billion"].contains(tokens[index + 1].folded)
        }
        return isSpanishNumberStart(word) || isEnglishNumberStart(word)
    }

    private static func isNumberRunWord(_ word: String) -> Bool {
        englishUnits[word] != nil || englishTeens[word] != nil || englishTens[word] != nil
            || spanishUnits[word] != nil || spanishTeens[word] != nil || spanishTwenties[word] != nil
            || spanishTens[word] != nil || spanishHundreds[word] != nil
            || ["hundred", "thousand", "million", "billion", "mil", "millon", "millones",
                "billon", "billones"].contains(word)
    }

    /// Parses a standalone small integer 0...99 for cents/pence tails.
    static func parseSmallInteger(
        at start: Int, in tokens: [QuantityToken], spanish: Bool
    ) -> (value: Int, endIndex: Int)? {
        guard start < tokens.count else { return nil }
        if tokens[start].isDigits {
            guard tokens[start].raw.range(of: #"^\d{1,2}$"#, options: .regularExpression) != nil,
                  let val = Int(tokens[start].raw) else { return nil }
            return (val, start + 1)
        }
        if spanish {
            var cursor = start
            guard let val = readSpanishUnder100(in: tokens, at: &cursor, allowZero: true) else { return nil }
            return (val, cursor)
        }
        var cursor = start
        guard let val = readEnglishUnder100(in: tokens, at: &cursor, allowZero: true) else { return nil }
        return (val, cursor)
    }

    static func canStartNumber(at start: String.Index, in text: String) -> Bool {
        guard start < text.endIndex else { return false }
        if text[start].isNumber { return true }
        guard text[start].isLetter else { return false }
        var end = start
        while end < text.endIndex, text[end].isLetter { end = text.index(after: end) }
        let word = text[start..<end].folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        if word == "a" {
            var next = end
            while next < text.endIndex, text[next] == " " || text[next] == "\t" { next = text.index(after: next) }
            var nextEnd = next
            while nextEnd < text.endIndex, text[nextEnd].isLetter { nextEnd = text.index(after: nextEnd) }
            let follower = text[next..<nextEnd].lowercased()
            return ["hundred", "thousand", "million", "billion"].contains(follower)
        }
        return isSpanishNumberStart(word) || isEnglishNumberStart(word)
    }

    static func hasBlockedPrefixAtStart(of start: String.Index, in text: String) -> Bool {
        if start > text.startIndex {
            let prevChar = text[text.index(before: start)]
            if "$\u{20AC}\u{A3}\u{A5}-\u{2212}\u{2013}./:".contains(prevChar) { return true }
        }
        guard let prevWord = DictationCleanCommands.previousWord(before: start, in: text) else { return false }
        return blockedPrefixWords.contains(prevWord)
    }

    private static func hasBlockedPrefix(before start: Int, in tokens: [QuantityToken], text: String) -> Bool {
        let lower = tokens[start].range.lowerBound
        if lower > text.startIndex {
            let prevChar = text[text.index(before: lower)]
            if "$\u{20AC}\u{A3}\u{A5}-\u{2212}\u{2013}./:".contains(prevChar) { return true }
        }
        guard start > 0, tokens[start].spaceContinues else { return false }
        return blockedPrefixWords.contains(tokens[start - 1].folded)
    }

    private static func isPercentCiento(at start: Int, in tokens: [QuantityToken]) -> Bool {
        guard start > 0, tokens[start].spaceContinues, tokens[start - 1].folded == "por" else { return false }
        let startsFollowOn = start + 1 < tokens.count
            && tokens[start + 1].spaceContinues
            && isSpanishNumberStart(tokens[start + 1].folded)
        guard startsFollowOn else { return true }
        return start >= 2 && tokens[start - 1].spaceContinues
            && (tokens[start - 2].isDigits || isSpanishNumberStart(tokens[start - 2].folded))
    }

    private struct DecodedDigits {
        let value: Decimal
        let hasDecimal: Bool
        let fractionalDigits: String?
        let isGrouped: Bool
    }

    private static func parseDigitNumber(
        at start: Int, in tokens: [QuantityToken], text: String
    ) -> ParsedNumber? {
        let raw = tokens[start].raw
        guard raw.range(of: ambiguousThreeDigit, options: .regularExpression) == nil else { return nil }
        guard let decoded = decodeDigitLiteral(raw) else { return nil }
        let afterDigit = tokens[start].range.upperBound
        if afterDigit < text.endIndex, "%/:".contains(text[afterDigit]) { return nil }

        var end = start + 1
        if end < tokens.count, tokens[end].spaceContinues {
            let nextWord = tokens[end].folded
            if guardedScaleWords.contains(nextWord) { return nil }
            if let (scale, scaleEnd, isSpanish) = readScaleWord(at: end, in: tokens) {
                if decoded.isGrouped { return nil }
                if scale == .kilo, raw.range(of: kiloScalableDigits, options: .regularExpression) == nil {
                    return ParsedNumber(
                        value: decoded.value, startIndex: start, endIndex: end,
                        isSpanish: false, hasDecimalPart: decoded.hasDecimal,
                        fractionalDigits: decoded.fractionalDigits, scale: nil)
                }
                end = scaleEnd
                if hasTrailingGuardedWord(at: end, in: tokens) { return nil }
                return ParsedNumber(
                    value: decoded.value * scale.divisor, startIndex: start, endIndex: end,
                    isSpanish: isSpanish, hasDecimalPart: decoded.hasDecimal,
                    fractionalDigits: decoded.fractionalDigits, scale: scale)
            }
        }
        return ParsedNumber(
            value: decoded.value, startIndex: start, endIndex: end,
            isSpanish: false, hasDecimalPart: decoded.hasDecimal,
            fractionalDigits: decoded.fractionalDigits, scale: nil)
    }

    private static func decodeDigitLiteral(_ raw: String) -> DecodedDigits? {
        if raw.range(of: plainIntegerDigits, options: .regularExpression) != nil,
           let val = Decimal(string: raw) {
            return DecodedDigits(value: val, hasDecimal: false, fractionalDigits: nil, isGrouped: false)
        }
        if raw.range(of: groupedIntegerDigits, options: .regularExpression) != nil,
           let val = Decimal(string: raw.replacingOccurrences(of: ",", with: "")) {
            return DecodedDigits(value: val, hasDecimal: false, fractionalDigits: nil, isGrouped: true)
        }
        if let regex = try? NSRegularExpression(pattern: decimalDigitsPattern),
           let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
           let fracRange = Range(match.range(at: 1), in: raw),
           let val = Decimal(string: raw.replacingOccurrences(of: ",", with: ".")) {
            return DecodedDigits(
                value: val, hasDecimal: true, fractionalDigits: String(raw[fracRange]), isGrouped: false)
        }
        if let regex = try? NSRegularExpression(pattern: groupedDecimalPattern),
           let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
           let fracRange = Range(match.range(at: 1), in: raw),
           let val = Decimal(string: raw.replacingOccurrences(of: ",", with: "")) {
            return DecodedDigits(
                value: val, hasDecimal: true, fractionalDigits: String(raw[fracRange]), isGrouped: true)
        }
        return nil
    }

    private static func readScaleWord(
        at index: Int, in tokens: [QuantityToken]
    ) -> (ScaleSuffix, Int, Bool)? {
        let word = tokens[index].folded
        if word == "mil" {
            if index + 1 < tokens.count, tokens[index + 1].spaceContinues,
               tokens[index + 1].folded == "millones" {
                return (.giga, index + 2, true)
            }
            return (.kilo, index + 1, true)
        }
        if word == "millon" || word == "millones" { return (.mega, index + 1, true) }
        if word == "thousand" { return (.kilo, index + 1, false) }
        if word == "million" { return (.mega, index + 1, false) }
        if word == "billion" { return (.giga, index + 1, false) }
        return nil
    }

    private static func hasTrailingGuardedWord(at index: Int, in tokens: [QuantityToken]) -> Bool {
        guard index < tokens.count, tokens[index].spaceContinues else { return false }
        return guardedScaleWords.contains(tokens[index].folded)
    }

    // MARK: - English Words

    private static func isEnglishNumberStart(_ word: String) -> Bool {
        englishUnits[word] != nil || englishTeens[word] != nil || englishTens[word] != nil
            || word == "a" || word == "hundred" || word == "thousand" || word == "million" || word == "billion"
    }

    private static func parseEnglishNumber(
        at start: Int, in tokens: [QuantityToken], allowConjunctionAnd: Bool
    ) -> ParsedNumber? {
        var cursor = start
        var total = Decimal(0)
        var highestScale: ScaleSuffix?
        var lastScaleRank = Int.max
        var parsedAny = false

        while cursor < tokens.count {
            if cursor > start, !tokens[cursor].wordContinues { break }
            if cursor > start, tokens[cursor].folded == "and" {
                guard allowConjunctionAnd, parsedAny, lastScaleRank >= 100, cursor + 1 < tokens.count,
                      tokens[cursor + 1].spaceContinues,
                      isEnglishUnder100Start(tokens[cursor + 1].folded) else { break }
                cursor += 1
            }
            guard let group = readEnglishGroup(
                in: tokens, at: &cursor, isStart: !parsedAny, allowConjunctionAnd: allowConjunctionAnd)
            else { break }
            parsedAny = true
            let (scale, rank) = readEnglishScale(in: tokens, at: &cursor)
            if rank >= lastScaleRank { return nil }
            lastScaleRank = rank
            if let scale {
                highestScale = highestScale ?? scale
                total += Decimal(group) * scale.divisor
            } else {
                total += Decimal(group)
                break
            }
        }
        guard parsedAny else { return nil }
        if hasTrailingGuardedWord(at: cursor, in: tokens) { return nil }
        return finishDecimalTail(
            total: total, start: start, cursor: cursor, tokens: tokens,
            isSpanish: false, highestScale: highestScale)
    }

    private static func readEnglishGroup(
        in tokens: [QuantityToken], at cursor: inout Int, isStart: Bool, allowConjunctionAnd: Bool
    ) -> Int? {
        let saved = cursor
        if tokens[cursor].folded == "a" {
            guard cursor + 1 < tokens.count, tokens[cursor + 1].spaceContinues,
                  ["hundred", "thousand", "million", "billion"].contains(tokens[cursor + 1].folded) else {
                return nil
            }
            cursor += 1
            if tokens[cursor].folded == "hundred" {
                cursor += 1
                return 100 + readEnglishAfterHundred(
                    in: tokens, at: &cursor, allowConjunctionAnd: allowConjunctionAnd)
            }
            return 1
        }
        guard var value = readEnglishUnder100(in: tokens, at: &cursor, allowZero: isStart) else { return nil }
        if value >= 1, value <= 9, cursor < tokens.count, tokens[cursor].spaceContinues,
           tokens[cursor].folded == "hundred" {
            cursor += 1
            value = value * 100 + readEnglishAfterHundred(
                in: tokens, at: &cursor, allowConjunctionAnd: allowConjunctionAnd)
        }
        if value == 0, cursor > saved + 1 { return nil }
        return value
    }

    private static func readEnglishAfterHundred(
        in tokens: [QuantityToken], at cursor: inout Int, allowConjunctionAnd: Bool
    ) -> Int {
        let saved = cursor
        if cursor < tokens.count, tokens[cursor].spaceContinues, tokens[cursor].folded == "and" {
            guard allowConjunctionAnd else { return 0 }
            cursor += 1
        }
        guard cursor < tokens.count, tokens[cursor].spaceContinues,
              let tail = readEnglishUnder100(in: tokens, at: &cursor, allowZero: false) else {
            cursor = saved
            return 0
        }
        return tail
    }

    private static func isEnglishUnder100Start(_ word: String) -> Bool {
        englishUnits[word] != nil || englishTeens[word] != nil || englishTens[word] != nil
    }

    private static func readEnglishUnder100(
        in tokens: [QuantityToken], at cursor: inout Int, allowZero: Bool
    ) -> Int? {
        guard cursor < tokens.count else { return nil }
        let word = tokens[cursor].folded
        if let teen = englishTeens[word] {
            cursor += 1
            return teen
        }
        if let ten = englishTens[word] {
            cursor += 1
            if cursor < tokens.count, tokens[cursor].wordContinues,
               let unit = englishUnits[tokens[cursor].folded], unit > 0 {
                cursor += 1
                return ten + unit
            }
            return ten
        }
        if let unit = englishUnits[word], allowZero || unit > 0 {
            cursor += 1
            return unit
        }
        return nil
    }

    private static func readEnglishScale(in tokens: [QuantityToken], at cursor: inout Int) -> (ScaleSuffix?, Int) {
        guard cursor < tokens.count, tokens[cursor].spaceContinues else { return (nil, 1) }
        switch tokens[cursor].folded {
        case "billion":
            cursor += 1
            return (.giga, 1_000_000_000)
        case "million":
            cursor += 1
            return (.mega, 1_000_000)
        case "thousand":
            cursor += 1
            return (.kilo, 1_000)
        default:
            return (nil, 1)
        }
    }

    // MARK: - Spanish Words

    private static func isSpanishNumberStart(_ word: String) -> Bool {
        spanishUnits[word] != nil || spanishTeens[word] != nil || spanishTwenties[word] != nil
            || spanishTens[word] != nil || spanishHundreds[word] != nil || word == "mil"
    }

    private static func parseSpanishNumber(at start: Int, in tokens: [QuantityToken]) -> ParsedNumber? {
        var cursor = start
        var total = Decimal(0)
        var highestScale: ScaleSuffix?
        var lastScaleRank = Int.max
        var parsedAny = false

        while cursor < tokens.count {
            if cursor > start, !tokens[cursor].spaceContinues { break }
            if tokens[cursor].folded == "mil", lastScaleRank > 1_000 {
                let (scale, rank) = readSpanishMilOrMilMillones(in: tokens, at: &cursor)
                if rank >= lastScaleRank { return nil }
                lastScaleRank = rank
                highestScale = highestScale ?? scale
                total += scale.divisor
                parsedAny = true
                continue
            }
            guard let group = readSpanishGroup(in: tokens, at: &cursor, isStart: !parsedAny) else { break }
            parsedAny = true
            let (scale, rank) = readSpanishScale(in: tokens, at: &cursor)
            if rank == -1 { return nil }
            // Spanish "[1..999] mil [1..999] millones" = (a * 1_000 + b) * 1_000_000.
            if scale == .mega, lastScaleRank == 1_000, highestScale == .kilo, total < Decimal(1_000_000) {
                total = (total + Decimal(group)) * Decimal(1_000_000)
                highestScale = .giga
                lastScaleRank = 1_000_000
                continue
            }
            if rank >= lastScaleRank { return nil }
            lastScaleRank = rank
            if let scale {
                highestScale = highestScale ?? scale
                total += Decimal(group) * scale.divisor
            } else {
                total += Decimal(group)
                break
            }
        }
        guard parsedAny else { return nil }
        if hasTrailingGuardedWord(at: cursor, in: tokens) { return nil }
        return finishDecimalTail(
            total: total, start: start, cursor: cursor, tokens: tokens,
            isSpanish: true, highestScale: highestScale)
    }

    private static func readSpanishMilOrMilMillones(
        in tokens: [QuantityToken], at cursor: inout Int
    ) -> (ScaleSuffix, Int) {
        cursor += 1
        if cursor < tokens.count, tokens[cursor].spaceContinues, tokens[cursor].folded == "millones" {
            cursor += 1
            return (.giga, 1_000_000_000)
        }
        return (.kilo, 1_000)
    }

    private static func readSpanishScale(in tokens: [QuantityToken], at cursor: inout Int) -> (ScaleSuffix?, Int) {
        guard cursor < tokens.count, tokens[cursor].spaceContinues else { return (nil, 1) }
        let word = tokens[cursor].folded
        if guardedScaleWords.contains(word) { return (nil, -1) }
        if word == "mil" {
            let (scale, rank) = readSpanishMilOrMilMillones(in: tokens, at: &cursor)
            return (scale, rank)
        }
        if word == "millon" || word == "millones" {
            cursor += 1
            return (.mega, 1_000_000)
        }
        return (nil, 1)
    }

    private static func readSpanishGroup(
        in tokens: [QuantityToken], at cursor: inout Int, isStart: Bool
    ) -> Int? {
        guard cursor < tokens.count else { return nil }
        let word = tokens[cursor].folded
        if word == "cien" {
            cursor += 1
            return 100
        }
        if let hundred = spanishHundreds[word] {
            cursor += 1
            var value = hundred
            if cursor < tokens.count, tokens[cursor].spaceContinues,
               let tail = readSpanishUnder100(in: tokens, at: &cursor, allowZero: false) {
                value += tail
            } else if word == "ciento" {
                return nil
            }
            return value
        }
        return readSpanishUnder100(in: tokens, at: &cursor, allowZero: isStart)
    }

    private static func readSpanishUnder100(
        in tokens: [QuantityToken], at cursor: inout Int, allowZero: Bool
    ) -> Int? {
        guard cursor < tokens.count else { return nil }
        let word = tokens[cursor].folded
        if let teen = spanishTeens[word] {
            cursor += 1
            return teen
        }
        if let twenty = spanishTwenties[word] {
            cursor += 1
            return twenty
        }
        if let ten = spanishTens[word] {
            cursor += 1
            if cursor + 1 < tokens.count, tokens[cursor].spaceContinues, tokens[cursor].folded == "y",
               tokens[cursor + 1].spaceContinues,
               let unit = spanishUnits[tokens[cursor + 1].folded], unit > 0 {
                cursor += 2
                return ten + unit
            }
            return ten
        }
        if let unit = spanishUnits[word], allowZero || unit > 0 {
            cursor += 1
            return unit
        }
        return nil
    }

    // MARK: - Decimal Tail ("punto"/"coma"/"point")

    private static func finishDecimalTail(
        total: Decimal, start: Int, cursor: Int, tokens: [QuantityToken],
        isSpanish: Bool, highestScale: ScaleSuffix?
    ) -> ParsedNumber? {
        guard highestScale == nil, cursor < tokens.count, tokens[cursor].spaceContinues else {
            return ParsedNumber(
                value: total, startIndex: start, endIndex: cursor,
                isSpanish: isSpanish, hasDecimalPart: false, fractionalDigits: nil, scale: highestScale)
        }
        let decWord = tokens[cursor].folded
        let isDecimalMarker = isSpanish ? (decWord == "punto" || decWord == "coma") : (decWord == "point")
        guard isDecimalMarker else {
            return ParsedNumber(
                value: total, startIndex: start, endIndex: cursor,
                isSpanish: isSpanish, hasDecimalPart: false, fractionalDigits: nil, scale: highestScale)
        }
        guard let (fracDigits, afterFrac) = readDecimalTail(
            at: cursor + 1, in: tokens, isSpanish: isSpanish) else {
            return nil
        }
        guard let decimalValue = Decimal(string: "\(total).\(fracDigits)") else { return nil }
        var finalEnd = afterFrac
        var scale: ScaleSuffix?
        var finalValue = decimalValue
        if finalEnd < tokens.count, tokens[finalEnd].spaceContinues {
            if guardedScaleWords.contains(tokens[finalEnd].folded) { return nil }
            if let (trailingScale, scaleEnd, _) = readScaleWord(at: finalEnd, in: tokens) {
                scale = trailingScale
                finalValue = decimalValue * trailingScale.divisor
                finalEnd = scaleEnd
            }
        }
        return ParsedNumber(
            value: finalValue, startIndex: start, endIndex: finalEnd,
            isSpanish: isSpanish, hasDecimalPart: true, fractionalDigits: fracDigits, scale: scale)
    }

    private static func readDecimalTail(
        at start: Int, in tokens: [QuantityToken], isSpanish: Bool
    ) -> (String, Int)? {
        guard start < tokens.count, tokens[start].spaceContinues else { return nil }
        // First try digit-by-digit sequence preserving leading zeros ("cero cinco" -> "05").
        if let firstDigit = singleDecimalDigit(tokens[start], isSpanish: isSpanish) {
            var digits = String(firstDigit)
            var cursor = start + 1
            while cursor < tokens.count, tokens[cursor].spaceContinues, digits.count < 6,
                  let nextDigit = singleDecimalDigit(tokens[cursor], isSpanish: isSpanish) {
                digits.append(String(nextDigit))
                cursor += 1
            }
            // Reject malformed continuation like "point five twenty".
            if cursor < tokens.count, tokens[cursor].spaceContinues,
               isMalformedDecimalContinuation(tokens[cursor].folded, isSpanish: isSpanish) {
                return nil
            }
            return (digits, cursor)
        }
        // Otherwise accept a single two-digit compound ("veinticinco" / "twenty-five" -> "25").
        var cursor = start
        let compound = isSpanish
            ? readSpanishUnder100(in: tokens, at: &cursor, allowZero: false)
            : readEnglishUnder100(in: tokens, at: &cursor, allowZero: false)
        guard let value = compound, value >= 10, value <= 99 else { return nil }
        if cursor < tokens.count, tokens[cursor].spaceContinues,
           isMalformedDecimalContinuation(tokens[cursor].folded, isSpanish: isSpanish) {
            return nil
        }
        return (String(value), cursor)
    }

    private static func singleDecimalDigit(_ token: QuantityToken, isSpanish: Bool) -> Int? {
        if token.isDigits, token.raw.count == 1, let digit = Int(token.raw) { return digit }
        if isSpanish { return spanishUnits[token.folded] }
        if token.folded == "oh" { return 0 }
        return englishUnits[token.folded]
    }

    private static func isMalformedDecimalContinuation(_ word: String, isSpanish: Bool) -> Bool {
        if isSpanish {
            return spanishUnits[word] != nil || spanishTeens[word] != nil
                || spanishTwenties[word] != nil || spanishTens[word] != nil
                || spanishHundreds[word] != nil
        }
        return englishUnits[word] != nil || englishTeens[word] != nil
            || englishTens[word] != nil || word == "hundred"
    }
}
