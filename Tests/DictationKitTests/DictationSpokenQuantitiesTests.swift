import Foundation
import Testing
@testable import DictationKit

struct DictationSpokenQuantitiesTests {
    struct Case: Sendable {
        let spoken: String
        let written: String

        init(_ spoken: String, _ written: String) {
            self.spoken = spoken
            self.written = written
        }
    }

    private func clean(
        _ text: String, replacements: [DictationReplacement] = [], spokenCommands: Bool = true
    ) -> String {
        DictationTextRules.apply(
            text, replacements: replacements, removeFillers: false, spokenCommands: spokenCommands,
            lexicon: DictationLexicon { _, _ in true })
    }

    @Test(arguments: [
        Case("twenty dollars", "$20"),
        Case("it costs twenty dollars and fifty cents today", "it costs $20.50 today"),
        Case("ten dollars and five cents.", "$10.05."),
        Case("veinte dólares con cincuenta", "$20.50"),
        Case("veinte dólares con cincuenta, y seguimos", "$20.50, y seguimos"),
        Case("cuesta veinte dólares con cincuenta centavos", "cuesta $20.50"),
        Case("Cincuenta mil pesos", "$50,000"),
        Case("dos millones de pesos", "$2,000,000"),
        Case("un millón de dólares", "$1,000,000"),
        Case("a hundred dollars", "$100"),
        Case("three point five million dollars", "$3,500,000"),
        Case("cien euros", "€100"),
        Case("ciento cincuenta euros", "€150"),
        Case("cuesta once dólares", "cuesta $11"),
        Case("twenty British pounds", "£20"),
        Case("ten pounds sterling", "£10"),
        Case("diez libras esterlinas", "£10"),
        Case("ten pounds fifty pence", "£10.50"),
        Case("five dollars fifty cents", "$5.50"),
        Case("five dollars and one cent", "$5.01"),
        Case("cuesta mil dólares", "cuesta $1,000"),
        Case("At this point, twenty dollars", "At this point, $20"),
        Case("twenty dollars and two beers", "$20 and two beers"),
        Case("veinte dólares, diez personas", "$20, diez personas"),
        Case("twenty dollars and fifty euros", "$20 and €50"),
        Case("veinte dólares y diez euros", "$20 y €10")
    ])
    func formatsCurrencies(_ item: Case) {
        #expect(clean(item.spoken) == item.written)
    }

    @Test(arguments: [
        Case("thirty-five percent", "35%"),
        Case("treinta y cinco por ciento", "35%"),
        Case("un descuento de treinta y cinco por ciento", "un descuento de 35%"),
        Case("tres punto cinco por ciento", "3.5%"),
        Case("tres coma cinco por ciento", "3.5%"),
        Case("three point zero five percent", "3.05%"),
        Case("three point twenty-five percent", "3.25%"),
        Case("six hundred million parameters", "600M parameters"),
        Case("zero point six billion parameters", "0.6B parameters"),
        Case("seis mil millones de parámetros", "6B parámetros"),
        Case("mil quinientos millones de parámetros", "1.5B parámetros"),
        Case("cero punto seis B parámetros", "0.6B parámetros"),
        Case("two hundred thousand tokens", "200K tokens"),
        Case("cien tokens por segundo", "100 tokens/s"),
        Case("cien tokens por segundo en mi Mac", "100 tokens/s en mi Mac"),
        Case("two thousand requests per minute", "2,000 requests/min")
    ])
    func formatsPercentagesMagnitudesAndRates(_ item: Case) {
        #expect(clean(item.spoken) == item.written)
    }

    /// Digits a recognizer already wrote keep their marks, so a doubtful "1.500" never changes value.
    @Test(arguments: [
        Case("20 dollars and 50 cents", "$20.50"),
        Case("20.5 dollars", "$20.50"),
        Case("20,50 euros", "€20,50"),
        Case("1.500 dólares", "$1.500"),
        Case("1,500 dollars", "$1,500"),
        Case("12,5 por ciento", "12,5%"),
        Case("0.6 billion parameters", "0.6B parameters"),
        Case("6 mil millones de parámetros", "6B parámetros")
    ])
    func keepsTheMarksOfWrittenDigits(_ item: Case) {
        #expect(clean(item.spoken) == item.written)
    }

