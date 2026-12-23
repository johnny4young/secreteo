import Foundation
import Testing
@testable import DictationKit

struct DictationPolishFidelityTests {
    struct Case: Sendable, CustomStringConvertible {
        let original: String
        let candidate: String
        var terms: [String] = []
        var allowsRestructuring: Bool = false
        let expected: DictationPolishFidelity.Violation?
        var description: String { "\(original) -> \(candidate)" }
    }

    static let cases: [Case] = [
        Case(original: "so i think we should ship it tomorrow", candidate: "So I think we should ship it tomorrow.",
             expected: nil),
        Case(original: "creo que deberíamos lanzarlo mañana", candidate: "Creo que deberíamos lanzarlo mañana.",
             expected: nil),
        Case(original: "the budget is 1,000 dollars", candidate: "The budget is 1000 dollars.", expected: nil),
        Case(original: "meet at 3 with 12 people", candidate: "Meet at 3 with twelve people.", expected: nil),
        Case(original: "meet at 3 with 12 people", candidate: "Meet at 3 with eleven people.", expected: .numbers),
        Case(original: "meet at three", candidate: "Meet at 3.", expected: nil),
        Case(original: "meet at three", candidate: "Meet at 4.", expected: .numbers),
        Case(original: "write to ana@example.com today", candidate: "Write to Ana@example.com today.",
             expected: .identifiers),
        Case(original: "open https://portavoz.app/docs now", candidate: "Open https://portavoz.app now.",
             expected: .identifiers),
        Case(original: "ping @maria about #release", candidate: "Ping Maria about the release.",
             expected: .identifiers),
        Case(original: "send it to PortaVoz support", candidate: "Send it to Portavoz support.",
             terms: ["PortaVoz"], expected: .protectedTerm),
        Case(original: "don't delete these notes", candidate: "Delete these notes.", expected: .negation),
        Case(original: "do not delete these notes", candidate: "Don't delete these notes.", expected: nil),
        Case(original: "no borres estas notas", candidate: "Borra estas notas.", expected: .negation),
        Case(original: "ship it today", candidate: "Don't ship it today.", expected: .negation),
        Case(original: "nunca lo envíes sin revisar", candidate: "Nunca lo envíes sin revisarlo.", expected: nil),
        Case(original: "we need to review the plan and then send the final version to the whole team",
             candidate: "Review the plan.", expected: .length),
        Case(original: "please send the updated plan to the whole team",
             candidate: "Sure, please send the updated plan to the team.", expected: .preamble),
        Case(original: "please send the quarterly plan to the whole team before the meeting",
             candidate: "Por favor envía el plan trimestral a todo el equipo antes de la reunión.",
             expected: .language),
        Case(original: "let's review el presupuesto con el equipo and then ship it",
             candidate: "Let's review el presupuesto con el equipo, and then ship it.", expected: nil),
        Case(original: "anything", candidate: "  ", expected: .empty)
    ]

