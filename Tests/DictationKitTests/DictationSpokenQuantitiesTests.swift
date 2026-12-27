import Foundation
import Testing
@testable import DictationKit

struct DictationSpokenQuantitiesTests {
    private static let lexicon = DictationLexicon { word, spanish in
        let english: Set<String> = [
            "the", "and", "or", "for", "from", "to", "between", "at", "in", "on", "of",
            "dollar", "dollars", "cent", "cents", "euro", "euros", "pound", "pounds",
            "percent", "parameters", "tokens", "requests", "second", "minute", "hour",
            "budget", "discount", "half", "several", "about", "people"
        ]
        let spanishWords: Set<String> = [
            "el", "la", "los", "las", "un", "una", "de", "del", "en", "con", "por", "para",
            "entre", "desde", "hasta", "pero", "porque", "si", "que", "personas", "descuento",
            "presupuesto", "libras", "peso", "pesos", "euros", "ciento", "segundo", "minuto",
            "hora", "medio", "media", "varios"
        ]
        return spanish ? spanishWords.contains(word.lowercased()) : english.contains(word.lowercased())
    }

    private func clean(
        _ text: String,
        replacements: [DictationReplacement] = [],
        removeFillers: Bool = false,
        spokenCommands: Bool = true,
        preservesCodeTokens: Bool = false
    ) -> String {
        DictationTextRules.apply(
            text,
            replacements: replacements,
            removeFillers: removeFillers,
            spokenCommands: spokenCommands,
            preservesCodeTokens: preservesCodeTokens,
            lexicon: Self.lexicon)
    }

    // MARK: - Currencies

    @Test
    func formatsEnglishAndSpanishDollarAmounts() {
        #expect(clean("twenty dollars") == "$20")
        #expect(clean("twenty dollars and fifty cents") == "$20.50")
        #expect(clean("one dollar and five cents") == "$1.05")
        #expect(clean("a budget of twenty dollars") == "a budget of $20")
        #expect(clean("veinte d\u{F3}lares") == "$20")
        #expect(clean("veinte d\u{F3}lares con cincuenta") == "$20.50")
        #expect(clean("veinte d\u{F3}lares con cincuenta centavos") == "$20.50")
        #expect(clean("un d\u{F3}lar con cinco centavos") == "$1.05")
        #expect(clean("un presupuesto de veinte d\u{F3}lares") == "un presupuesto de $20")
        #expect(clean("veinte d\u{F3}lares con cincuenta, y seguimos") == "$20.50, y seguimos")
        #expect(clean("veinte d\u{F3}lares con cincuenta porque urge") == "$20.50 porque urge")
    }

    @Test
    func formatsLargeSpokenCurrenciesWithCommaGrouping() {
        #expect(clean("one million dollars") == "$1,000,000")
        #expect(clean("un mill\u{F3}n de d\u{F3}lares") == "$1,000,000")
        #expect(clean("dos millones de pesos") == "$2,000,000")
        #expect(clean("cincuenta mil pesos") == "$50,000")
        #expect(clean("cien euros") == "\u{20AC}100")
        #expect(clean("ciento veinte euros") == "\u{20AC}120")
        #expect(clean("1,000,000 dollars") == "$1,000,000")
    }

    @Test
    func formatsEurosPoundsAndQualifiedPesosWithProseGuards() {
        #expect(clean("fifty euros and twenty cents") == "\u{20AC}50.20")
        #expect(clean("ten British pounds") == "\u{A3}10")
        #expect(clean("ten pounds sterling") == "\u{A3}10")
        #expect(clean("diez libras esterlinas") == "\u{A3}10")
        #expect(clean("ten pounds and fifty pence") == "\u{A3}10.50")
        #expect(clean("ten pounds fifty p") == "\u{A3}10.50")
        #expect(clean("un peso mexicano") == "$1 mexicano")
        #expect(clean("un peso con cincuenta centavos") == "$1.50")
        // Bare weight and unqualified singular peso stay untouched.
        #expect(clean("ten pounds") == "ten pounds")
        #expect(clean("diez libras") == "diez libras")
        #expect(clean("un peso") == "un peso")
        #expect(clean("cargar un peso grande") == "cargar un peso grande")
    }

