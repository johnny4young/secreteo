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

    static let blockedPrefixWords: Set<String> = [
        "half", "quarter", "third", "several", "medio", "media", "varios", "varias"
    ]
    static let guardedScaleWords: Set<String> = ["billon", "billones"]

    private static let englishUnits: [String: Int] = [
        "zero": 0, "oh": 0, "one": 1, "two": 2, "three": 3, "four": 4,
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
        let connectors: Set<String>
        switch opener {
        case "de", "desde": connectors = ["a", "hasta"]
        case "from": connectors = ["to"]
        case "between": connectors = ["and"]
        case "entre": connectors = ["y"]
        default: return nil
        }
        let firstStart = index + 1
        guard firstStart < tokens.count, tokens[firstStart].spaceContinues,
              let first = parseNumber(at: firstStart, in: tokens, text: text, allowRangeCheck: false) else {
            return nil
        }
        let connIndex = first.endIndex
        guard connIndex < tokens.count, tokens[connIndex].spaceContinues,
              connectors.contains(tokens[connIndex].folded) else { return nil }
        let secondStart = connIndex + 1
        guard secondStart < tokens.count, tokens[secondStart].spaceContinues,
              let second = parseNumber(at: secondStart, in: tokens, text: text, allowRangeCheck: false) else {
            return nil
        }
        return second.endIndex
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
        at start: Int, in tokens: [QuantityToken], text: String, allowRangeCheck: Bool = true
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
            return parseEnglishNumber(at: start, in: tokens)
        }
        return nil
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

    private static func parseDigitNumber(
        at start: Int, in tokens: [QuantityToken], text: String
    ) -> ParsedNumber? {
        let raw = tokens[start].raw
        guard raw.range(of: ambiguousThreeDigit, options: .regularExpression) == nil else { return nil }
        guard let (baseValue, hasDecimal, fracDigits) = decodeDigitLiteral(raw) else { return nil }
        let afterDigit = tokens[start].range.upperBound
        if afterDigit < text.endIndex, "%/:".contains(text[afterDigit]) { return nil }

        var end = start + 1
        if end < tokens.count, tokens[end].spaceContinues {
            let nextWord = tokens[end].folded
            if guardedScaleWords.contains(nextWord) { return nil }
            if let (scale, scaleEnd, isSpanish) = readScaleWord(at: end, in: tokens) {
                end = scaleEnd
                if hasTrailingGuardedWord(at: end, in: tokens) { return nil }
                return ParsedNumber(
                    value: baseValue * scale.divisor, startIndex: start, endIndex: end,
                    isSpanish: isSpanish, hasDecimalPart: hasDecimal, fractionalDigits: fracDigits, scale: scale)
            }
        }
        return ParsedNumber(
            value: baseValue, startIndex: start, endIndex: end,
            isSpanish: false, hasDecimalPart: hasDecimal, fractionalDigits: fracDigits, scale: nil)
    }

    private static func decodeDigitLiteral(_ raw: String) -> (Decimal, Bool, String?)? {
        if raw.range(of: plainIntegerDigits, options: .regularExpression) != nil,
           let val = Decimal(string: raw) {
            return (val, false, nil)
        }
        if raw.range(of: groupedIntegerDigits, options: .regularExpression) != nil,
           let val = Decimal(string: raw.replacingOccurrences(of: ",", with: "")) {
            return (val, false, nil)
        }
        if let regex = try? NSRegularExpression(pattern: decimalDigitsPattern),
           let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
           let fracRange = Range(match.range(at: 1), in: raw),
           let val = Decimal(string: raw.replacingOccurrences(of: ",", with: ".")) {
            return (val, true, String(raw[fracRange]))
        }
        if let regex = try? NSRegularExpression(pattern: groupedDecimalPattern),
           let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
           let fracRange = Range(match.range(at: 1), in: raw),
           let val = Decimal(string: raw.replacingOccurrences(of: ",", with: "")) {
            return (val, true, String(raw[fracRange]))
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

    private static func parseEnglishNumber(at start: Int, in tokens: [QuantityToken]) -> ParsedNumber? {
        var cursor = start
        var total = Decimal(0)
        var highestScale: ScaleSuffix?
        var lastScaleRank = Int.max
        var parsedAny = false

        while cursor < tokens.count {
            if cursor > start, !tokens[cursor].wordContinues { break }
            if cursor > start, tokens[cursor].folded == "and" {
                guard parsedAny, lastScaleRank >= 100, cursor + 1 < tokens.count,
                      tokens[cursor + 1].spaceContinues,
                      isEnglishUnder100Start(tokens[cursor + 1].folded) else { break }
                cursor += 1
            }
            guard let group = readEnglishGroup(in: tokens, at: &cursor, isStart: !parsedAny) else { break }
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
        in tokens: [QuantityToken], at cursor: inout Int, isStart: Bool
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
                return 100 + readEnglishAfterHundred(in: tokens, at: &cursor)
            }
            return 1
        }
        guard var value = readEnglishUnder100(in: tokens, at: &cursor, allowZero: isStart) else { return nil }
        if value >= 1, value <= 9, cursor < tokens.count, tokens[cursor].spaceContinues,
           tokens[cursor].folded == "hundred" {
            cursor += 1
            value = value * 100 + readEnglishAfterHundred(in: tokens, at: &cursor)
        }
        if value == 0, cursor > saved + 1 { return nil }
        return value
    }

    private static func readEnglishAfterHundred(in tokens: [QuantityToken], at cursor: inout Int) -> Int {
        let saved = cursor
        if cursor < tokens.count, tokens[cursor].spaceContinues, tokens[cursor].folded == "and" {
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
