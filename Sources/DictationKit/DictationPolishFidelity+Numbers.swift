import Foundation

extension DictationPolishFidelity {
    struct Number {
        let value: String
        let isDigits: Bool
        /// Set when one of `proseNumberWords` stands alone, as in "this one" or "ten en cuenta".
        var proseWord: String?
    }

    private struct Token {
        let text: String
        let word: String
        let isDigits: Bool
        /// Only spaces or one hyphen separate it from the previous token.
        let continues: Bool
        let isAttached: Bool
    }

    private static let proseNumberWords: Set<String> = ["one", "uno", "ten", "once"]
    private static let abbreviatedScales = ["k": 1_000, "K": 1_000, "M": 1_000_000, "B": 1_000_000_000]
    private static let hyphens: Set<Character> = ["-", "\u{2010}", "\u{2011}"]

    /// Digit runs and spelled English or Spanish cardinals, in document order.
    static func numbers(in text: String) -> [Number] {
        let tokens = numberTokens(in: text)
        var numbers: [Number] = []
        var index = 0
        while index < tokens.count {
            let start = index
            let token = tokens[start]
            index += 1
            if token.isDigits {
                var value = normalizedDigits(token.text)
                if index < tokens.count, let scaled = scaling(value, by: tokens[index]) {
                    value = scaled
                    index += 1
                }
                numbers.append(Number(value: value, isDigits: true))
            } else if var spelled = SpelledCardinal(startingWith: token.word) {
                while let length = extend(&spelled, with: tokens[index...]) { index += length }
                let isAlone = index == start + 1
                let followsPor = start > 0 && token.continues && tokens[start - 1].word == "por"
                if isAlone, followsPor, token.word == "ciento" { continue }
                numbers.append(Number(
                    value: String(spelled.value), isDigits: false,
                    proseWord: isAlone && proseNumberWords.contains(token.word) ? token.word : nil))
            }
        }
        return numbers
    }

    /// Reads one more word, or a conjunction and the word after it, and returns how many tokens it took.
    private static func extend(_ spelled: inout SpelledCardinal, with tokens: ArraySlice<Token>) -> Int? {
        let words = tokens.prefix(3).prefix { $0.continues && !$0.isDigits }.map(\.word)
        guard let first = words.first else { return nil }
        if spelled.append(first) { return 1 }
        var joined = spelled
        guard words.count > 1, spelled.allowsConjunction(first), SpelledCardinal.scales[words[1]] == nil,
              joined.append(words[1], afterConjunction: true) else { return nil }
        // "two hundred and fifty thousand" is one number; "one hundred and two hundred" are two.
        if words.count > 2, SpelledCardinal.scales[words[2]] != nil {
            var scaled = joined
            guard scaled.append(words[2]) else { return nil }
        }
        spelled = joined
        return 2
    }