    @Test
    func handlesHybridDecimalCurrenciesWithoutAbsorbingSecondCents() {
        #expect(clean("20.50 d\u{F3}lares") == "$20.50")
        #expect(clean("20,50 euros") == "\u{20AC}20.50")
        #expect(clean("20.50 d\u{F3}lares con cincuenta") == "$20.50 con cincuenta")
        // Already prefixed currency stays untouched.
        #expect(clean("$20 dollars") == "$20 dollars")
    }

    // MARK: - Percentages & Decimals

    @Test
    func formatsBilingualPercentagesAndExactDecimals() {
        #expect(clean("thirty-five percent") == "35%")
        #expect(clean("thirty five per cent") == "35%")
        #expect(clean("treinta y cinco por ciento") == "35%")
        #expect(clean("un descuento de treinta y cinco por ciento") == "un descuento de 35%")
        #expect(clean("tres punto cero cinco por ciento") == "3.05%")
        #expect(clean("tres punto veinticinco por ciento") == "3.25%")
        #expect(clean("three point twenty-five percent") == "3.25%")
        #expect(clean("three point zero five percent") == "3.05%")
        #expect(clean("12.5 percent") == "12.5%")
        #expect(clean("12,5 por ciento") == "12.5%")
    }

    // MARK: - Technical Magnitudes & Rates

    @Test
    func formatsTechnicalMagnitudesAndRates() {
        #expect(clean("six hundred million parameters") == "600M parameters")
        #expect(clean("zero point six billion parameters") == "0.6B parameters")
        #expect(clean("0.6 billion parameters") == "0.6B parameters")
        #expect(clean("seis mil millones de par\u{E1}metros") == "6B par\u{E1}metros")
        #expect(clean("cero punto seis B par\u{E1}metros") == "0.6B par\u{E1}metros")
        #expect(clean("two thousand tokens") == "2K tokens")
        #expect(clean("dos mil quinientos tokens") == "2.5K tokens")
        #expect(clean("ten requests per second") == "10 requests/s")
        #expect(clean("cien tokens por segundo") == "100 tokens/s")
        #expect(clean("sesenta solicitudes por minuto") == "60 solicitudes/min")
        #expect(clean("veinte peticiones por hora") == "20 peticiones/h")
    }

    // MARK: - Prose Guards, Ambiguous Separators, Ranges, NFD, Protected Spans, Bounds