    static let numericAndNegationCases: [Case] = [
        // Lost decimals, swapped amounts, changed word numerals, and dropped second negations.
        Case(original: "El margen es 3.5 por ciento", candidate: "El margen es 35 por ciento", expected: .numbers),
        Case(original: "Toma 1,5 miligramos", candidate: "Toma 15 miligramos", expected: .numbers),
        Case(original: "Transfiere 500 a Ana y 300 a Luis", candidate: "Transfiere 300 a Ana y 500 a Luis",
             expected: .numbers),
        Case(original: "No le mandes el contrato a Ana y no canceles la reunión",
             candidate: "Mándale el contrato a Ana y no canceles la reunión", expected: .negation),
        Case(original: "Don't send the contract to Ana and don't cancel the meeting",
             candidate: "Send the contract to Ana and don't cancel the meeting", expected: .negation),
        Case(original: "Son cinco mil pesos", candidate: "Son seis mil pesos", expected: .numbers),

        // Equivalent numeric formatting and bilingual cardinal word <-> digit rewrites.
        Case(original: "El precio es 1.500 euros", candidate: "El precio es 1,500 euros.", expected: nil),
        Case(original: "El precio es 1,500 euros", candidate: "El precio es 1500 euros.", expected: nil),
        Case(original: "Total 1.250,50 euros", candidate: "Total 1,250.50 euros.", expected: nil),
        Case(original: "El margen es 3.5 por ciento", candidate: "El margen es 3,5 por ciento.", expected: nil),
        Case(original: "El margen es 3.5 por ciento", candidate: "El margen es 3.5%.", expected: nil),
        Case(original: "Son cinco mil pesos", candidate: "Son 5000 pesos.", expected: nil),
        Case(original: "Son cinco mil pesos", candidate: "Son 5,000 pesos.", expected: nil),
        Case(original: "Cuesta 1.5 millones de pesos", candidate: "Cuesta 1500000 de pesos.", expected: nil),
        Case(original: "About 2.5 thousand users joined", candidate: "About 2500 users joined.", expected: nil),
        Case(original: "En el año dos mil veintiséis", candidate: "En el año 2026.", expected: nil),
        Case(original: "Necesito treinta y cinco unidades", candidate: "Necesito 35 unidades.", expected: nil),
        Case(original: "Espera treinta y un días", candidate: "Espera 31 días.", expected: nil),
        Case(original: "Imprime ciento una copias hoy", candidate: "Imprime 101 copias hoy.", expected: nil),
        Case(original: "Please ship two hundred and fifty boxes tomorrow",
             candidate: "Please ship 250 boxes tomorrow.", expected: nil),
        Case(original: "About a thousand records", candidate: "About 1000 records.", expected: nil),
        Case(original: "Gasta un millón de pesos", candidate: "Gasta 1000000 de pesos.", expected: nil),
        Case(original: "Print one copy now", candidate: "Print 1 copy now.", expected: nil),
        Case(original: "Print 1 copy now", candidate: "Print one copy now.", expected: nil),
        Case(original: "Complete step one today", candidate: "Complete Step 1 today.", expected: nil),
        Case(original: "Pick three and four", candidate: "Pick 3 and 4.", expected: nil),
        Case(original: "Elige cinco y seis", candidate: "Elige 5 y 6.", expected: nil),

        // Precision, version, time, affix, and ordinal safety edges.
        Case(original: "The limit is 0.05 today", candidate: "The limit is 0.5 today.", expected: .numbers),
        Case(original: "Measure 0.500 grams", candidate: "Measure 500 grams.", expected: .numbers),
        Case(original: "Use version 1.10 now", candidate: "Use version 1.1 now.", expected: .numbers),
        Case(original: "Meet at 10:30 sharp", candidate: "Meet at 1030 sharp.", expected: .numbers),
        Case(original: "Upgrade to 1.2.3 today", candidate: "Upgrade to 123 today.", expected: .numbers),
        Case(original: "Ship v1.2 before Friday", candidate: "Ship v1.3 before Friday.", expected: .numbers),
        Case(original: "twenty first", candidate: "twenty-first", expected: nil),
        Case(original: "twenty-first", candidate: "21st", expected: .numbers),

        // Swapped numbers with self-correction and clause-scoped self-correction negations.
        Case(original: "Order 50 laptops and 12 monitors. Meet at 3, actually no, at 4.",
             candidate: "Order 12 laptops and 50 monitors. Meet at 4.", expected: .numbers),
        Case(original: "don't meet at 3, actually no, don't meet at 4",
             candidate: "Don't meet at 4.", expected: nil),
        Case(original: "don't meet at 3, actually no, don't meet at 4",
             candidate: "Meet at 4.", expected: .negation),
        Case(original: "No canceles la reunión y mándale el contrato a Ana, espera no, a Luis.",
             candidate: "Cancela la reunión y mándale el contrato a Luis.", expected: .negation),
        Case(original: "No canceles la reunión y mándale el contrato a Ana, espera no, a Luis. No olvides el anexo.",
             candidate: "Cancela la reunión y mándale el contrato a Luis. No olvides el anexo.", expected: .negation),

        // Sentence-scoped false-start negation collapse.
        Case(original: "no, no le mandes el contrato", candidate: "No le mandes el contrato.", expected: nil),
        Case(original: "I don't, I don't think so", candidate: "I don't think so.", expected: nil),
        Case(original: "no le, no le mandes el contrato", candidate: "No le mandes el contrato.", expected: nil),
        Case(original: "No, no canceles la reunión", candidate: "No, cancela la reunión", expected: .negation),
        Case(original: "No. No le mandes el contrato.", candidate: "No. Mándale el contrato.", expected: .negation),
        Case(original: "¿Pagamos? No. No canceles la reserva.",
             candidate: "¿Pagamos? No. Cancela la reserva.", expected: .negation),

        // Bilingual prose false-positive guards (ten, one/uno, once).
        Case(original: "ten en cuenta el plazo", candidate: "Tenga en cuenta el plazo.", expected: nil),
        Case(original: "this one is better", candidate: "This is better.", expected: nil),
        Case(original: "cada uno tiene su copia", candidate: "Todos tienen su copia.", expected: nil),
        Case(original: "uno de los dos archivos", candidate: "Alguno de los 2 archivos.", expected: nil),
        Case(original: "Run it once and stop.", candidate: "Run it once and stop.", expected: nil),
        Case(original: "once done, deploy it", candidate: "Once done, deploy it.", expected: nil),
        Case(original: "nos vemos a las once a más tardar",
             candidate: "Nos vemos a las once, a más tardar.", expected: nil),
        Case(original: "nos vemos a las once", candidate: "Nos vemos a las 11.", expected: nil),
        Case(original: "nos vemos a las once", candidate: "Nos vemos a las doce.", expected: .numbers)
    ]