    private static func numberTokens(in text: String) -> [Token] {
        let text = text.precomposedStringWithCanonicalMapping
        guard let regex = try? NSRegularExpression(pattern: #"\d(?:[\d.,:/]*\d)?|\p{L}+"#) else { return [] }
        var previousEnd = text.startIndex
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            let gap = text[previousEnd..<range.lowerBound]
            previousEnd = range.upperBound
            let isHyphen = gap.count == 1 && gap.allSatisfy(hyphens.contains)
            return Token(
                text: String(text[range]),
                word: text[range].folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil),
                isDigits: text[range.lowerBound].isNumber,
                continues: isHyphen || gap.allSatisfy { $0.isWhitespace && !$0.isNewline },
                isAttached: gap.isEmpty)
        }
    }

    /// Drops thousands separators and writes every other mark as a dot, so "1.250,50" is "1250.50",
    /// "10:30" is "10.30" and "12/05/2026" is "12.05.2026".
    private static func normalizedDigits(_ digits: String) -> String {
        func matches(_ pattern: String) -> Bool { digits.range(of: pattern, options: .regularExpression) != nil }
        if matches(#"^[1-9]\d{0,2}([.,])\d{3}(?:\1\d{3})*(?:(?!\1)[.,]\d+)?$"#),
           let separator = digits.first(where: { !$0.isNumber }) {
            return digits.filter { $0 != separator }.replacingOccurrences(of: ",", with: ".")
        }
        let isDecimal = matches(#"^\d+,\d+$"#)
        let isTime = matches(#"^(?:[01]?\d|2[0-3]):[0-5]\d$"#)
        let isDate = matches(#"^\d{1,2}/\d{1,2}/(?:\d{2}|\d{4})$"#)
        guard isDecimal || isTime || isDate else { return digits }
        return digits.replacingOccurrences(of: "[,:/]", with: ".", options: .regularExpression)
    }

    /// "1.5" and "millones" make "1500000", like "5" and an attached "M" make "5000000".
    private static func scaling(_ digits: String, by token: Token) -> String? {
        guard token.continues,
              let scale = SpelledCardinal.scales[token.word]
                ?? (token.isAttached ? abbreviatedScales[token.text] : nil) else { return nil }
        // Nobody says "2026 mil", so that is a year and a number. Past 38 digits Decimal rounds.
        let whole = scale > 1_000 ? "{1,20}" : "{1,3}"
        guard digits.range(of: #"^\d\#(whole)(?:\.\d{1,8})?$"#, options: .regularExpression) != nil,
              let amount = Decimal(string: digits) else { return nil }
        return "\(amount * Decimal(scale))"
    }
}

/// A spelled cardinal read left to right: "dos mil quinientos" is total 2000 and group 500.
private struct SpelledCardinal {
    static let scales = [
        "hundred": 100, "thousand": 1_000, "million": 1_000_000, "billion": 1_000_000_000,
        "mil": 1_000, "millon": 1_000_000, "millones": 1_000_000
    ]

    /// Keys have no accents, like the folded tokens they are compared with.
    private static let cardinals: [String: Int] = {
        let runs: [(first: Int, step: Int, words: String)] = [
            (0, 1, "zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen"),
            (16, 1, "sixteen seventeen eighteen nineteen"),
            (20, 10, "twenty thirty forty fifty sixty seventy eighty ninety"),
            (0, 1, "cero uno dos tres cuatro cinco seis siete ocho nueve diez once doce trece catorce quince"),
            (16, 1, "dieciseis diecisiete dieciocho diecinueve veinte veintiuno veintidos veintitres"),
            (24, 1, "veinticuatro veinticinco veintiseis veintisiete veintiocho veintinueve"),
            (30, 10, "treinta cuarenta cincuenta sesenta setenta ochenta noventa"),
            (100, 100, "cien doscientos trescientos cuatrocientos quinientos"),
            (600, 100, "seiscientos setecientos ochocientos novecientos"),
            (200, 100, "doscientas trescientas cuatrocientas quinientas"),
            (600, 100, "seiscientas setecientas ochocientas novecientas")
        ]
        var values = ["un": 1, "una": 1, "veintiun": 21, "veintiuna": 21, "ciento": 100]
        for run in runs {
            for (offset, word) in run.words.split(separator: " ").enumerated() {
                values[String(word)] = run.first + offset * run.step
            }
        }
        return values
    }()

    private var total = 0
    private var group = 0
    private var needsConjunction = false

    var value: Int { total + group }

    /// "un" and "una" alone are articles, so they only continue a number.
    init?(startingWith word: String) {
        if let value = Self.cardinals[word], word != "un", word != "una" {
            group = value
            needsConjunction = Self.isSpanishTens(word)
        } else if !append(word) {
            return nil
        }
    }

    /// "veinte" and "treinta" take a unit only after "y"; "twenty" takes it directly.
    private static func isSpanishTens(_ word: String) -> Bool { word == "veinte" || word.hasSuffix("nta") }

    mutating func append(_ word: String, afterConjunction: Bool = false) -> Bool {
        if let scale = Self.scales[word] { return multiply(by: scale) }
        guard let value = Self.cardinals[word], value > 0, afterConjunction || !needsConjunction else { return false }
        if group == 0 {
            guard total > 0 else { return false }
        } else {
            // "twenty one" adds up; "one two" and "ten one" are separate numbers.
            let span = value < 10 ? 10 : value < 100 ? 100 : 1_000
            guard group.isMultiple(of: span), group % 100 != 10 else { return false }
        }
        group += value
        needsConjunction = Self.isSpanishTens(word)
        return true
    }

    /// "treinta y uno", "two hundred and five" and "a thousand and one", but not "three and four".
    func allowsConjunction(_ word: String) -> Bool {
        switch word {
        case "y": (20...90).contains(group % 100) && group.isMultiple(of: 10)
        case "and": value > 0 && group.isMultiple(of: 100)
        default: false
        }
    }

    private mutating func multiply(by scale: Int) -> Bool {
        defer { needsConjunction = false }
        if scale == 100 {
            guard group < 100 else { return false }
            group = max(group, 1) * 100
            return true
        }
        if total.isMultiple(of: scale * 1_000) {
            total += max(group, 1) * scale
        } else if total < scale {
            total = value * scale
        } else {
            return false
        }
        group = 0
        return true
    }
}
