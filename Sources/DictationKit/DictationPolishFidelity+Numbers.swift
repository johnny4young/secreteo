import Foundation

extension DictationPolishFidelity {
    /// A digit token with its scale word, or a run of number words: "5 million", "dos mil quinientos".
    struct Amount {
        /// The digits as written, with grouping removed and one decimal mark.
        var digits: String?
        /// Folded number words with the connectors between them, except the "and" of "two hundred and five".
        var run: [String] = []
        /// What the digits and their scale add up to.
        var value: String?
        /// False when the words may not be the whole amount: after "between", or next to a sign or symbol.
        var isExact = true
        var neighbors: [String?] = []

        var words: [String] { run.filter { !NumberWords.connectors.contains($0) } }
        /// "one", "uno", "ten" and "once" are also ordinary words.
        var isProse: Bool { [["one"], ["uno"], ["ten"], ["once"]].contains(run) }

        /// Digits and words may replace each other only in place and with exactly the same value.
        func isRewritten(as other: Self) -> Bool {
            if digits == other.digits, run == other.run { return true }
            guard isExact, other.isExact, neighbors == other.neighbors else { return false }
            if let value, let otherValue = other.value { return value == otherValue }
            guard let number = (value ?? other.value).flatMap(Int.init) else { return false }
            let spelled = value == nil ? run : other.run
            return NumberWords.locales.contains { NumberWords.spelling(number, in: $0) == spelled }
        }
    }

    private struct Token {
        let word: String
        let range: Range<String.Index>
        /// The spaces, hyphen or punctuation after the previous token.
        let gap: Substring

        var isDigits: Bool { word.first?.isNumber == true }
        var continues: Bool {
            ["-", "\u{2010}", "\u{2011}"].contains(gap) || gap.allSatisfy { $0.isWhitespace && !$0.isNewline }
        }
    }

    /// Digits and English or Spanish number words, in document order.
    static func amounts(in text: String) -> [Amount] {
        let text = text.precomposedStringWithCanonicalMapping
        let tokens = numberTokens(in: text)
        var amounts: [Amount] = []
        var index = 0
        while index < tokens.count {
            var start = index
            guard !isPercent(at: index, in: tokens), var amount = readAmount(in: tokens, at: &index) else {
                index += 1
                continue
            }
            // "a million" is one million; a bare "million" may follow "half" or "several".
            if start > 0, tokens[start].continues, let first = amount.run.first, amount.digits == nil,
               let article = ["a": "one", "un": "uno"][tokens[start - 1].word], NumberWords.scales[first] != nil,
               NumberWords.language(of: article) == NumberWords.language(of: first) {
                amount.run.insert(article, at: 0)
                start -= 1
            }
            let previous = start > 0 ? tokens[start - 1].word : nil
            amount.neighbors = [previous, index < tokens.count ? tokens[index].word : nil]
            amount.isExact = !["between", "from", "entre", "desde"].contains(previous)
                && isDelimited(tokens[start].range.lowerBound..<tokens[index - 1].range.upperBound, in: text)
            amounts.append(amount)
        }
        return amounts
    }

    /// "ciento" in "5 por ciento", but not in "lo vendió por ciento veinte euros".
    private static func isPercent(at index: Int, in tokens: [Token]) -> Bool {
        guard tokens[index].word == "ciento", index > 0, tokens[index - 1].word == "por" else { return false }
        let isNumber = { (token: Token) in token.isDigits || NumberWords.language(of: token.word) != nil }
        let startsNumber = index + 1 < tokens.count && tokens[index + 1].continues && isNumber(tokens[index + 1])
        return !startsNumber || (index > 1 && isNumber(tokens[index - 2]))
    }

    /// Reads the longest amount at `index` and moves past it.
    private static func readAmount(in tokens: [Token], at index: inout Int) -> Amount? {
        let first = tokens[index].word
        if tokens[index].isDigits {
            let digits = normalizedDigits(first)
            index += 1
            guard index < tokens.count, tokens[index].continues,
                  let scale = NumberWords.scales[NumberWords.canonical(tokens[index].word)] else {
                return Amount(digits: digits, value: digits)
            }
            index += 1
            return Amount(
                digits: digits, run: [NumberWords.canonical(tokens[index - 1].word)], value: scaling(digits, by: scale))
        }
        guard let language = NumberWords.language(of: first), !["un", "una"].contains(first) else { return nil }
        func isNumber(_ index: Int) -> Bool {
            index < tokens.count && tokens[index].continues && NumberWords.language(of: tokens[index].word) == language
        }
        var run = [NumberWords.canonical(first)]
        index += 1
        while index < tokens.count, let last = run.last {
            let word = tokens[index].word
            let isArticle = ["un", "una"].contains(word) && !["y", "ciento"].contains(last)
            if isNumber(index), !isArticle {
                run.append(NumberWords.canonical(word))
            } else if tokens[index].continues, NumberWords.connectors.contains(word), isNumber(index + 1) {
                if word != "and" || NumberWords.scales[last] == nil { run.append(word) }
            } else {
                break
            }
            index += 1
        }
        return Amount(run: run)
    }