    @Test(arguments: [
        // No unit, or a unit that means something else.
        "one of them", "a million reasons", "una de las dos", "un millón de gracias", "ten people came",
        "ten pounds", "diez libras", "un peso", "one dollar", "a million dollar idea", "cinco pesos mexicanos",
        "two million users", "mil consultas", "ten messages per hour", "ten pesos en la mano",
        "once euros are gone",
        // Not the whole number, or not one number.
        "half a million dollars", "a few hundred dollars", "several thousand dollars", "millones de dólares",
        "medio millón de dólares", "three and a half percent", "tres y medio por ciento", "veinte dólares y medio",
        "two and a half million dollars", "three point oh five percent", "two three five percent",
        "un billón de parámetros", "dos billones de dólares", "one trillion dollars",
        // Ranges and alternatives.
        "between twenty and thirty dollars", "between one hundred and two thousand dollars",
        "entre treinta y cinco euros", "entre cien y doscientos euros", "de veinte a treinta por ciento",
        "from twenty to thirty percent", "two or three hundred dollars", "two, three hundred dollars",
        "20 or 30 dollars", "10-20 dollars", "two, maybe three hundred dollars", "dos o quizás tres mil pesos",
        "between two and maybe three million dollars", "entre dos y, no sé, tres mil dólares",
        "del dos al cinco por ciento", "ni dos ni tres por ciento", "five up to ten percent",
        "1,500 dollars and fifty cents", "twenty or even thirty percent", "veinte, tal vez treinta euros",
        // A vague count of thousands.
        "cuesta cuarenta y pico mil pesos", "gana treinta y tantos mil pesos al mes", "me debe varios mil pesos",
        "no sé cuántos mil pesos gastó", "veintitantos mil dólares", "treinta y tantos mil tokens",
        "treinta y algo mil euros", "muchas mil libras esterlinas",
        // A decimal without its zero.
        "growth of point five percent", "subió punto cinco por ciento", "a point six billion parameters model",
        // Another number right after the unit.
        "tres por ciento veinte son trescientos sesenta", "cambié veinte por ciento cincuenta euros",
        "twenty dollars fifty", "veinte dólares cincuenta", "twenty dollars and fifty.", "veinte dólares y cincuenta",
        "veinte dólares con cincuenta en la mano",
        // An ordinal after "por".
        "recibimos mil solicitudes por segundo año consecutivo", "hicimos cien consultas por segundo día seguido",
        "twenty percent-encoded characters",
        // Digits that are something else.
        "en 2026 mil dólares", "10:30 dollars", "12/05/2026 dollars", "1.2.3 percent", "$20 dollars",
        "1.234 millones de pesos", "-20 dollars",
        // Code.
        "use `twenty dollars` here", "```\ntwenty dollars\n```"
    ])
    func leavesDoubtfulPhrasesAsHeard(_ phrase: String) {
        #expect(clean(phrase) == phrase)
    }

    @Test
    func wholeAmountsInARangeAreFormattedTogether() {
        #expect(clean("between ten dollars and twenty dollars") == "between $10 and $20")
        #expect(clean("from twenty dollars to thirty dollars") == "from $20 to $30")
    }

    @Test
    func yieldsToLiteralModeUserTriggersAndLongText() {
        #expect(clean("veinte do\u{301}lares") == "$20")
        #expect(clean("twenty dollars", spokenCommands: false) == "twenty dollars")
        let rule = DictationReplacement(trigger: "twenty dollars", replacement: "20 USD")
        #expect(clean("twenty dollars", replacements: [rule]) == "20 USD")
        let long = String(repeating: "a ", count: 33_000) + "twenty dollars"
        #expect(clean(long) == long)
    }

    @Test(arguments: [2_000, 20_000])
    func hostileTextNeitherTrapsNorGoesQuadratic(_ length: Int) {
        let units = ["a", "9", "-", "9.", "9,", "one ", "billion ", "point one ", "20 ", "20 dollars and ", " "]
        for unit in units {
            let text = String(repeating: unit, count: length / unit.count) + " dollars"
            let elapsed = ContinuousClock().measure { _ = DictationSpokenQuantities.applying(to: text) }
            #expect(elapsed < .seconds(2), "\(unit) took \(elapsed)")
        }
        let huge = String(repeating: "9", count: length)
        #expect(DictationSpokenQuantities.applying(to: huge + " million dollars") == huge + " million dollars")
    }
}