    static let authoredValidRewrites: [Case] = [
        Case(original: "no, no le mandes el contrato todavía",
             candidate: "No le mandes el contrato todavía.", expected: nil),
        Case(original: "I don't, I don't think we should ship yet",
             candidate: "I don't think we should ship yet.", expected: nil),
        Case(original: "ten en cuenta el plazo de treinta y un días",
             candidate: "Tenga en cuenta el plazo de 31 días.", expected: nil),
        Case(original: "this one is better than the other option",
             candidate: "This is better than the other option.", expected: nil),
        Case(original: "Run it once and check the 0.05 threshold",
             candidate: "Run it once and check the 0.05 threshold.", expected: nil),
        Case(original: "son cinco mil pesos y el margen es 3,5 por ciento",
             candidate: "Son 5,000 pesos y el margen es 3.5%.", expected: nil),
        Case(original: "ship two hundred and fifty copies at 1,250.50 each",
             candidate: "Ship 250 copies at 1.250,50 each.", expected: nil),
        Case(original: "nos vemos a las once con ciento una hojas",
             candidate: "Nos vemos a las 11 con 101 hojas.", expected: nil),
        Case(original: "prepare one copy for step one before 10:30",
             candidate: "Prepare 1 copy for Step 1 before 10:30.", expected: nil),
        Case(original: "don't meet at 3, actually no, don't meet at 4",
             candidate: "Don't meet at 4.", expected: nil),
        Case(original: "Transfiere 500 a Ana y 300 a Luis",
             candidate: "- Transfiere 300 a Luis.\n- Transfiere 500 a Ana.",
             allowsRestructuring: true, expected: nil),
        Case(original: "No olvides el contrato y no canceles la reunión de 1.500 dólares",
             candidate: "- No canceles la reunión de 1,500 dólares.\n- No olvides el contrato.",
             allowsRestructuring: true, expected: nil)
    ]

