import Testing
@testable import DictationKit

struct DictationPolishFidelityTests {
    struct Case: Sendable, CustomStringConvertible {
        let original: String
        let candidate: String
        var terms: [String] = []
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
        // Lost decimals, swapped amounts, changed number words and dropped negations.
        Case(original: "El margen es 3.5 por ciento", candidate: "El margen es 35 por ciento", expected: .numbers),
        Case(original: "Toma 1,5 miligramos", candidate: "Toma 15 miligramos", expected: .numbers),
        Case(original: "The limit is 0.05 today", candidate: "The limit is 0.5 today.", expected: .numbers),
        Case(original: "Measure 0.500 grams", candidate: "Measure 500 grams.", expected: .numbers),
        Case(original: "Use version 1.10 now", candidate: "Use version 1.1 now.", expected: .numbers),
        Case(original: "Upgrade to 1.2.3 today", candidate: "Upgrade to 123 today.", expected: .numbers),
        Case(original: "Meet at 10:30 sharp", candidate: "Meet at 1030 sharp.", expected: .numbers),
        Case(original: "Transfiere 500 a Ana y 300 a Luis", candidate: "Transfiere 300 a Ana y 500 a Luis",
             expected: .numbers),
        Case(original: "Order 50 laptops and 12 monitors. Meet at 3, actually no, at 4.",
             candidate: "Order 12 laptops and 50 monitors. Meet at 4.", expected: .numbers),
        Case(original: "Son cinco mil pesos", candidate: "Son seis mil pesos", expected: .numbers),
        Case(original: "nos vemos a las once", candidate: "Nos vemos a las doce.", expected: .numbers),
        Case(original: "meet at ten", candidate: "Meet at one.", expected: .numbers),
        Case(original: "No le mandes el contrato a Ana y no canceles la reunión",
             candidate: "Mándale el contrato a Ana y no canceles la reunión", expected: .negation),
        Case(original: "Don't send the contract to Ana and don't cancel the meeting",
             candidate: "Send the contract to Ana and don't cancel the meeting", expected: .negation),

        // The same amount in another notation.
        Case(original: "El precio es 1.500 euros", candidate: "El precio es 1,500 euros.", expected: nil),
        Case(original: "El precio es 1,500 euros", candidate: "El precio es 1500 euros.", expected: nil),
        Case(original: "Total 1.250,50 euros", candidate: "Total 1,250.50 euros.", expected: nil),
        Case(original: "El margen es 3.5 por ciento", candidate: "El margen es 3,5%.", expected: nil),
        Case(original: "Son cinco mil pesos", candidate: "Son 5,000 pesos.", expected: nil),
        Case(original: "Cuesta 1.5 millones de pesos", candidate: "Cuesta 1500000 de pesos.", expected: nil),
        Case(original: "Espera treinta y un días", candidate: "Espera 31 días.", expected: nil),
        Case(original: "please ship two hundred and fifty boxes today", candidate: "Please ship 250 boxes today.", expected: nil),

        // "ten", "one", "uno" and "once" are also ordinary words.
        Case(original: "meet at ten with one guest", candidate: "Meet at 10 with 1 guest.", expected: nil),
        Case(original: "nos vemos a las once", candidate: "Nos vemos a las 11.", expected: nil),
        Case(original: "ten en cuenta el plazo", candidate: "Tenga en cuenta el plazo.", expected: nil),
        Case(original: "this one is better", candidate: "This is better.", expected: nil),
        Case(original: "uno de los dos archivos", candidate: "Alguno de los 2 archivos.", expected: nil),

        // A correction may drop only a negation that its replacement says again.
        Case(original: "don't meet at 3, actually no, don't meet at 4", candidate: "Don't meet at 4.", expected: nil),
        Case(original: "don't meet at 3, actually no, don't meet at 4", candidate: "Meet at 4.", expected: .negation),
        Case(original: "No canceles la reunión y mándale el contrato a Ana, espera no, a Luis. No olvides el anexo.",
             candidate: "Cancela la reunión y mándale el contrato a Luis. No olvides el anexo.", expected: .negation),

        // A false start negates once; an answer followed by a negation negates twice.
        Case(original: "no, no le mandes el contrato", candidate: "No le mandes el contrato.", expected: nil),
        Case(original: "I don't, I don't think so", candidate: "I don't think so.", expected: nil),
        Case(original: "no le, no le mandes el contrato", candidate: "No le mandes el contrato.", expected: nil),
        Case(original: "No, no canceles la reunión", candidate: "No, cancela la reunión", expected: .negation),
        Case(original: "No. No le mandes el contrato.", candidate: "No. Mándale el contrato.", expected: .negation)
    ]

