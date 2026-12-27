import Foundation

/// Deterministic bilingual formatter for spoken currencies, percentages, technical magnitudes,
/// and rates. Runs in Clean mode and optionally on Polish candidates.
enum DictationSpokenQuantities {
    static let maxUTF8Bytes = 65_536

    private struct Match {
        let range: Range<String.Index>
        let replacement: String
        let nextTokenIndex: Int
    }

    private struct CurrencySpec {
        let symbol: String
        let afterNounIndex: Int
        let isSpanish: Bool
        let trailingSuffix: String
        let allowsCents: Bool
        let isPounds: Bool
    }

    private static let protectedExpression: NSRegularExpression? = {
        // Anchored with negative lookbehinds and possessive quantifiers to guarantee linear O(N) matching.
        let pattern =
            #"```[\s\S]*?```|`[^`\n]++`"#
            + #"|(?:https?://|www\.)[^\s]++"#
            + #"|(?<![\w.+-])[\w.+-]++@[\w-]++(?:\.[\w-]++)+"#
            + #"|(?<![\w@])@\.?[\p{L}\p{N}_+-]++(?:(?:/\.?|\.)[\p{L}\p{N}_+-]++)*"#
            + #"|(?<![\w@])#[\p{L}\p{N}_]++"#
            + #"|(?<![\p{L}\p{N}_./~-])(?:~|\.\.?|[\p{L}\p{N}_-]++)?(?:/[\p{L}\p{N}_.-]++){2,}"#
            + #"|(?<![\p{L}\p{N}_./~-])(?:~|\.\.?)/[\p{L}\p{N}_.-]++"#
            + #"|(?<!\S)/[\p{L}\p{N}_.-]++"#
            + #"|(?<![\p{L}\p{N}_-])[\p{L}\p{N}_-]++/(?:[\p{L}\p{N}_-]++\.)+[\p{L}\p{N}_-]++"#
        return try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }()

    private static let spanishPesoQualifiers: Set<String> = [
        "mexicano", "mexicanos", "colombiano", "colombianos", "argentino", "argentinos",
        "chileno", "chilenos", "uruguayo", "uruguayos"
    ]

    private static let spanishBareCentsConnectors: Set<String> = [
        "y", "pero", "porque", "para", "en", "si", "que"
    ]

    private static let techMagnitudeNouns: Set<String> = [
        "parameters", "parameter", "parametros", "parametro", "params",
        "tokens", "token", "requests", "request", "solicitudes", "solicitud",
        "peticiones", "peticion", "users", "user", "usuarios", "usuario",
        "rows", "row", "filas", "fila", "records", "record", "registros", "registro",
        "events", "event", "eventos", "evento", "queries", "query", "consultas", "consulta",
        "messages", "message", "mensajes", "mensaje", "downloads", "download", "descargas", "descarga",
        "views", "view", "vistas", "vista", "files", "file", "archivos", "archivo",
        "lines", "line", "lineas", "linea", "items", "item", "elementos", "elemento",
        "samples", "sample", "muestras", "muestra", "vectors", "vector", "vectores",
        "embeddings", "embedding", "connections", "connection", "conexiones", "conexion",
        "ops", "operations", "operaciones", "calls", "llamadas", "jobs", "tareas",
        "frames", "cuadros", "chars", "characters", "caracteres", "words", "palabras",
        "bytes", "nodes", "nodos", "edges", "aristas", "transactions", "transacciones",
        "packets", "paquetes"
    ]

    private static let rateUnits: Set<String> = [
        "requests", "request", "tokens", "token", "solicitudes", "solicitud",
        "peticiones", "peticion", "queries", "query", "consultas", "consulta",
        "ops", "operations", "operaciones", "events", "event", "eventos", "evento",
        "messages", "message", "mensajes", "mensaje", "calls", "llamadas",
        "frames", "cuadros", "samples", "muestras", "jobs", "transactions", "transacciones",
        "packets", "paquetes", "words", "palabras", "characters", "caracteres"
    ]

    private static let ratePeriodSuffix: [String: String] = [
        "second": "s", "segundo": "s",
        "minute": "min", "minuto": "min",
        "hour": "h", "hora": "h"
    ]