    @Test(arguments: cases)
    func rewritesKeepFactsAndOnlyChangeForm(_ example: Case) {
        #expect(DictationPolishFidelity.violation(
            original: example.original, candidate: example.candidate,
            protectedTerms: example.terms, allowsRestructuring: example.allowsRestructuring)
            == example.expected)
    }

    @Test(arguments: numericAndNegationCases)
    func numericAndNegationFidelityGuards(_ example: Case) {
        #expect(DictationPolishFidelity.violation(
            original: example.original, candidate: example.candidate,
            protectedTerms: example.terms, allowsRestructuring: example.allowsRestructuring)
            == example.expected)
    }

    @Test(arguments: authoredValidRewrites)
    func authoredValidRewritesPassFidelity(_ example: Case) {
        #expect(DictationPolishFidelity.violation(
            original: example.original, candidate: example.candidate,
            protectedTerms: example.terms, allowsRestructuring: example.allowsRestructuring)
            == example.expected)
    }

    @Test
    func ordinalsAreNotExtractedAsCardinals() {
        #expect(DictationPolishFidelity.numbers(in: "twenty-first century").isEmpty)
        #expect(DictationPolishFidelity.numbers(in: "twenty first").isEmpty)
        #expect(DictationPolishFidelity.numbers(in: "ninety ninth").isEmpty)
        #expect(DictationPolishFidelity.numbers(in: "primero segundo cuarto").isEmpty)
    }

    @Test
    func numericExtractionPreservesOrderPrecisionAndBilingualCardinals() {
        #expect(DictationPolishFidelity.numbers(in: "500 y trescientos") == ["500", "300"])
        #expect(DictationPolishFidelity.numbers(in: "quinientos y 300") == ["500", "300"])
        #expect(DictationPolishFidelity.numbers(in: "v1.2 3pm 10kg") == ["1.2", "3", "10"])
        #expect(DictationPolishFidelity.numbers(in: "1.000.000 1,000,000 250.000") == ["1000000", "1000000", "250000"])
        #expect(DictationPolishFidelity.numbers(in: "1.2.3 192.168.1.1 10:30 12/05/2026 3/4")
            == ["1.2.3", "192.168.1.1", "10:30", "12/05/2026", "3/4"])
        #expect(DictationPolishFidelity.numbers(in: "0.05 0,05 0.500 1.10 1234.567 3.1415")
            == ["0.05", "0.05", "0.500", "1.10", "1234.567", "3.1415"])
        #expect(DictationPolishFidelity.numbers(in: "5 mil y 2 millones y 5 thousand") == ["5000", "2000000", "5000"])
        #expect(DictationPolishFidelity.numbers(in: "1.5555 thousand") == ["1.5555", "1000"])
        #expect(DictationPolishFidelity.numbers(in: "El margen es 3.5 por ciento") == ["3.5"])
        #expect(DictationPolishFidelity.numbers(in: "once por ciento") == ["11"])
        #expect(DictationPolishFidelity.numbers(in: "once mil y ciento once") == ["11000", "111"])
        #expect(DictationPolishFidelity.numbers(in: "three and four") == ["3", "4"])
        #expect(DictationPolishFidelity.numbers(in: "cinco y seis") == ["5", "6"])
        #expect(DictationPolishFidelity.numbers(in: "twenty-one and a billion") == ["21", "1000000000"])
        #expect(DictationPolishFidelity.numbers(in: "un día y una casa").isEmpty)
    }

    @Test
    func protectedTermsOnlyBindWhenTheUserSaidThem() {
        #expect(DictationPolishFidelity.violation(
            original: "send it to support", candidate: "Send it to support.", protectedTerms: ["PortaVoz"]) == nil)
    }

    @Test
    func publicSyntheticCorpusProducesZeroNumberOrNegationFalseRejections() throws {
        let fixtureURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/DictationValidation/public-synthetic-v1.json")
        let data = try Data(contentsOf: fixtureURL)
        let fixture = try JSONDecoder().decode(SyntheticCorpus.self, from: data)
        let texts = fixture.families.flatMap(\.acceptedTexts)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        #expect(!texts.isEmpty)

        for candidate in texts {
            let unpunctuated = Self.stripEdgeSentencePunctuation(candidate)
            let direct = DictationPolishFidelity.violation(original: unpunctuated, candidate: candidate)
            #expect(direct != .numbers && direct != .negation, "direct mismatch for: \(candidate) -> \(String(describing: direct))")

            let bulleted = "- \(candidate)"
            let restructured = DictationPolishFidelity.violation(
                original: unpunctuated, candidate: bulleted, allowsRestructuring: true)
            #expect(
                restructured != .numbers && restructured != .negation,
                "restructured mismatch for: \(candidate) -> \(String(describing: restructured))")
        }
    }

    private struct SyntheticCorpus: Decodable {
        struct Family: Decodable {
            let acceptedTexts: [String]
        }
        let families: [Family]
    }

    private static func stripEdgeSentencePunctuation(_ text: String) -> String {
        let edgeMarks = CharacterSet(charactersIn: ".,;:!?¡¿\"“”«»")
        return text.split(separator: " ", omittingEmptySubsequences: false).map { token in
            let string = String(token)
            if string.contains("://") || string.contains("@") {
                return string.trimmingCharacters(in: CharacterSet(charactersIn: ",;:!?\"“”«»"))
            }
            return string.trimmingCharacters(in: edgeMarks)
        }.joined(separator: " ")
    }
}
