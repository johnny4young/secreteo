import Foundation

extension DictationPolishFidelity {
    struct Number {
        let value: String
        /// "one", "uno", "ten" and "once" are also ordinary words, so a rewrite may drop or add them.
        var isAmbiguous = false
    }

    private struct Token {
        let word: String
        let isDigits: Bool
        /// Only spaces or one hyphen separate it from the previous token.
        let continues: Bool
    }

    private static let ambiguousNumberWords: Set<String> = ["one", "uno", "ten", "once"]

    /// Digit runs and spelled English or Spanish cardinals, in document order.
    static func numbers(in text: String) -> [Number] {
        let tokens = numberTokens(in: text)
        var numbers: [Number] = []
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            index += 1
            if token.isDigits {
                var value = normalizedDigits(token.word)
                if index < tokens.count, tokens[index].continues, let scaled = scaling(value, by: tokens[index].word) {
                    value = scaled
                    index += 1
                }
                numbers.append(Number(value: value))
                continue
            }
            guard var spelled = SpelledCardinal(startingWith: token.word) else { continue }
            let next = index
            while index < tokens.count, tokens[index].continues {
                if spelled.append(tokens[index].word) {
                    index += 1
                } else if spelled.allowsConjunction(tokens[index].word), index + 1 < tokens.count,
                          tokens[index + 1].continues, spelled.append(tokens[index + 1].word) {
                    index += 2
                } else {
                    break
                }
            }
            numbers.append(Number(
                value: String(spelled.value),
                isAmbiguous: index == next && ambiguousNumberWords.contains(token.word)))
        }
        return numbers
    }

    private static func numberTokens(in text: String) -> [Token] {
        let text = text.precomposedStringWithCanonicalMapping.replacingOccurrences(
            of: #"\bpor\s+ciento\b"#, with: "%", options: [.regularExpression, .caseInsensitive])
        guard let regex = try? NSRegularExpression(pattern: #"\d(?:[\d.,:/]*\d)?|\p{L}+"#) else { return [] }
        var previousEnd = text.startIndex
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            let gap = text[previousEnd..<range.lowerBound]
            previousEnd = range.upperBound
            return Token(
                word: text[range].folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil),
                isDigits: text[range.lowerBound].isNumber,
                continues: gap == "-" || gap.allSatisfy { $0 == " " || $0 == "\t" })
        }
    }

    /// Drops thousands separators and writes the decimal mark as a dot: "1.250,50" is "1250.50".
    /// Times, dates and versions stay as written.
    private static func normalizedDigits(_ digits: String) -> String {
        let grouped = #"^[1-9]\d{0,2}([.,])\d{3}(?:\1\d{3})*(?:(?!\1)[.,]\d+)?$"#
        if digits.range(of: grouped, options: .regularExpression) != nil,
           let separator = digits.first(where: { !$0.isNumber }) {
            return digits.filter { $0 != separator }.replacingOccurrences(of: ",", with: ".")
        }
        let isDecimal = digits.range(of: #"^\d+,\d+$"#, options: .regularExpression) != nil
        return isDecimal ? digits.replacingOccurrences(of: ",", with: ".") : digits
    }

    /// "1.5" and "millones" make "1500000".
    private static func scaling(_ digits: String, by word: String) -> String? {
        guard let scale = SpelledCardinal.scales[word],
              digits.range(of: #"^\d+(?:\.\d+)?$"#, options: .regularExpression) != nil,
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

    var value: Int { total + group }

    /// "un" and "una" alone are articles, so they only continue a number.
    init?(startingWith word: String) {
        if let value = Self.cardinals[word], word != "un", word != "una" {
            group = value
        } else if !append(word) {
            return nil
        }
    }

    mutating func append(_ word: String) -> Bool {
        if let scale = Self.scales[word] { return multiply(by: scale) }
        guard let value = Self.cardinals[word], value > 0 else { return false }
        if group == 0 {
            guard total > 0 else { return false }
        } else {
            // "twenty one" adds up; "one two" and "ten one" are separate numbers.
            let span = value < 10 ? 10 : value < 100 ? 100 : 1_000
            guard group.isMultiple(of: span), group % 100 != 10 else { return false }
        }
        group += value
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