    private static func numberTokens(in text: String) -> [Token] {
        guard let regex = try? NSRegularExpression(pattern: #"\d(?:[\d.,:/]*\d)?|\p{L}+"#) else { return [] }
        var previousEnd = text.startIndex
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            defer { previousEnd = range.upperBound }
            return Token(
                word: NumberWords.folded(text[range]), range: range, gap: text[previousEnd..<range.lowerBound])
        }
    }

    /// "-5", ".5", "$5" and "5%" say more than "five".
    private static func isDelimited(_ range: Range<String.Index>, in text: String) -> Bool {
        let before = text[..<range.lowerBound].last ?? " "
        let after = text[range.upperBound...].first ?? " "
        return (before.isWhitespace || "([\"\u{201C}\u{AB}\u{BF}\u{A1}".contains(before))
            && (after.isWhitespace || ")]\"\u{201D}\u{BB}.,;:!?\u{2026}-\u{2010}\u{2011}".contains(after))
    }

    /// Drops grouping and writes every other mark as a dot, so "1.250,50" is "1250.50",
    /// "10:30" is "10.30" and "12/05/2026" is "12.05.2026".
    private static func normalizedDigits(_ digits: String) -> String {
        func matches(_ pattern: String) -> Bool { digits.range(of: pattern, options: .regularExpression) != nil }
        if matches(#"^[1-9]\d{0,2}([.,])(?:\d{2,3}\1)*\d{3}(?:(?!\1)[.,]\d+)?$"#),
           let separator = digits.first(where: { !$0.isNumber }) {
            return digits.filter { $0 != separator }.replacingOccurrences(of: ",", with: ".")
        }
        let time = #"(?:[01]?\d|2[0-3]):[0-5]\d"#
        let date = #"\d{1,2}/\d{1,2}/(?:\d{2}|\d{4})"#
        guard matches(#"^(?:\d+,\d+|\#(time)|\#(date))$"#) else { return digits }
        return digits.replacingOccurrences(of: "[,:/]", with: ".", options: .regularExpression)
    }

    /// "1.5" by a million is "1500000". "2026 mil" is a year and a number, and Decimal rounds past 38 digits.
    private static func scaling(_ digits: String, by scale: Int) -> String? {
        let whole = scale > 1_000 ? "{1,20}" : "{1,3}"
        guard digits.range(of: #"^\d\#(whole)(?:\.\d{1,8})?$"#, options: .regularExpression) != nil,
              let amount = Decimal(string: digits) else { return nil }
        return "\(amount * Decimal(scale))"
    }
}

private enum NumberWords {
    static let locales = ["en_US", "es_MX"]
    static let connectors: Set<String> = ["and", "y", "or", "o", "u", "to", "a"]
    static let scales = [
        "hundred": 100, "thousand": 1_000, "million": 1_000_000, "billion": 1_000_000_000,
        "mil": 1_000, "millon": 1_000_000
    ]
    private static let vocabularies = locales.map { locale in
        let numbers = Array(0...99) + Array(stride(from: 100, through: 900, by: 100)) + [101] + Array(scales.values)
        return Set(numbers.flatMap { spelling($0, in: locale) }).subtracting(connectors)
    }

    static func language(of word: String) -> Int? {
        vocabularies.firstIndex { $0.contains(canonical(word)) }
    }

    /// Folded words of a number: 35 is "treinta", "y", "cinco".
    static func spelling(_ number: Int, in locale: String) -> [String] {
        let formatter = NumberFormatter()
        formatter.numberStyle = .spellOut
        formatter.locale = Locale(identifier: locale)
        return (formatter.string(from: NSNumber(value: number)) ?? "")
            .split { !$0.isLetter }.map { canonical(folded($0)) }
    }

    static func folded(_ word: Substring) -> String {
        word.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// One form for gender and number: "quinientas", "veintiún" and "millones".
    static func canonical(_ word: String) -> String {
        if word == "millones" { return "millon" }
        if ["un", "una", "veintiun", "veintiuna"].contains(word) { return word.hasPrefix("v") ? "veintiuno" : "uno" }
        return word.hasSuffix("ientas") ? word.dropLast(2) + "os" : word
    }
}
