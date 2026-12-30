import Foundation

/// Spoken amounts with an explicit unit: "twenty dollars and fifty cents" becomes "$20.50" and "treinta y cinco por
/// ciento" becomes "35%". A bare number, a range, or a unit with another meaning ("ten pounds") stays as heard.
enum DictationSpokenQuantities {
    typealias Edit = (range: Range<String.Index>, replacement: String)
    typealias Amount = DictationPolishFidelity.Amount

    static let maximumBytes = 65_536

    /// A number read from one or two amounts: "three point five million" is 3.5 by 1,000,000.
    private struct Number {
        /// Digits the recognizer wrote, kept with their own marks.
        var written: String?
        var mantissa: Decimal
        var fractionDigits = 0
        var scale: Decimal = 1
        var last: Int

        var value: Decimal { mantissa * scale }
    }

    private static let unitExpression = try? NSRegularExpression(
        pattern: #"(?<![ \t])(?:(?<percent>[ \t]+(?:percent|per cent|por ciento))"#
            + #"|(?:[ \t]+de)?[ \t]+(?:(?<dollar>dollars|d[oó]lares|pesos)|(?<euro>euros)"#
            + #"|(?<sterling>British pounds|pounds sterling|libras esterlinas)|(?<pound>pounds|libras))"#
            // "Pesos mexicanos" are not the dollars that "$" suggests.
            + #"(?![ \t]+(?:canadian|australian|canadienses|australianos|mexicanos|colombianos|argentinos|chilenos"#
            + #"|uruguayos|dominicanos|cubanos)\b)"#
            + #"|(?:[ \t]+de)?[ \t]+(?<rate>tokens|requests|queries|operations|frames|peticiones|solicitudes|consultas"#
            + #"|operaciones|cuadros)[ \t]+(?:per|por)[ \t]+(?<period>second|minute|minuto|hour|hora"#
            // "Por segundo año" is an ordinal.
            + #"|segundo(?![ \t]+(?:a[nñ]o|d[ií]a|mes|trimestre|semestre|fin|turno|intento|\p{L}+[ \t]+"#
            + #"(?:consecutiv|seguid)[oa])\b))"#
            + #"|(?:[ \t]+(?<letter>(?-i:[KMB])))?(?:[ \t]+de)?[ \t]+(?<noun>param(?:eter)?s|par[aá]metros|tokens"#
            + #"|embeddings))(?![\p{L}\p{N}_]|-\p{L}|[ \t]+(?:and a half|y medi[oa])\b)"#,
        options: [.caseInsensitive])
    private static let centsExpression = try? NSRegularExpression(
        pattern: #"[ \t]+(?:(?<cents>cents?|centavos?|c[eé]ntimos?)|(?<pence>pence|peniques))(?![\p{L}\p{N}_])"#,
        options: [.caseInsensitive])
    private static let codeExpression = try? NSRegularExpression(pattern: #"```[\s\S]*?```|`[^`\n]+`"#)
    private static let writtenNumberExpression = try? NSRegularExpression(
        pattern: #"^(?:\d+|\d{1,3}(?:[.,]\d{3})+)(?:[.,]\d+)?$"#)
    private static let decimalMarks: Set<String> = ["point", "punto", "coma"]
    /// Between two numbers, any of these makes a range, a list or a longer number.
    private static let joiners = decimalMarks.union([
        "and", "or", "nor", "to", "through", "y", "o", "u", "ni", "a", "al", "hasta"
    ])
    /// With these the second number is still part of the range: "two, maybe three hundred".
    private static let hedges = joiners.union([
        "maybe", "perhaps", "possibly", "probably", "even", "up", "about", "around", "like", "say", "almost", "nearly",
        "rather", "quiz\u{E1}", "quiz\u{E1}s", "tal", "vez", "incluso", "casi", "unos", "unas", "mejor", "digamos",
        "posiblemente", "probablemente", "no", "s\u{E9}",
        // "Dos con cinco" and "zero dot five" are decimals nobody asked to write.
        "con", "dot"
    ])
    /// Right before a number, these say it is not the whole amount.
    private static let partials: Set<String> = ["half", "quarter", "third", "medio", "media", "cuarto", "oh"]
    /// Before a bare "mil" these are the real count: "treinta y tantos mil".
    private static let vagueCount = #"^(?:\p{L}*(?:tant[oa]s|pico|algo)|(?:cuant|vari|much|poc|algun|cient)[oa]s"#
        + #"|bastantes|equis|[nx])$"#
    private static let letters: [Decimal: String] = [1_000: "K", 1_000_000: "M", 1_000_000_000: "B"]

    static func applying(to rawText: String, excluding: (String) -> [Range<String.Index>] = { _ in [] }) -> String {
        guard rawText.utf8.count <= maximumBytes else { return rawText }
        let text = rawText.precomposedStringWithCanonicalMapping
        let edits = edits(in: text)
        guard !edits.isEmpty else { return rawText }
        return replacing(edits, in: text, excluding: excluding(text) + codeSpans(in: text)) ?? rawText
    }

    /// Nil when every edit touches an excluded range.
    static func replacing(_ edits: [Edit], in text: String, excluding: [Range<String.Index>]) -> String? {
        let kept = edits.filter { edit in !excluding.contains { $0.overlaps(edit.range) } }
        guard !kept.isEmpty else { return nil }
        var result = text
        for edit in kept.reversed() { result.replaceSubrange(edit.range, with: edit.replacement) }
        return result
    }

    static func codeSpans(in text: String) -> [Range<String.Index>] {
        (codeExpression?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? [])
            .compactMap { Range($0.range, in: text) }
    }

    /// Edits in document order; `text` must be precomposed.
    static func edits(in text: String) -> [Edit] {
        guard let unitExpression,
              unitExpression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        else { return [] }
        let amounts = DictationPolishFidelity.amounts(in: text, includeSpellings: false)
        var edits: [Edit] = []
        var index = 0
        while index < amounts.count {
            guard let number = number(at: index, of: amounts, in: text),
                  let unit = match(unitExpression, at: amounts[number.last].range.upperBound, in: text),
                  // After the unit, because it costs several searches and most numbers have no unit.
                  startsHere(index, of: amounts, in: text),
                  isSpoken(amounts[index], in: unit),
                  let written = written(number, unit: unit, amounts: amounts, in: text) else {
                index += 1
                continue
            }
            // Neither number of "tres por ciento veinte" is safe to write alone.
            guard written.next > number.last + 1 || !continues(after: unit, at: written.next, of: amounts, in: text)
            else {
                index = written.next + 1
                continue
            }
            edits.append((amounts[index].range.lowerBound..<written.end, written.text))
            index = written.next
        }
        return edits
    }

    // MARK: - Reading

    /// False for the end of a range, a list or a longer number.
    private static func startsHere(_ index: Int, of amounts: [Amount], in text: String) -> Bool {
        let amount = amounts[index]
        let previous = amount.neighbors[0] ?? ""
        // "Between one hundred and two thousand" holds two numbers that read as one.
        let joinsRange = amount.opensRange && contains(#"\b(?:and|y)\b"#, in: text[amount.range])
        let isVague = amount.run.first == "mil" && contains(vagueCount, in: previous[...])
        // "Point five" is not five, but "at this point five dollars" is.
        let isDecimal = contains(
            #"(?<!\b(?:at|en|hasta)[ \t](?:this|that|some|este|ese)[ \t])\b(?:point|punto|coma)[ \t]+$"#,
            in: text[..<amount.range.lowerBound].suffix(32))
        guard !joinsRange, !isVague, !isDecimal, !partials.contains(previous) else { return false }
        guard index > 0 else { return true }
        let words = gap(before: index, of: amounts, in: text).split { " \t,".contains($0) }.map(String.init)
        return !hedges.isSuperset(of: words)
    }

    /// Whether the next number may belong to this one: "twenty dollars fifty.", "tres por ciento veinte".
    private static func continues(
        after unit: Match, at index: Int, of amounts: [Amount], in text: String
    ) -> Bool {
        guard index < amounts.count else { return false }
        let between = text[unit.end..<amounts[index].range.lowerBound]
        guard between.utf8.count <= 16 else { return false }
        let connector = between.trimmingCharacters(in: .whitespaces).lowercased()
        if connector.isEmpty, unit["percent"]?.lowercased().hasSuffix("ciento") == true { return true }
        if endsClause(at: amounts[index], in: text) {
            return ["", "con"].contains(connector) || joiners.contains(connector)
        }
        return connector == "con" && unit["percent"] == nil && (value(of: amounts[index]) ?? 0) >= 10
    }

    private static func value(of amount: Amount) -> Decimal? {
        amount.digits.flatMap { Decimal(string: $0) } ?? NumberWords.exactValue(of: amount.run)
    }

    private static func endsClause(at amount: Amount, in text: String) -> Bool {
        let follower = text[amount.range.upperBound...].first { $0 != " " && $0 != "\t" }
        return follower.map(".,;:!?)\n".contains) ?? true
    }

    private static func number(at index: Int, of amounts: [Amount], in text: String) -> Number? {
        let amount = amounts[index]
        guard amount.isDelimited else { return nil }
        let next = index + 1 < amounts.count && amounts[index + 1].isDelimited ? amounts[index + 1] : nil
        let nextGap = next.map { _ in gap(before: index + 1, of: amounts, in: text) }

        if let digits = amount.digits {
            guard let written = text[amount.range].split(whereSeparator: \.isWhitespace).first,
                  written.count <= 20,
                  let writtenNumberExpression,
                  writtenNumberExpression.firstMatch(
                      in: String(written), range: NSRange(location: 0, length: written.utf16.count)) != nil,
                  let mantissa = Decimal(string: digits) else { return nil }
            var number = Number(written: String(written), mantissa: mantissa, last: index)
            guard let word = amount.run.first else { return number }
            // Without a value the digits may be a year or a grouped number: "2026 mil".
            guard amount.value != nil, let scale = NumberWords.scales[word] else { return nil }
            number.scale = Decimal(scale)
            if word == "mil", nextGap?.isEmpty == true, next?.digits == nil, next?.run == ["millon"] {
                number.scale *= 1_000_000
                number.last += 1
            }
            return letters[number.scale] == nil ? nil : number
        }
        guard let whole = NumberWords.exactValue(of: amount.run) else { return nil }
        if let next, let nextGap, decimalMarks.contains(nextGap) {
            let (digits, scale) = splittingScale(next.run)
            guard next.digits == nil, whole < 1_000, let fraction = fractionDigits(digits),
                  let mantissa = Decimal(string: "\(whole).\(fraction)") else { return nil }
            return Number(mantissa: mantissa, fractionDigits: fraction.count, scale: scale, last: index + 1)
        }
        let scale = splittingScale(amount.run).scale
        return Number(mantissa: whole / scale, scale: scale, last: index)
    }

    /// The words between two amounts, without spaces and commas.
    private static func gap(before index: Int, of amounts: [Amount], in text: String) -> String {
        let gap = text[amounts[index - 1].range.upperBound..<amounts[index].range.lowerBound]
        // Longer gaps are never a joiner.
        guard gap.utf8.count <= 40 else { return "…" }
        return gap.trimmingCharacters(in: CharacterSet(charactersIn: " \t,")).lowercased()
    }

    /// The digits after "point": "zero five" is "05" and "twenty-five" is "25".
    private static func fractionDigits(_ run: [String]) -> String? {
        let digits = run.compactMap { NumberWords.exactValue(of: [$0]) }
        if !digits.isEmpty, digits.count == run.count, digits.count <= 6, digits.allSatisfy({ $0 < 10 }) {
            return digits.map { "\($0)" }.joined()
        }
        guard let value = NumberWords.exactValue(of: run), value >= 10, value < 100 else { return nil }
        return "\(value)"
    }

    /// "seis mil millones" is "seis" by 1,000,000,000.
    private static func splittingScale(_ run: [String]) -> (rest: [String], scale: Decimal) {
        let words = run.reversed().prefix { NumberWords.scales[$0, default: 0] >= 1_000 }
        return (run.dropLast(words.count), words.isEmpty ? 1 : NumberWords.value(of: words.reversed()))
    }

    /// "Ten" is a verb in Spanish and "once" an adverb in English, so the unit has to be in their language.
    private static func isSpoken(_ amount: Amount, in unit: Match) -> Bool {
        let isSpanish = contains(#"d[oó]lares|pesos|libras|ciento|par[aá]metros"#, in: unit.text[...])
        if amount.run == ["once"] { return isSpanish }
        return !amount.isIdiom && !(amount.run == ["ten"] && isSpanish)
    }

    // MARK: - Writing

    private static func written(
        _ number: Number, unit: Match, amounts: [Amount], in text: String
    ) -> (text: String, end: String.Index, next: Int)? {
        let next = number.last + 1
        if unit["percent"] != nil { return (plain(number) + "%", unit.end, next) }
        if let name = unit["rate"], let period = unit["period"]?.lowercased() {
            let short = period.hasPrefix("h") ? "h" : period.hasPrefix("m") ? "min" : "s"
            return ("\(plain(number)) \(name)/\(short)", unit.end, next)
        }
        if let noun = unit["noun"] {
            return magnitude(number, letter: unit["letter"]).map { ("\($0) \(noun)", unit.end, next) }
        }
        let isPound = unit["pound"] != nil || unit["sterling"] != nil
        let symbol = isPound ? "£" : unit["euro"] != nil ? "€" : "$"
        if let cents = cents(at: next, after: unit.end, of: amounts, isPound: isPound, in: text) {
            guard number.fractionDigits == 0, number.written?.allSatisfy(\.isNumber) ?? true else { return nil }
            return ("\(symbol)\(plain(number)).\(cents.digits)", cents.end, next + 1)
        }
        // "Ten pounds" is usually a weight.
        guard unit["pound"] == nil, number.fractionDigits <= 2 else { return nil }
        let isShort = number.scale == 1 && number.written.map { contains(#"^\d+[.,]\d$"#, in: $0[...]) } == true
        if number.fractionDigits > 0, number.scale == 1 {
            return (symbol + formatted(number.value, fraction: 2...2), unit.end, next)
        }
        return (symbol + plain(number) + (isShort ? "0" : ""), unit.end, next)
    }

    /// "and fifty cents", "fifty pence", or "con cincuenta" when nothing follows it.
    private static func cents(
        at index: Int, after end: String.Index, of amounts: [Amount], isPound: Bool, in text: String
    ) -> (digits: String, end: String.Index)? {
        guard let centsExpression, index < amounts.count else { return nil }
        let amount = amounts[index]
        let between = text[end..<amount.range.lowerBound]
        guard between.utf8.count <= 16, amount.isDelimited,
              let value = value(of: amount),
              amount.digits == nil || amount.run.isEmpty,
              value >= 1, value < 100, let whole = Int("\(value)") else { return nil }
        let connector = between.trimmingCharacters(in: .whitespaces).lowercased()
        let digits = whole < 10 ? "0\(whole)" : "\(whole)"
        if let unit = match(centsExpression, at: amount.range.upperBound, in: text) {
            guard ["and", "con", "y", ""].contains(connector), (unit["pence"] != nil) == isPound else { return nil }
            return (digits, unit.end)
        }
        guard connector == "con", !isPound, endsClause(at: amount, in: text) else { return nil }
        return (digits, amount.range.upperBound)
    }

    private static func plain(_ number: Number) -> String {
        if number.scale == 1, let written = number.written { return written }
        return formatted(number.value, fraction: number.scale == 1 ? number.fractionDigits...6 : 0...6)
    }

    /// "600M" or "0.6B", with the speaker's own scale; nil for a number said without one.
    private static func magnitude(_ number: Number, letter: String?) -> String? {
        if let letter { return number.scale == 1 ? plain(number) + letter : nil }
        guard let name = letters[number.scale] else { return nil }
        if let written = number.written { return written + name }
        // "Mil quinientos millones" is 1.5B, not 1,500M.
        if number.mantissa >= 1_000, let larger = letters[number.scale * 1_000] {
            let mantissa = number.mantissa / 1_000
            let short = formatted(mantissa, fraction: 0...6)
            return short.count <= 6 ? short + larger : nil
        }
        return formatted(number.mantissa, fraction: number.fractionDigits...6) + name
    }

    private static func formatted(_ value: Decimal, fraction: ClosedRange<Int>) -> String {
        value.formatted(.number.locale(Locale(identifier: "en_US")).precision(.fractionLength(fraction)))
    }

    // MARK: - Matching

    private struct Match {
        let result: NSTextCheckingResult
        let source: String
        let end: String.Index

        var text: String { Range(result.range, in: source).map { String(source[$0]) } ?? "" }

        subscript(_ name: String) -> String? {
            Range(result.range(withName: name), in: source).map { String(source[$0]) }
        }
    }

    private static func contains(_ pattern: String, in text: Substring) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func match(_ expression: NSRegularExpression, at start: String.Index, in text: String) -> Match? {
        // Bound the bridged slice to one unit phrase plus lookbehind/lookahead to stay O(1) per amount.
        let windowStart = start > text.startIndex ? text.index(before: start) : start
        let windowEnd = text.index(start, offsetBy: 96, limitedBy: text.endIndex) ?? text.endIndex
        let slice = String(text[windowStart..<windowEnd])
        let anchorOffset = text.utf16.distance(from: windowStart, to: start)
        let searchRange = NSRange(location: anchorOffset, length: slice.utf16.count - anchorOffset)
        guard let result = expression.firstMatch(in: slice, options: .anchored, range: searchRange) else {
            return nil
        }
        let end = text.utf16.index(start, offsetBy: result.range.length)
        return Match(result: result, source: slice, end: end)
    }
}

private extension NumberWords {
    /// What a run is worth when it is one whole number.
    static func exactValue(of run: [String]) -> Decimal? {
        // "Billón" is a million millions in Spanish and is often said for the English billion.
        guard !run.isEmpty, !run.contains(where: ["billon", "trillon", "trillion"].contains), isOneNumber(run)
        else { return nil }
        return value(of: run)
    }
}
