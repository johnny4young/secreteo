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
        var range: Range<String.Index>
        /// After "between" or "from", the words may hold two amounts.
        var opensRange = false
        /// False next to a sign or symbol.
        var isDelimited = true
        var isIdiom = false
        var neighbors: [String?] = []
        /// "1.500" is a grouped number or a decimal, so once said it is not written out in words.
        var mayBeDecimal = false
        /// The value in words, one per language.
        var spellings: [[String]] = []

        /// False when the words may not be the whole amount.
        var isExact: Bool { !opensRange && isDelimited && !isIdiom }
        var words: [String] { run.filter { !NumberWords.connectors.contains($0) } }
        /// "one", "uno", "ten" and "once" are also ordinary words.
        var isProse: Bool { [["one"], ["uno"], ["ten"], ["once"]].contains(run) }

        /// Digits and words may replace each other only in place and with exactly the same value.
        func isRewritten(as other: Self) -> Bool {
            if digits == other.digits, run == other.run { return true }
            guard isExact, other.isExact, neighbors == other.neighbors else { return false }
            if let value, let otherValue = other.value { return value == otherValue }
            return (other.digits == nil && !mayBeDecimal && spellings.contains(other.run))
                || (digits == nil && other.spellings.contains(run))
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

    private static let numberTokensExpression = try? NSRegularExpression(pattern: #"\d(?:[\d.,:/]*\d)?|\p{L}+"#)
    private static let mayBeDecimalExpression = try? NSRegularExpression(pattern: #"^\d{1,3}[.,]\d{3}$"#)

    /// Digits and English or Spanish number words, in document order.
    static func amounts(in text: String, includeSpellings: Bool = true) -> [Amount] {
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
            // Up to two words may come between, as in "between about one hundred and two thousand".
            amount.opensRange = tokens[..<start].suffix(3).contains {
                ["between", "from", "entre", "desde"].contains($0.word)
            }
            amount.range = tokens[start].range.lowerBound..<tokens[index - 1].range.upperBound
            amount.isDelimited = isDelimited(amount.range, in: text)
            amount.isIdiom = isIdiom(amount)
            if includeSpellings, let number = amount.value.flatMap(Int.init) {
                amount.spellings = NumberWords.spellings(of: number)
            }
            amounts.append(amount)
        }
        return amounts
    }

    /// "at once" is not eleven, "a las 3, mil gracias" is not three thousand, and "twenty first" is an ordinal.
    private static func isIdiom(_ amount: Amount) -> Bool {
        let ordinals = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth"]
        return (amount.run == ["once"] && !["las", "los"].contains(amount.neighbors[0]))
            || (amount.run.last == "mil" && amount.neighbors[1] == "gracias")
            || amount.neighbors[1].map(ordinals.contains) == true
    }

    /// Words that change an amount from a distance: "dos horas y media".
    static func fractionWords(in text: String) -> [String] {
        let fractions: Set<String> = [
            "half", "halves", "third", "thirds", "quarter", "quarters", "medio", "medios", "media", "medias",
            "tercio", "tercios", "cuarto", "cuartos", "pico"
        ]
        return words(in: text).filter(fractions.contains).sorted()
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
        let range = tokens[index].range
        if tokens[index].isDigits {
            let digits = normalizedDigits(first)
            index += 1
            guard index < tokens.count, tokens[index].continues,
                  let scale = NumberWords.scales[NumberWords.canonical(tokens[index].word)] else {
                let mayBeDecimal = mayBeDecimalExpression?.firstMatch(
                    in: first, range: NSRange(location: 0, length: first.utf16.count)) != nil
                return Amount(digits: digits, value: digits, range: range, mayBeDecimal: mayBeDecimal)
            }
            index += 1
            return Amount(
                digits: digits, run: [NumberWords.canonical(tokens[index - 1].word)], value: scaling(first, by: scale),
                range: range)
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
        return Amount(run: run, range: range)
    }

    private static func numberTokens(in text: String) -> [Token] {
        guard let regex = numberTokensExpression else { return [] }
        var previousEnd = text.startIndex
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            defer { previousEnd = range.upperBound }
            return Token(
                word: NumberWords.folded(text[range]), range: range, gap: text[previousEnd..<range.lowerBound])
        }
    }

    /// "-5", "- 5", ".5", "$5" and "5%" say more than "five".
    private static func isDelimited(_ range: Range<String.Index>, in text: String) -> Bool {
        let before = text[..<range.lowerBound].last ?? " "
        let after = text[range.upperBound...].first ?? " "
        let isNegative = text[..<range.lowerBound].last { !$0.isWhitespace }.map("-\u{2212}\u{2013}".contains) == true
        return !isNegative && (before.isWhitespace || "([\"\u{201C}\u{AB}\u{BF}\u{A1}".contains(before))
            && (after.isWhitespace || ")]\"\u{201D}\u{BB}.,;:!?\u{2026}-\u{2010}\u{2011}".contains(after))
    }

    /// What written digits may count; an empty name means nothing.
    private struct Unit {
        /// The currency or percent sign. Clean writes "$" for dollars and for pesos.
        var names: Set = [""]
        var scales: Set = [""]
        var isPrefix = false

        func matches(_ other: Self) -> Bool {
            !names.isDisjoint(with: other.names) && !scales.isDisjoint(with: other.scales)
        }
    }

    private static let unitNames: [(pattern: String, names: Set<String>)] = [
        (#"^[ \t-]*%|^[ \t-]+(?:\p{L}+[ \t]+)?per ?cent\b|^[ \t]+por ciento\b"#, ["%"]),
        // "20 US dollars" and "20 more dollars" are dollars too.
        (#"^[ \t-]+(?:\p{L}+[ \t]+)?(?:dollars?|d[oó]lar(?:es)?|bucks?|USD)\b"#, ["dollar"]),
        (#"^[ \t-]+(?:\p{L}+[ \t]+)?pesos?\b"#, ["peso"]),
        (#"^[ \t-]*€|^[ \t-]+(?:\p{L}+[ \t]+)?(?:euros?|EUR)\b"#, ["€"]),
        // "Ten pounds" may be a weight.
        (#"^[ \t-]+(?:\p{L}+[ \t]+)?(?:pounds?|libras?|GBP)\b"#, ["£", ""])
    ]

    private static func unit(of amount: Amount, in text: String) -> Unit {
        var unit = Unit()
        let symbols: [Character: Set<String>] = ["$": ["dollar", "peso"], "€": ["€"], "£": ["£"]]
        if let names = text[..<amount.range.lowerBound].last(where: { $0 != " " }).flatMap({ symbols[$0] }) {
            unit = Unit(names: names, isPrefix: true)
        }
        var rest = String(text[amount.range.upperBound...].prefix(40))
        let scales = ["mil": "K", "thousand": "K", "million": "M", "millon": "M", "billion": "B"]
        if let scale = amount.run.first.flatMap({ scales[$0] }) {
            // The scale of "2026 mil" is not known.
            unit.scales = amount.value == nil ? ["", scale] : [scale]
        }
        // "5 K", "$5bn" and "401(k)", but "5m" only after a currency.
        let letters = unit.isPrefix ? "[Kk]|[Bb]n?|[Mm][Mmn]?" : "[Kk]|[Bb]n?|MM?"
        if let match = rest.range(
            of: #"^[ \t]?\(?(?:\#(letters))\)?(?![\p{L}\p{N}])"#, options: .regularExpression) {
            unit.scales = Set(rest[match].filter(\.isLetter).prefix(1).map { $0.uppercased() })
            rest.removeSubrange(match)
        }
        if !unit.isPrefix, let name = unitNames.first(where: {
            rest.range(of: $0.pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }) {
            unit.names = name.names
        }
        return unit
    }

    /// Units in `text`, which must be precomposed. In "5 to 10 million dollars" and "$5–10" one unit serves both.
    private static func units(of amounts: [Amount], in text: String) -> [Unit] {
        var units = amounts.map { unit(of: $0, in: text) }
        let joins = zip(amounts, amounts.dropFirst()).map { left, right in
            String(text[left.range.upperBound..<right.range.lowerBound].prefix(24)).range(
                of: #"^\s*(?:[,\x{2013}\x{2014}-]|to|or|and|y|o|u|a|al|hasta)?\s*(?:el|la|los|the)?\s*[$€£]?$"#,
                options: [.regularExpression, .caseInsensitive]) != nil
        }
        for index in joins.indices.reversed() where joins[index] {
            let next = units[index + 1]
            if units[index].names == [""], !next.isPrefix { units[index].names.formUnion(next.names) }
            if units[index].scales == [""] { units[index].scales.formUnion(next.scales) }
        }
        for index in joins.indices where joins[index] && units[index].isPrefix && units[index + 1].names == [""] {
            units[index + 1].names.formUnion(units[index].names)
            units[index + 1].isPrefix = true
        }
        return units
    }

    /// "$20" may become "20 dollars", never "€20" or a bare "20". In words, "twenty dollars" never becomes "twenty euros".
    static func unitsMatch(
        _ before: [Amount], in original: String, _ after: [Amount], in candidate: String
    ) -> Bool {
        let said = Array(zip(before, units(of: before, in: original)))
        return zip(after, units(of: after, in: candidate)).allSatisfy { amount, unit in
            let same = said.filter { $0.0.digits == amount.digits && (amount.digits != nil || $0.0.run == amount.run) }
            return same.isEmpty || same.contains { said in
                said.1.matches(unit) || (amount.digits == nil && (said.1.names.contains("") || unit.names.contains("")))
            }
        }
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

    /// "1.5" by a million is "1500000". No value when the digits may mean something else: the year in "2026 mil",
    /// the time in "10:30 mil", or a "1.234 million" that is either a decimal or a grouped number.
    private static func scaling(_ digits: String, by scale: Int) -> String? {
        let plain = scale > 1_000 ? #"^\d{1,20}(?:[.,]\d{1,2})?$"# : #"^\d{1,3}(?:[.,]\d)?$"#
        guard digits.range(of: plain, options: .regularExpression) != nil,
              let amount = Decimal(string: digits.replacingOccurrences(of: ",", with: ".")) else { return nil }
        return "\(amount * Decimal(scale))"
    }
}

enum NumberWords {
    private static let formatterLock = NSLock()
    static let formatters = ["en_US", "es_MX"].map { identifier in
        let formatter = NumberFormatter()
        formatter.numberStyle = .spellOut
        formatter.locale = Locale(identifier: identifier)
        return formatter
    }
    /// Single-word numbers that spell a complete value on their own (avoids ICU formatter calls in hot loops).
    private static let singleWordNumbers: Set<String> = Set(values.keys.filter { word in
        let whole = NSDecimalNumber(decimal: value(of: [word])).intValue
        return formatters.contains { spelling(whole, with: $0) == [word] }
    })
    static let connectors: Set<String> = ["and", "y", "or", "o", "u", "to", "a"]
    static let scales = [
        "hundred": 100, "thousand": 1_000, "million": 1_000_000, "billion": 1_000_000_000,
        "trillion": 1_000_000_000_000, "mil": 1_000, "millon": 1_000_000, "billon": 1_000_000_000_000,
        "trillon": 1_000_000_000_000_000_000
    ]
    private static let vocabularies = formatters.map { formatter in
        let numbers = Array(0...99) + Array(stride(from: 100, through: 900, by: 100)) + [101] + Array(scales.values)
        return Set(numbers.flatMap { spelling($0, with: formatter) }).subtracting(connectors)
    }

    /// What each word is worth on its own: "seven", "treinta", "mil".
    static let values = formatters.reduce(into: scales.merging(["ciento": 100]) { $1 }) { values, formatter in
        for number in Array(0...99) + Array(stride(from: 100, through: 900, by: 100)) {
            let words = spelling(number, with: formatter)
            if words.count == 1 { values[words[0]] = number }
        }
    }

    /// What the words add up to: "dos mil quinientos" is 2500 and "cinco mil millones" is 5000000000.
    static func value(of run: [String]) -> Decimal {
        var total: Decimal = 0
        var current: Decimal = 0
        for word in run {
            if word == "hundred" {
                current = max(current, 1) * 100
            } else if let scale = scales[word].map({ Decimal($0) }) {
                let scaled = total < scale ? total : 0
                total += max(scaled + current, 1) * scale - scaled
                current = 0
            } else {
                current += Decimal(values[word] ?? 0)
            }
        }
        return total + current
    }

    /// The amounts a run holds: one for "two hundred" or "fifteen hundred", two for "one or two", three for a
    /// "two three five" read out digit by digit.
    static func parts(of run: [String]) -> [Decimal] {
        if isOneNumber(run) { return [value(of: run)] }
        for separators in [["or", "o", "u", "to", "a"], ["and", "y"]] where run.contains(where: separators.contains) {
            return run.split(whereSeparator: separators.contains).flatMap { parts(of: Array($0)) }
        }
        return run.map { value(of: [$0]) }
    }

    /// Whether the words spell exactly one number: "dos mil quinientos" does, "two three five" does not.
    static func isOneNumber(_ run: [String]) -> Bool {
        if run.count == 1 { return singleWordNumbers.contains(run[0]) }
        if run.count == 2 && run[1] == "hundred" { return true }
        let whole = NSDecimalNumber(decimal: value(of: run)).intValue
        // NumberFormatter is not thread-safe across concurrent Swift Testing or dictation tasks.
        formatterLock.lock()
        defer { formatterLock.unlock() }
        return formatters.contains { spelling(whole, with: $0) == run }
    }

    static func spellings(of number: Int) -> [[String]] {
        formatterLock.lock()
        defer { formatterLock.unlock() }
        return formatters.map { spelling(number, with: $0) }
    }

    static func language(of word: String) -> Int? {
        vocabularies.firstIndex { $0.contains(canonical(word)) }
    }

    /// Folded words of a number: 35 is "treinta", "y", "cinco".
    static func spelling(_ number: Int, with formatter: NumberFormatter) -> [String] {
        (formatter.string(from: NSNumber(value: number)) ?? "")
            .split { !$0.isLetter }.map { canonical(folded($0)) }
    }

    static func folded(_ word: Substring) -> String {
        word.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// One form for gender and number: "quinientas", "veintiún" and "millones".
    static func canonical(_ word: String) -> String {
        if word.hasSuffix("llones") { return String(word.dropLast(2)) }
        if ["un", "una", "veintiun", "veintiuna"].contains(word) { return word.hasPrefix("v") ? "veintiuno" : "uno" }
        return word.hasSuffix("ientas") ? word.dropLast(2) + "os" : word
    }
}