    @Test
    func leavesAmbiguousSpanishBillonAndUnlabelledCentsUntouched() {
        // Spanish long-scale billón is ambiguous with English billion.
        #expect(clean("un bill\u{F3}n de par\u{E1}metros") == "un bill\u{F3}n de par\u{E1}metros")
        #expect(clean("dos billones de d\u{F3}lares") == "dos billones de d\u{F3}lares")
        // Spanish bare cents follower guard and English explicit cents requirement.
        #expect(clean("veinte d\u{F3}lares con cincuenta personas") == "$20 con cincuenta personas")
        #expect(clean("veinte d\u{F3}lares con cincuenta por ciento de descuento")
            == "$20 con 50% de descuento")
        #expect(clean("twenty dollars and fifty euros") == "$20 and \u{20AC}50")
    }

    @Test
    func leavesAmbiguousThreeDigitSeparatorsAndMalformedNumbersUntouched() {
        #expect(clean("1.500 d\u{F3}lares") == "1.500 d\u{F3}lares")
        #expect(clean("1,500 dollars") == "1,500 dollars")
        #expect(clean("1.234 millones de pesos") == "1.234 millones de pesos")
        #expect(clean("10:30 dollars") == "10:30 dollars")
        #expect(clean("12/05/2026 dollars") == "12/05/2026 dollars")
        #expect(clean("1.2.3 percent") == "1.2.3 percent")
        #expect(clean("half a million dollars") == "half a million dollars")
        #expect(clean("lo vendi\u{F3} por ciento veinte euros") == "lo vendi\u{F3} por \u{20AC}120")
    }

    @Test
    func skipsPairedRangesAndAlternatives() {
        #expect(clean("between twenty and thirty dollars") == "between twenty and thirty dollars")
        #expect(clean("entre veinte y treinta d\u{F3}lares") == "entre veinte y treinta d\u{F3}lares")
        #expect(clean("de veinte a treinta por ciento") == "de veinte a treinta por ciento")
        #expect(clean("from twenty to thirty percent") == "from twenty to thirty percent")
        #expect(clean("two or three hundred dollars") == "two or three hundred dollars")
        #expect(clean("10-20 dollars") == "10-20 dollars")
    }

    @Test
    func respectsProtectedSpansNFDLiteralModeUserTriggersAndInputBound() {
        // Inline code, fenced code, URLs, emails, paths, mentions, tags stay untouched.
        #expect(clean("use `twenty dollars` here") == "use `twenty dollars` here")
        #expect(clean("```\ntwenty dollars\n```") == "```\ntwenty dollars\n```")
        // Decomposed NFD accents format cleanly.
        let nfd = "veinte do\u{0301}lares y seis mil millones de para\u{0301}metros"
        #expect(clean(nfd) == "$20 y 6B par\u{E1}metros")
        // Literal mode is a complete no-op.
        #expect(clean("twenty dollars and fifty cents", spokenCommands: false) == "twenty dollars and fifty cents")
        // User replacement triggers take priority.
        let replaced = clean(
            "twenty dollars",
            replacements: [DictationReplacement(trigger: "twenty dollars", replacement: "20 USD")])
        #expect(replaced == "20 USD")
        // > 65,536-byte input bound returns untouched.
        let huge = String(repeating: "a ", count: 33_000) + "twenty dollars"
        #expect(clean(huge) == huge)
    }

    @Test
    func handlesBetweenCompoundsApproximatorsRejectedRunsAndYearGuards() {
        // #1: English between X and Y with hundred/thousand/approximator.
        #expect(clean("between one hundred and two thousand dollars")
            == "between one hundred and two thousand dollars")
        #expect(clean("between one hundred and fifty dollars") == "between one hundred and fifty dollars")
        #expect(clean("between one thousand and two thousand dollars")
            == "between one thousand and two thousand dollars")
        #expect(clean("between one hundred and two hundred dollars")
            == "between one hundred and two hundred dollars")
        #expect(clean("between about twenty and thirty dollars")
            == "between about twenty and thirty dollars")
        #expect(clean("entre unos veinte y treinta d\u{F3}lares")
            == "entre unos veinte y treinta d\u{F3}lares")

        // #2: Spanish mil <N> millones and rejected compound/prefixed runs never format trailing suffix.
        #expect(clean("mil quinientos millones de par\u{E1}metros") == "1.5B par\u{E1}metros")
        #expect(clean("dos mil quinientos millones de d\u{F3}lares") == "$2,500,000,000")
        #expect(clean("half a hundred and fifty dollars") == "half a hundred and fifty dollars")
        #expect(clean("-treinta y cinco por ciento") == "-treinta y cinco por ciento")
        #expect(clean("1.500 mil pesos") == "1.500 mil pesos")

        // #3: Years and already-grouped integers never multiply by mil/thousand/million.
        #expect(clean("en 2026 mil usuarios usaron la app") != "en 2,026K usuarios usaron la app")
        #expect(clean("en 2026 mil d\u{F3}lares") != "en $2,026,000")
        #expect(clean("1,000,000 million dollars") == "1,000,000 million dollars")

        // #4: "oh" only counts as 0 after "point", never standalone.
        #expect(clean("oh dollars") == "oh dollars")
        #expect(clean("oh percent") == "oh percent")
        #expect(clean("oh or ten dollars") == "oh or $10")
        #expect(clean("three point oh five percent") == "3.05%")

        // #5: Digit euros + Spanish "y <cents>".
        #expect(clean("50 euros y veinte c\u{E9}ntimos") == "\u{20AC}50.20")

        // #14: Scaled decimals preserve fractional part instead of truncating.
        #expect(clean("one point zero zero zero five thousand dollars") == "$1,000.50")
        #expect(clean("one point zero zero zero five thousand percent") == "1,000.5%")
        #expect(clean("one point two three four five thousand tokens") == "1,234.5 tokens")
    }

    @Test
    func protectedSpanMaskingStaysLinearOnLongWordRuns() {
        // #10: Guard against quadratic backtracking on long word runs without "@" or "/".
        let payload = String(repeating: "a", count: 8_000) + " twenty dollars"
        let clock = ContinuousClock()
        let start = clock.now
        let formatted = clean(payload)
        let elapsed = start.duration(to: clock.now)
        #expect(formatted.hasSuffix(" $20"))
        #expect(elapsed < .milliseconds(500), "Quantity masking must stay O(N); took \(elapsed)")
    }
}