    static func applying(
        to rawText: String,
        claimed: (String) -> Bool = { _ in false },
        excludedRanges: [Range<String.Index>] = []
    ) -> String {
        var unusedLiterals: [Range<String.Index>] = []
        return applying(to: rawText, claimed: claimed, excludedRanges: excludedRanges, shifting: &unusedLiterals)
    }

    static func applying(
        to rawText: String,
        claimed: (String) -> Bool = { _ in false },
        excludedRanges: [Range<String.Index>] = [],
        shifting literalRanges: inout [Range<String.Index>]
    ) -> String {
        guard !rawText.isEmpty, rawText.utf8.count <= maxUTF8Bytes else { return rawText }
        let text = rawText.precomposedStringWithCanonicalMapping
        let mappedExclusions = DictationCleanCommands.mapRanges(excludedRanges, from: rawText, to: text)
        var shiftedLiterals = DictationCleanCommands.mapRanges(literalRanges, from: rawText, to: text)
        let protected = protectedRanges(in: text) + mappedExclusions + shiftedLiterals
        let tokens = tokenize(text)
        guard !tokens.isEmpty else { return rawText }

        let skipped = rangeAndAlternativeSkippedIndices(in: tokens, text: text)
        let matches = collectMatches(
            in: text, tokens: tokens, protected: protected, skipped: skipped, claimed: claimed)
        guard !matches.isEmpty else { return rawText }

        let utf16Edits = matches.map { (NSRange($0.range, in: text), $0.replacement) }
        var output = text
        for (nsRange, replacement) in utf16Edits.reversed() {
            guard let range = Range(nsRange, in: output) else { continue }
            DictationCleanCommands.replace(
                range, with: replacement, in: &output, shifting: &shiftedLiterals)
        }
        literalRanges = shiftedLiterals
        return output
    }

    private static let anchoredWindowBytes = 256

    /// Returns the end index of a quantity match starting at `start` in `text`, or nil.
    static func anchoredMatchEnd(
        at start: String.Index, in text: String, claimed: (String) -> Bool
    ) -> String.Index? {
        guard !text.isEmpty, text.utf8.count <= maxUTF8Bytes,
              canStartNumber(at: start, in: text),
              !hasBlockedPrefixAtStart(of: start, in: text) else { return nil }
        let windowEnd = boundedWindowEnd(from: start, in: text, maxUTF8: anchoredWindowBytes)
        let window = String(text[start..<windowEnd])
        let tokens = tokenize(window)
        guard let first = tokens.first, first.range.lowerBound == window.startIndex else { return nil }
        let skipped = rangeAndAlternativeSkippedIndices(in: tokens, text: window)
        guard !skipped.contains(0) else { return nil }
        guard let match = matchQuantity(at: 0, in: tokens, text: window, claimed: claimed) else { return nil }
        let consumedUTF16 = match.range.upperBound.utf16Offset(in: window)
        let targetUTF16 = start.utf16Offset(in: text) + consumedUTF16
        guard targetUTF16 <= text.utf16.count else { return nil }
        return String.Index(utf16Offset: targetUTF16, in: text)
    }

    private static func collectMatches(
        in text: String, tokens: [QuantityToken],
        protected: [Range<String.Index>], skipped: Set<Int>,
        claimed: (String) -> Bool
    ) -> [Match] {
        var matches: [Match] = []
        var index = 0
        while index < tokens.count {
            if skipped.contains(index) {
                index += 1
                continue
            }
            if let number = parseNumber(at: index, in: tokens, text: text) {
                if let match = matchQuantity(for: number, in: tokens, text: text, claimed: claimed),
                   !protected.contains(where: { $0.overlaps(match.range) }) {
                    matches.append(match)
                    index = match.nextTokenIndex
                } else {
                    index += 1
                }
            } else {
                index = endOfRejectedNumberRun(from: index, in: tokens)
            }
        }
        return matches
    }

