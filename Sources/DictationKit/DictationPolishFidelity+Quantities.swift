import Foundation

/// Amounts compared across English and Spanish by what they are worth, not by how they are written.
extension DictationPolishFidelity {
    struct Quantity {
        /// What it may mean: "tres y media" is 3.5 or half past three. Empty when nothing can match it.
        let readings: Set<String>
        /// A word that may not be a number needs no counterpart.
        var isOptional = false
        var isDate = false
    }

    static func quantitiesMatch(_ before: [Quantity], _ after: [Quantity]) -> Bool {
        var before = before
        var after = after
        // The surest pairs first, so an ambiguous word never takes the counterpart of a real amount.
        let pairings: [(Quantity, Quantity) -> Bool] = [
            { $0.isDate && $1.isDate }, { !$0.isOptional && !$1.isOptional }, { _, _ in true }
        ]
        for mayPair in pairings {
            before.removeAll { amount in
                guard let index = after.firstIndex(where: {
                    mayPair(amount, $0) && !amount.readings.isDisjoint(with: $0.readings)
                }) else { return false }
                after.remove(at: index)
                return true
            }
        }
        return (before + after).allSatisfy(\.isOptional)
    }

    /// `isOriginal` marks the user's own text, which may write numbers the Mexican or the Spanish way.
    static func quantities(in text: String, isSpanish: Bool, isOriginal: Bool = false) -> [Quantity] {
        // Before the case is folded, because "5M" is five million and "5m" is not.
        let text = text.precomposedStringWithCanonicalMapping
            .replacingOccurrences(of: #"(\d)[kK]\b"#, with: "$1 thousand", options: .regularExpression)
            .replacingOccurrences(of: #"(\d)M\b"#, with: "$1 million", options: .regularExpression)
            .replacingOccurrences(of: #"(\d)(?:B|[Bb]n)\b"#, with: "$1 billion", options: .regularExpression)
        var reader = QuantityReader(rest: NumberWords.folded(text[...]))
        reader.take(/\bmil gracias\b/) { _ in Quantity(readings: ["1000"], isOptional: true) }
        reader.takeDates()
        reader.takeTimesAndFractions()
        reader.takeDigits(isSpanish: isSpanish, isOriginal: isOriginal)
        // The article of "una o dos horas" counts, as "one or two hours" does.
        let rest = reader.rest.replacing(/\buna?( (?:o|u|a) )(\p{L}+)/) { match in
            NumberWords.values[String(match.2)] == nil ? String(match.0) : "uno\(match.1)\(match.2)"
        }
        return reader.found + amounts(in: rest).flatMap { amount -> [Quantity] in
            // "ten" is a verb in Spanish and "once" an adverb in English; a bare "millones" has no count.
            guard let first = amount.run.first, NumberWords.language(of: first) == (isSpanish ? 1 : 0),
                  amount.run.count > 1 || NumberWords.scales[first, default: 0] < 1_000_000 else { return [] }
            let isOptional = [["one"], ["uno"]].contains(amount.run)
            return NumberWords.parts(of: amount.run).map { Quantity(readings: ["\($0)"], isOptional: isOptional) }
        }
    }
}

/// Takes quantities out of folded text, the most specific forms first.
private struct QuantityReader {
    typealias Quantity = DictationPolishFidelity.Quantity

    var rest: String
    var found: [Quantity] = []

    mutating func take<Output>(_ regex: Regex<Output>, _ read: (Output) -> Quantity?) {
        let text = rest
        rest = text.replacing(regex) { match in
            guard let quantity = read(match.output) else { return String(text[match.range]) }
            found.append(quantity)
            return " ; "
        }
    }

    /// "July fourth", "the twenty-first of May" and "primero de mayo". Any other "twenty-first" may go uncounted.
    mutating func takeDates() {
        func date(_ month: Substring, _ day: Int?) -> Quantity? {
            guard let day, Self.months.contains(String(month)) else { return nil }
            // "You may first" is not a date.
            return Quantity(readings: ["\(day)"], isOptional: month == "may", isDate: true)
        }
        take(/\b(\p{L}+) (?:the )?(?:(twenty|thirty)[ \-])?(\p{L}+(?:st|nd|rd|th))\b/) {
            date($0.1, Self.ordinal($0.3, tens: $0.2))
        }
        take(/\b(?:(twenty|thirty)[ \-])?(\p{L}+(?:st|nd|rd|th)) of (\p{L}+)\b/) {
            date($0.3, Self.ordinal($0.2, tens: $0.1))
        }
        take(/\b(\p{L}+im[oa] )?primer[oa]? (?:de )?(\p{L}+)\b/) { $0.1 == nil ? date($0.2, 1) : nil }
        take(/\b(twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety)[ \-](\p{L}+(?:st|nd|rd|th))\b/) {
            guard let value = Self.ordinal($0.2, tens: $0.1), let tens = Self.number($0.1) else { return nil }
            return Quantity(readings: ["\(value)", "\(tens)"], isOptional: true)
        }
    }

    mutating func takeTimesAndFractions() {
        take(/\b(half past|quarter past|quarter to|cuarto para las?) (\w+)/) {
            Self.time($0.2, ["half past": 30, "quarter past": 15][$0.1] ?? -15)
        }
        take(/\ba la una\b(?! (?:y|menos) )/) { _ in
            Self.time("1", 0).map { Quantity(readings: $0.readings, isOptional: true) }
        }
        take(/\b(\w+) menos cuarto\b/) { Self.time($0.1, -15) }
        take(/\b(\w+) (?:y|and a) (half|medi[oa]|quarter|cuarto)\b(?: (hundred|thousand|\p{L}*illi?on(?:es)?)\b)?/) {
            Self.fraction($0.1, $0.2, unit: $0.3)
        }
        take(/\b(\w+) (\p{L}+) (?:y|and a) (half|medi[oa]|quarter|cuarto)\b/) {
            Self.fraction($0.1, $0.3, unit: $0.2)
        }
        take(/\b(?:half(?: an?)?|medi[oa]) (thousand|\p{L}*illi?on(?:es)?)\b/) {
            guard let scale = NumberWords.scales[NumberWords.canonical(String($0.1))] else { return nil }
            return Quantity(readings: ["\(Decimal(scale) / 2)"])
        }
        take(/\b(\w+)(?:[:.]([0-5]\d))? ?[ap]\.? ?m\b/) { Self.time($0.1, $0.2.flatMap { Int($0) } ?? 0) }
    }

    mutating func takeDigits(isSpanish: Bool, isOriginal: Bool) {
        rest = rest.replacing(/\b\d{1,3}(?:[ \u{A0}\u{202F}]\d{3})+\b/) { $0.output.filter(\.isNumber) }
        take(/(\d(?:[\d.,:\/]*\d)?)((?:[ \-](?:hundred|thousand|mil|(?:m|b|tr)ill(?:ion|on|ones))\b)*)/) {
            let scale = $0.2.split { !$0.isLetter }.map { NumberWords.canonical(String($0)) }
            return Quantity(readings: Self.readings(
                of: $0.1, scale: scale.isEmpty ? 1 : NumberWords.value(of: scale),
                isSpanish: isSpanish, isOriginal: isOriginal))
        }
    }

    /// Each mark is read one way. In English a comma groups and a dot is decimal. In Spanish either mark before three
    /// digits groups, except the comma of "2,125 millones": decimal in a translation, unclear in the user's own text.
    private static func readings(
        of digits: Substring, scale: Decimal, isSpanish: Bool, isOriginal: Bool
    ) -> Set<String> {
        if let clock = digits.wholeMatch(of: /(\d{1,2}):(\d{2})/), let time = time(clock.1, Int(clock.2) ?? 0) {
            return time.readings
        }
        // English and Spanish order the day and the month differently.
        let parts = digits.split(separator: "/")
        if parts.count == 3 { return [parts.sorted().joined(separator: "/")] }
        let number: String
        if isSpanish, scale != 1, digits.wholeMatch(of: /\d{1,3},\d{3}/) != nil {
            if isOriginal { return [] }
            number = String(digits.map { $0 == "," ? "." : $0 })
        } else if isSpanish || !digits.contains("."),
                  digits.wholeMatch(of: /\d+|[1-9]\d{0,2}(?:(?:,\d{3})+|(?:\.\d{3})+)/) != nil {
            number = digits.filter(\.isNumber)
        } else if let decimal = digits.wholeMatch(
            of: /(\d+|\d{1,3}(?:,\d{3})+)\.(\d+)|(\d+|\d{1,3}(?:\.\d{3})+),(\d+)/), isSpanish || decimal.1 != nil {
            let whole = decimal.1 ?? decimal.3 ?? ""
            number = "\(whole.filter(\.isNumber)).\(decimal.2 ?? decimal.4 ?? "")"
        } else {
            number = ""
        }
        // Versions and very long numbers have to stay as written.
        guard number.count <= 30, let value = Decimal(string: number) else { return ["\(digits) x \(scale)"] }
        var readings: Set = ["\(value * scale)"]
        if scale == 1, let clock = digits.wholeMatch(of: /([1-9]|1[0-2])\.([0-5]\d)/),
           let time = time(clock.1, Int(clock.2) ?? 0) {
            readings.formUnion(time.readings)
        }
        return readings
    }

    /// A time on a 12-hour clock; a whole hour may also be written as its number.
    private static func time(_ hour: Substring, _ minutes: Int) -> Quantity? {
        guard let hour = number(hour), (0...24).contains(hour) else { return nil }
        let clock = (hour * 60 + minutes + 720) % 720
        let isWhole = clock.isMultiple(of: 60)
        let short = clock < 60 ? 12 : clock / 60
        return Quantity(readings: isWhole ? ["t\(clock)", "\(short)", "\(short + 12)"] : ["t\(clock)"])
    }

    /// "dos horas y media" is 2.5, and "dos y media" may also be half past two.
    private static func fraction(_ whole: Substring, _ part: Substring, unit: Substring?) -> Quantity? {
        guard let whole = number(whole), whole < 100 else { return nil }
        let isQuarter = ["quarter", "cuarto"].contains(part)
        let scale = unit.flatMap { NumberWords.scales[NumberWords.canonical(String($0))] }
        let value = Decimal(whole * 4 + (isQuarter ? 1 : 2)) / 4 * Decimal(scale ?? 1)
        let clock = scale == nil ? time("\(whole)", isQuarter ? 15 : 30)?.readings : nil
        return Quantity(readings: Set(["\(value)"]).union(clock ?? []))
    }

    private static func number(_ word: Substring) -> Int? {
        Int(word) ?? (["a", "an"].contains(word) ? 1 : NumberWords.values[NumberWords.canonical(String(word))])
    }

    private static func ordinal(_ word: Substring, tens: Substring?) -> Int? {
        let irregular = [
            "first": 1, "second": 2, "third": 3, "fifth": 5, "eighth": 8, "ninth": 9, "twelfth": 12
        ]
        let stem = word.hasSuffix("tieth") ? word.dropLast(4) + "y" : word.dropLast(2)
        guard let day = irregular[String(word)] ?? NumberWords.values[String(stem)] else { return nil }
        return day + (tens.flatMap(number) ?? 0)
    }

    private static let months = Set(["en_US", "es_MX"].flatMap { identifier in
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: identifier)
        return formatter.monthSymbols + formatter.shortMonthSymbols
    }
    .map { NumberWords.folded($0[...]).filter(\.isLetter) })
}