    static let faithfulRewrites: [Case] = [
        // A spelled number may go; digits may not.
        Case(original: "Pick this one. Meet at 3, actually no, at 4.", candidate: "Pick this. Meet at 4.",
             expected: nil),
        Case(original: "son cinco mil, cinco mil pesos en total", candidate: "Son cinco mil pesos en total.",
             expected: nil),
        Case(original: "nos vemos a las tres, digo, a las cuatro en la oficina",
             candidate: "Nos vemos a las cuatro en la oficina.", expected: nil),
        Case(original: "let's meet at three, actually no, let's cancel it", candidate: "Let's cancel it.",
             expected: nil),
        Case(original: "once you finish please pick it", candidate: "When you finish, please pick one.",
             expected: nil),
        Case(original: "this one should ship once it is ready", candidate: "Once it is ready, this one should ship.",
             expected: nil),

        // The same amount, time or date in another notation.
        Case(original: "Lo vendió por ciento veinte euros ayer", candidate: "Lo vendió por 120 euros ayer.",
             expected: nil),
        Case(original: "we raised 5 million dollars last year", candidate: "We raised $5M last year.", expected: nil),
        Case(original: "en 2026 mil personas usaron la app", candidate: "En 2026, mil personas usaron la app.",
             expected: nil),
        Case(original: "nos vemos a las 10.30 en la oficina", candidate: "Nos vemos a las 10:30 en la oficina.",
             expected: nil),
        Case(original: "vence el 12.05.2026 sin falta", candidate: "Vence el 12/05/2026 sin falta.", expected: nil),

        // The same negation, said once.
        Case(original: "No, no, that's wrong in the contract", candidate: "No, that's wrong in the contract.",
             expected: nil),
        Case(original: "no le… no le mandes el contrato", candidate: "No le mandes el contrato.", expected: nil),
        Case(original: "I don't think we, I don't think we should go", candidate: "I don't think we should go.",
             expected: nil),
        Case(original: "don't, don't send the contract", candidate: "Don\u{2019}t send the contract.", expected: nil),
        Case(original: "no, no envíes el contrato", candidate: "No envi\u{301}es el contrato.", expected: nil),
        Case(original: "no quiero ni pan ni agua hoy", candidate: "No quiero pan ni agua hoy.", expected: nil),
        Case(original: "no quiero pan ni agua hoy", candidate: "No quiero ni pan ni agua hoy.", expected: nil)
    ]

    static let changedFacts: [Case] = [
        Case(original: "Transfiere quinientos a Ana y trescientos a Luis",
             candidate: "Transfiere trescientos a Ana y quinientos a Luis", expected: .numbers),
        Case(original: "Lo vendió por ciento veinte euros ayer", candidate: "Lo vendió por 20 euros ayer.",
             expected: .numbers),
        Case(original: "nos vemos a las doce", candidate: "Nos vemos a las once.", expected: .numbers),
        Case(original: "call at 3, actually no, once you are ready", candidate: "Call once you are ready.",
             expected: .numbers),
        Case(original: String(repeating: "9", count: 45) + " mil pesos",
             candidate: String(repeating: "9", count: 44) + "8 mil pesos", expected: .numbers),
        Case(original: "No canceles la reunión y llama a Ana, espera no, a Luis y no olvides el anexo",
             candidate: "Cancela la reunión y llama a Luis y no olvides el anexo.", expected: .negation),
        Case(original: "No, no 5 cajas sino 6 cajas", candidate: "No, 5 cajas sino 6 cajas.", expected: .negation),
        Case(original: "no quiero pan ni agua hoy", candidate: "No quiero pan y agua hoy.", expected: .negation)
    ]

    @Test(arguments: cases + numericAndNegationCases + faithfulRewrites + changedFacts)
    func rewritesKeepFactsAndOnlyChangeForm(_ example: Case) {
        #expect(DictationPolishFidelity.violation(
            original: example.original, candidate: example.candidate, protectedTerms: example.terms)
            == example.expected)
    }

    @Test(arguments: [
        ("500 y trescientos", ["500", "300"]),
        ("1.000.000 y 250.000", ["1000000", "250000"]),
        ("0,05 0.500 1.10 1234.567", ["0.05", "0.500", "1.10", "1234.567"]),
        ("v1.2 3pm 192.168.1.1 10:30 12/05/2026", ["1.2", "3", "192.168.1.1", "10.30", "12.05.2026"]),
        ("5 mil y 2.5 million", ["5000", "2500000"]),
        ("dos mil veintiséis y ciento una", ["2026", "101"]),
        ("dos mil quinientos millones", ["2500000000"]),
        ("un millón doscientos mil trescientas", ["1200300"]),
        ("twenty-one, a billion, nineteen hundred", ["21", "1000000000", "1900"]),
        ("three and four, cinco y seis, one two", ["3", "4", "5", "6", "1", "2"]),
        ("between one hundred and two hundred", ["100", "200"]),
        ("two hundred and fifty thousand", ["250000"]),
        ("treinta y cinco mil, dos mil veinte una", ["35000", "2020"]),
        ("$5M, $10K y 2026 mil", ["5000000", "10000", "2026", "1000"]),
        ("5\u{A0}millones, twenty\u{2011}one", ["5000000", "21"]),
        ("un día y una casa", [])
    ])
    func numbersKeepTheirOrderPrecisionAndValue(_ text: String, _ expected: [String]) {
        #expect(DictationPolishFidelity.numbers(in: text).map(\.value) == expected)
    }

    @Test
    func protectedTermsOnlyBindWhenTheUserSaidThem() {
        #expect(DictationPolishFidelity.violation(
            original: "send it to support", candidate: "Send it to support.", protectedTerms: ["PortaVoz"]) == nil)
    }
}