    private static func matchQuantity(
        at start: Int, in tokens: [QuantityToken], text: String, claimed: (String) -> Bool
    ) -> Match? {
        guard let number = parseNumber(at: start, in: tokens, text: text) else { return nil }
        return matchQuantity(for: number, in: tokens, text: text, claimed: claimed)
    }

    private static func matchQuantity(
        for number: ParsedNumber, in tokens: [QuantityToken], text: String, claimed: (String) -> Bool
    ) -> Match? {
        if hasTrailingFractionSuffix(at: number.endIndex, in: tokens) { return nil }

        let candidate = matchPercent(number, in: tokens, text: text)
            ?? matchCurrency(number, in: tokens, text: text)
            ?? matchRate(number, in: tokens, text: text)
            ?? matchTechMagnitude(number, in: tokens, text: text)

        guard let candidate else { return nil }
        guard !claimed(String(text[candidate.range])) else { return nil }
        return candidate
    }

    private static func hasTrailingFractionSuffix(at index: Int, in tokens: [QuantityToken]) -> Bool {
        guard index + 1 < tokens.count, tokens[index].spaceContinues,
              tokens[index + 1].spaceContinues else { return false }
        let first = tokens[index].folded
        let second = tokens[index + 1].folded
        if first == "y", second == "medio" || second == "media" { return true }
        if first == "and", second == "a", index + 2 < tokens.count,
           tokens[index + 2].spaceContinues, tokens[index + 2].folded == "half" {
            return true
        }
        return false
    }

    // MARK: - Percentages

    private static func matchPercent(
        _ number: ParsedNumber, in tokens: [QuantityToken], text: String
    ) -> Match? {
        let idx = number.endIndex
        guard idx < tokens.count, tokens[idx].spaceContinues else { return nil }
        let endToken: Int
        if tokens[idx].folded == "percent" {
            endToken = idx + 1
        } else if (tokens[idx].folded == "por" && idx + 1 < tokens.count
                   && tokens[idx + 1].spaceContinues && tokens[idx + 1].folded == "ciento")
                    || (tokens[idx].folded == "per" && idx + 1 < tokens.count
                        && tokens[idx + 1].spaceContinues && tokens[idx + 1].folded == "cent") {
            endToken = idx + 2
        } else {
            return nil
        }
        let formatted = formatPlainNumber(number) + "%"
        let range = tokens[number.startIndex].range.lowerBound..<tokens[endToken - 1].range.upperBound
        return Match(range: range, replacement: formatted, nextTokenIndex: endToken)
    }

    // MARK: - Currencies

    private static func matchCurrency(
        _ number: ParsedNumber, in tokens: [QuantityToken], text: String
    ) -> Match? {
        guard let spec = parseCurrencyNoun(for: number, in: tokens) else { return nil }
        var endIndex = spec.afterNounIndex
        var cents: Int?
        if spec.allowsCents, !number.hasDecimalPart {
            if let parsedCents = parseTrailingCents(
                at: endIndex, in: tokens, text: text, isSpanish: spec.isSpanish, isPounds: spec.isPounds) {
                cents = parsedCents.cents
                endIndex = parsedCents.endIndex
            } else if spec.isPounds && !spec.trailingSuffix.hasPrefix("qualified") {
                return nil
            }
        } else if spec.isPounds && !spec.trailingSuffix.hasPrefix("qualified") {
            return nil
        }

        let suffix = spec.trailingSuffix.hasPrefix("qualified:")
            ? String(spec.trailingSuffix.dropFirst("qualified:".count))
            : ""
        if spec.symbol == "$", tokens[spec.afterNounIndex - 1].folded == "peso",
           cents == nil, suffix.isEmpty {
            return nil
        }
        let formatted = formatCurrency(number, symbol: spec.symbol, cents: cents) + suffix
        let range = tokens[number.startIndex].range.lowerBound..<tokens[endIndex - 1].range.upperBound
        return Match(range: range, replacement: formatted, nextTokenIndex: endIndex)
    }

