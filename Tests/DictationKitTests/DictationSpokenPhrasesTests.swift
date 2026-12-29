import Testing
@testable import DictationKit

/// Phrases that pull against each other: what has to be written and what has to stay as heard, in one place, so a guard
/// for one never breaks another.
struct DictationSpokenPhrasesTests {
    private func clean(_ text: String, code: Bool = false) -> String {
        DictationTextRules.apply(
            text, replacements: [], removeFillers: true, spokenCommands: true, preservesCodeTokens: code,
            lexicon: DictationLexicon { _, _ in false })
    }

    @Test(arguments: [
        "cuesta cuarenta y pico mil pesos", "gana treinta y tantos mil pesos al mes", "me debe varios mil pesos",
        "no sé cuántos mil pesos gastó", "unos cuantos mil dólares", "veintitantos mil dólares",
        "treinta y tantos mil tokens", "growth of point five percent", "este punto cinco por ciento", "subió punto cinco por ciento",
        "a point six billion parameters model", "two, maybe three hundred dollars", "dos o quizás tres mil pesos",
        "two or three hundred dollars", "two to almost three million dollars", "del dos al cinco por ciento",
        "between two and maybe three million dollars", "tres por ciento veinte son trescientos sesenta",
        "cambié veinte por ciento cincuenta euros", "recibimos mil solicitudes por segundo año consecutivo",
        "hicimos cien consultas por segundo día seguido", "twenty dollars fifty", "veinte dólares cincuenta",
        "cinco con dos por ciento", "dos con cincuenta dólares", "dos con cinco millones de pesos",
        "zero dot five percent", "uno con cinco por ciento", "5 con dos por ciento", "one dot five million dollars",
        "cero con cinco por ciento"
    ])
    func aDoubtfulAmountStays(_ phrase: String) {
        #expect(clean(phrase) == phrase)
    }

    @Test(arguments: [
        ("I paid twenty dollars two days ago", "I paid $20 two days ago"),
        ("I paid twenty dollars fifteen minutes ago", "I paid $20 fifteen minutes ago"),
        ("take twenty dollars three times a week", "take $20 three times a week"),
        ("gasté cincuenta mil pesos dos veces", "gasté $50,000 dos veces"),
        ("I lost twenty percent one time", "I lost 20% one time"),
        ("veinte por ciento con dos amigos", "20% con dos amigos"),
        ("cien dólares veinte por ciento de descuento", "$100 20% de descuento"),
        ("I sold two to Ana for fifty dollars", "I sold two to Ana for $50"),
        ("the first one to pay fifty dollars wins", "the first one to pay $50 wins"),
        ("pick two or pay fifty dollars", "pick two or pay $50"),
        ("vendí dos a Juan por cincuenta mil pesos", "vendí dos a Juan por $50,000"),
        ("llegó a las tres a cobrar veinte dólares", "llegó a las tres a cobrar $20"),
        ("at this point fifty dollars is a lot", "at this point $50 is a lot"),
        ("en este punto veinte por ciento es mucho", "en este punto 20% es mucho"),
        ("cien tokens por segundo máximo", "100 tokens/s máximo"),
        ("genera cien tokens por segundo usando la GPU", "genera 100 tokens/s usando la GPU"),
        ("da cien tokens por segundo cada tarjeta", "da 100 tokens/s cada tarjeta"),
        ("veinte dólares con cincuenta", "$20.50"), ("un café con dos dólares", "un café con $2"),
        ("pagué con veinte dólares", "pagué con $20"),
        ("five dollars fifty cents", "$5.50"), ("five dollars and one cent", "$5.01")
    ])
    func aPlainAmountIsWritten(_ spoken: String, _ written: String) {
        #expect(clean(spoken) == written)
    }

    /// Losing the escape before "scratch that" would delete the sentence.
    @Test(arguments: [
        ("The meeting is at noon and she said literal scratch that.", "The meeting is at noon and she said scratch that."),
        ("please type the phrase literal scratch that.", "please type the phrase scratch that."),
        ("nos vemos mañana, el comando literal borra eso, y ya", "nos vemos mañana, el comando borra eso, y ya"),
        ("I said, literal scratch that", "I said, scratch that"),
        ("she said literal, scratch that.", "she said literal, scratch that."),
        ("the value is literal... scratch that", "the value is literal... scratch that"),
        ("she said literal um scratch that.", "she said scratch that."),
        ("es una cita literal borra eso.", "es una cita literal borra eso."),
        ("type the words literal new line", "type the words new line"),
        ("quiero que digas literal nueva línea", "quiero que digas nueva línea"),
        ("we typed literal question mark in the form", "we typed question mark in the form"),
        ("open literal github dot com", "open github dot com"),
        // Here it describes something or adds emphasis.
        ("en forma literal nueva línea sigue", "en forma literal\nsigue"),
        ("costó literal veinte dólares", "costó literal $20")
    ])
    func literalNeverLosesText(_ spoken: String, _ written: String) {
        #expect(clean(spoken) == written)
    }

    @Test(arguments: [
        ("parse the template literal at foo dot ts", "parse the template literal @foo.ts"),
        ("object literal new line second", "object literal\nsecond")
    ])
    func codeProfiles(_ spoken: String, _ written: String) {
        #expect(clean(spoken, code: true) == written)
    }
}