    private static func parseCurrencyNoun(
        for number: ParsedNumber, in tokens: [QuantityToken]
    ) -> CurrencySpec? {
        var idx = number.endIndex
        guard idx < tokens.count, tokens[idx].spaceContinues else { return nil }
        if number.scale == .mega || number.scale == .giga, tokens[idx].folded == "de" {
            idx += 1
            guard idx < tokens.count, tokens[idx].spaceContinues else { return nil }
        }
        let word = tokens[idx].folded
        if ["dollar", "dollars", "dolar", "dolares"].contains(word) {
            let spanish = word.hasPrefix("dolar")
            return CurrencySpec(
                symbol: "$", afterNounIndex: idx + 1, isSpanish: spanish,
                trailingSuffix: "", allowsCents: true, isPounds: false)
        }
        if word == "pesos" {
            return CurrencySpec(
                symbol: "$", afterNounIndex: idx + 1, isSpanish: true,
                trailingSuffix: "", allowsCents: true, isPounds: false)
        }
        if word == "peso" {
            var qualifier = ""
            var after = idx + 1
            if after < tokens.count, tokens[after].spaceContinues,
               spanishPesoQualifiers.contains(tokens[after].folded) {
                qualifier = "qualified: \(tokens[after].raw)"
                after += 1
            }
            return CurrencySpec(
                symbol: "$", afterNounIndex: after, isSpanish: true,
                trailingSuffix: qualifier, allowsCents: qualifier.isEmpty, isPounds: false)
        }
        if word == "euro" || word == "euros" {
            return CurrencySpec(
                symbol: "\u{20AC}", afterNounIndex: idx + 1, isSpanish: number.isSpanish,
                trailingSuffix: "", allowsCents: true, isPounds: false)
        }
        return parsePoundNoun(at: idx, in: tokens)
    }

    private static func parsePoundNoun(at idx: Int, in tokens: [QuantityToken]) -> CurrencySpec? {
        let word = tokens[idx].folded
        if word == "british", idx + 1 < tokens.count, tokens[idx + 1].spaceContinues,
           ["pound", "pounds"].contains(tokens[idx + 1].folded) {
            return CurrencySpec(
                symbol: "\u{A3}", afterNounIndex: idx + 2, isSpanish: false,
                trailingSuffix: "qualified:", allowsCents: true, isPounds: true)
        }
        if word == "pound" || word == "pounds" {
            if idx + 1 < tokens.count, tokens[idx + 1].spaceContinues,
               tokens[idx + 1].folded == "sterling" {
                return CurrencySpec(
                    symbol: "\u{A3}", afterNounIndex: idx + 2, isSpanish: false,
                    trailingSuffix: "qualified:", allowsCents: true, isPounds: true)
            }
            return CurrencySpec(
                symbol: "\u{A3}", afterNounIndex: idx + 1, isSpanish: false,
                trailingSuffix: "", allowsCents: true, isPounds: true)
        }
        if word == "libra" || word == "libras", idx + 1 < tokens.count, tokens[idx + 1].spaceContinues,
           ["esterlina", "esterlinas"].contains(tokens[idx + 1].folded) {
            return CurrencySpec(
                symbol: "\u{A3}", afterNounIndex: idx + 2, isSpanish: true,
                trailingSuffix: "qualified:", allowsCents: true, isPounds: true)
        }
        return nil
    }

    private static func parseTrailingCents(
        at start: Int, in tokens: [QuantityToken], text: String, isSpanish: Bool, isPounds: Bool
    ) -> (cents: Int, endIndex: Int)? {
        guard start < tokens.count, tokens[start].spaceContinues else { return nil }
        var cursor = start
        let connector = tokens[cursor].folded
        let hasCon = connector == "con"
        let hasAndOrY = connector == "and" || connector == "y"
        if hasCon || hasAndOrY {
            cursor += 1
            guard cursor < tokens.count, tokens[cursor].spaceContinues else { return nil }
        } else if !isPounds {
            return nil
        }

        guard let (cents, afterCents) = parseSmallInteger(
            at: cursor, in: tokens, spanish: isSpanish || hasCon || connector == "y") else { return nil }
        let explicitUnits: Set<String> = isPounds
            ? ["pence", "p", "penique", "peniques"]
            : ["cent", "cents", "centavo", "centavos", "centimo", "centimos"]
        if afterCents < tokens.count, tokens[afterCents].spaceContinues,
           explicitUnits.contains(tokens[afterCents].folded) {
            return (cents, afterCents + 1)
        }
        // Only Spanish "con <cents>" allows omitting the cents word, under a strict follower guard.
        guard hasCon, !isPounds else { return nil }
        guard passesSpanishBareCentsFollowerGuard(after: afterCents - 1, in: tokens, text: text) else { return nil }
        return (cents, afterCents)
    }

    private static func passesSpanishBareCentsFollowerGuard(
        after lastCentsIndex: Int, in tokens: [QuantityToken], text: String
    ) -> Bool {
        let endPos = tokens[lastCentsIndex].range.upperBound
        let nextIndex = lastCentsIndex + 1
        if nextIndex >= tokens.count { return true }
        let gap = text[endPos..<tokens[nextIndex].range.lowerBound]
        if gap.contains(where: { ".,;:!?)]\n\"\u{201D}".contains($0) }) { return true }
        guard tokens[nextIndex].spaceContinues else { return false }
        let follower = tokens[nextIndex].folded
        return spanishBareCentsConnectors.contains(follower)
    }

    // MARK: - Technical Magnitudes & Rates

    private static func matchRate(
        _ number: ParsedNumber, in tokens: [QuantityToken], text: String
    ) -> Match? {
        let unitIdx = number.endIndex
        guard unitIdx + 2 < tokens.count,
              tokens[unitIdx].spaceContinues,
              tokens[unitIdx + 1].spaceContinues,
              tokens[unitIdx + 2].spaceContinues,
              rateUnits.contains(tokens[unitIdx].folded),
              tokens[unitIdx + 1].folded == "per" || tokens[unitIdx + 1].folded == "por",
              let period = ratePeriodSuffix[tokens[unitIdx + 2].folded] else { return nil }
        let numText = number.scale != nil ? formatMagnitudeNumber(number) : formatPlainNumber(number)
        let replacement = "\(numText) \(tokens[unitIdx].raw)/\(period)"
        let range = tokens[number.startIndex].range.lowerBound..<tokens[unitIdx + 2].range.upperBound
        return Match(range: range, replacement: replacement, nextTokenIndex: unitIdx + 3)
    }

    private static func matchTechMagnitude(
        _ number: ParsedNumber, in tokens: [QuantityToken], text: String
    ) -> Match? {
        var idx = number.endIndex
        guard idx < tokens.count, tokens[idx].spaceContinues else { return nil }

        // Explicit letter shorthand: "cero punto seis B parámetros" -> "0.6B parámetros".
        if number.scale == nil, let explicitScale = explicitScaleLetter(tokens[idx].raw) {
            var nounIdx = idx + 1
            guard nounIdx < tokens.count, tokens[nounIdx].spaceContinues else { return nil }
            if tokens[nounIdx].folded == "de" {
                nounIdx += 1
                guard nounIdx < tokens.count, tokens[nounIdx].spaceContinues else { return nil }
            }
            guard techMagnitudeNouns.contains(tokens[nounIdx].folded) else { return nil }
            let replacement = "\(formatPlainNumber(number))\(explicitScale.rawValue) \(tokens[nounIdx].raw)"
            let range = tokens[number.startIndex].range.lowerBound..<tokens[nounIdx].range.upperBound
            return Match(range: range, replacement: replacement, nextTokenIndex: nounIdx + 1)
        }

        guard number.scale != nil else { return nil }
        if tokens[idx].folded == "de" {
            idx += 1
            guard idx < tokens.count, tokens[idx].spaceContinues else { return nil }
        }
        guard techMagnitudeNouns.contains(tokens[idx].folded) else { return nil }
        let replacement = "\(formatMagnitudeNumber(number)) \(tokens[idx].raw)"
        let range = tokens[number.startIndex].range.lowerBound..<tokens[idx].range.upperBound
        return Match(range: range, replacement: replacement, nextTokenIndex: idx + 1)
    }

    private static func explicitScaleLetter(_ raw: String) -> ScaleSuffix? {
        switch raw {
        case "K": .kilo
        case "M": .mega
        case "B": .giga
        default: nil
        }
    }
}

private extension DictationSpokenQuantities {
    // MARK: - Formatting Helpers

    static func formatCurrency(_ number: ParsedNumber, symbol: String, cents: Int?) -> String {
        if let cents {
            let integer = groupedIntegerString(from: number.value)
            let paddedCents = cents < 10 ? "0\(cents)" : "\(cents)"
            return "\(symbol)\(integer).\(paddedCents)"
        }
        if number.scale == nil, number.hasDecimalPart, let frac = number.fractionalDigits {
            let intPart = integerPartString(from: number.value)
            let padded = frac.count == 1 ? frac + "0" : frac
            return "\(symbol)\(insertCommas(intPart)).\(padded)"
        }
        return "\(symbol)\(formatDecimalValue(number.value, padCurrencyCents: true))"
    }

    static func formatPlainNumber(_ number: ParsedNumber) -> String {
        if number.scale == nil, number.hasDecimalPart, let frac = number.fractionalDigits {
            let intPart = integerPartString(from: number.value)
            return "\(insertCommas(intPart)).\(frac)"
        }
        return formatDecimalValue(number.value, padCurrencyCents: false)
    }

    static func formatMagnitudeNumber(_ number: ParsedNumber) -> String {
        guard let scale = number.scale else { return formatPlainNumber(number) }
        let scaled = number.value / scale.divisor
        if let short = formatUpToTwoDecimals(scaled) {
            return "\(short)\(scale.rawValue)"
        }
        return formatDecimalValue(number.value, padCurrencyCents: false)
    }
    static func formatDecimalValue(_ value: Decimal, padCurrencyCents: Bool) -> String {
        let str = NSDecimalNumber(decimal: value).stringValue
        guard let dot = str.firstIndex(of: ".") else { return insertCommas(str) }
        let intPart = insertCommas(String(str[..<dot]))
        var frac = String(str[str.index(after: dot)...])
        while frac.last == "0" { frac.removeLast() }
        guard !frac.isEmpty else { return intPart }
        if padCurrencyCents, frac.count == 1 { frac.append("0") }
        return "\(intPart).\(frac)"
    }

    static func boundedWindowEnd(from start: String.Index, in text: String, maxUTF8: Int) -> String.Index {
        var cursor = start
        var bytes = 0
        while cursor < text.endIndex, !text[cursor].isNewline, bytes < maxUTF8 {
            bytes += text[cursor].utf8.count
            cursor = text.index(after: cursor)
        }
        while cursor < text.endIndex, !text[cursor].isWhitespace {
            cursor = text.index(after: cursor)
        }
        return cursor
    }
    static func formatUpToTwoDecimals(_ value: Decimal) -> String? {
        let hundredths = value * Decimal(100)
        var rounded = Decimal()
        var copy = hundredths
        NSDecimalRound(&rounded, &copy, 0, .plain)
        guard rounded == hundredths else { return nil }
        let str = NSDecimalNumber(decimal: value).stringValue
        if !str.contains(".") { return insertCommas(str) }
        let parts = str.split(separator: ".", maxSplits: 1)
        let intPart = insertCommas(String(parts[0]))
        var frac = String(parts[1])
        while frac.last == "0" { frac.removeLast() }
        return frac.isEmpty ? intPart : "\(intPart).\(frac)"
    }

    static func groupedIntegerString(from value: Decimal) -> String {
        insertCommas(integerPartString(from: value))
    }

    static func integerPartString(from value: Decimal) -> String {
        var truncated = Decimal()
        var copy = value
        NSDecimalRound(&truncated, &copy, 0, .down)
        return NSDecimalNumber(decimal: truncated).stringValue
    }

    static func insertCommas(_ digits: String) -> String {
        guard digits.count > 3 else { return digits }
        var result = ""
        for (offset, char) in digits.reversed().enumerated() {
            if offset > 0, offset.isMultiple(of: 3) { result.append(",") }
            result.append(char)
        }
        return String(result.reversed())
    }

    static func protectedRanges(in text: String) -> [Range<String.Index>] {
        guard let protectedExpression else { return [] }
        return protectedExpression.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text) }
    }
}
