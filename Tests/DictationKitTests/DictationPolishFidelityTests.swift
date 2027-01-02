import Testing
import DictationKit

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
        Case(original: "please don't delete these notes before the quarterly team meeting today",
             candidate: "Por favor no borres estas notas antes de la reunión trimestral del equipo hoy.",
             expected: .language),
        Case(original: "please send three quarterly reports to the whole team before the meeting",
             candidate: "Por favor envía tres informes trimestrales a todo el equipo antes de la reunión.",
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
        Case(original: "uno de los dos archivos", candidate: "Alguno de los dos archivos.", expected: nil),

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

        // A repeated or moved ordinary word, and letters next to digits.
        Case(original: "send two thousand once you finish", candidate: "Once you finish, send two thousand.",
             expected: nil),
        Case(original: "le pagué dos mil una semana antes", candidate: "Una semana antes le pagué dos mil.",
             expected: nil),
        Case(original: "necesito quinientas cajas", candidate: "Necesito 500 cajas.", expected: nil),
        Case(original: "we sell b2b software to banks", candidate: "We sell B2B software to banks.", expected: nil),
        Case(original: "check my 401k today", candidate: "Check my 401(k) today.", expected: nil),
        Case(original: "she ran a 5 K race", candidate: "She ran a 5K race.", expected: nil),
        Case(original: "we raised 5 billion dollars", candidate: "We raised $5bn.", expected: nil),
        Case(original: "subió 5 por ciento dos días seguidos", candidate: "Subió 5% dos días seguidos.",
             expected: nil),
        Case(original: "subió 5% dos días seguidos", candidate: "Subió 5 por ciento dos días seguidos.",
             expected: nil),

        // The same amount, time or date in another notation.
        Case(original: "we raised 5 million dollars last year", candidate: "We raised 5,000,000 dollars last year.",
             expected: nil),
        Case(original: "about a thousand records", candidate: "About 1,000 records.", expected: nil),
        Case(original: "espera dos horas y media antes de llamar",
             candidate: "Espera 2 horas y media antes de llamar.", expected: nil),
        Case(original: "print 1 copy now", candidate: "Print one copy now.", expected: nil),
        Case(original: "son\u{A0}cinco mil pesos", candidate: "Son 5000 pesos.", expected: nil),
        Case(original: "Lo vendió por ciento veinte euros ayer", candidate: "Lo vendió por 120 euros ayer.",
             expected: nil),
        Case(original: "we raised 5 million dollars last year", candidate: "We raised $5M last year.", expected: nil),
        Case(original: "en 2026 mil personas usaron la app", candidate: "En 2026, mil personas usaron la app.",
             expected: nil),
        Case(original: "nos vemos a las 10.30 en la oficina", candidate: "Nos vemos a las 10:30 en la oficina.",
             expected: nil),
        Case(original: "vence el 12.05.2026 sin falta", candidate: "Vence el 12/05/2026 sin falta.", expected: nil),

        // The same negation, said once.
        Case(original: "don't call Ana, actually no, don't call Luis, actually no, don't call Eva",
             candidate: "Don't call Eva.", expected: nil),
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

        // Digits that stand for only part of what was said.
        Case(original: "meet at three, actually no, at four", candidate: "Meet at 3.", expected: .numbers),
        Case(original: "nos vemos a las tres, digo, a las cuatro", candidate: "Nos vemos a las 3.",
             expected: .numbers),
        Case(original: "send five boxes, scratch that.", candidate: "Send 5 boxes.", expected: .numbers),
        Case(original: "the project cost half a million dollars", candidate: "The project cost 1 million dollars.",
             expected: .numbers),
        Case(original: "costó medio millón de pesos ayer", candidate: "Costó 1 millón de pesos ayer.",
             expected: .numbers),
        Case(original: "several thousand people came", candidate: "1,000 people came", expected: .numbers),
        Case(original: "the margin is three point five percent", candidate: "The margin is 3 percent.",
             expected: .numbers),
        Case(original: "dos millones y medio de pesos", candidate: "2 millones de pesos.", expected: .numbers),
        Case(original: "between one hundred and two thousand people", candidate: "About 102,000 people.",
             expected: .numbers),
        Case(original: "between one hundred and two thousand people", candidate: "Between 102,000 people.",
             expected: .numbers),
        Case(original: "two or three hundred people came", candidate: "2 or 300 people came.", expected: .numbers),
        Case(original: "between about one hundred and two thousand people",
             candidate: "Between about 102,000 people.", expected: .numbers),
        Case(original: "espera dos horas y media antes de llamar", candidate: "Espera 2 horas antes de llamar.",
             expected: .numbers),
        Case(original: "nos vemos a las tres y media en la oficina",
             candidate: "Nos vemos a las 3 y cuarto en la oficina.", expected: .numbers),
        Case(original: "it was five degrees last night", candidate: "It was - 5 degrees last night.",
             expected: .numbers),

        // Digits, a scale or an ordinary word that may mean something else.
        Case(original: "en 2026 mil personas usaron la app", candidate: "En 1000 personas usaron la app.",
             expected: .numbers),
        Case(original: "llegaron 1000 personas al evento", candidate: "Llegaron 1500 mil personas al evento.",
             expected: .numbers),
        Case(original: "revenue was 2.125 million dollars", candidate: "Revenue was 2,125,000,000 dollars.",
             expected: .numbers),
        Case(original: "cuesta 1.234 millones de pesos", candidate: "Cuesta 1234000 de pesos.", expected: .numbers),
        Case(original: "it weighs 1.500 kilos", candidate: "It weighs one thousand five hundred kilos.",
             expected: .numbers),
        Case(original: "a las 10:30 mil personas entraron", candidate: "A las 10,300 personas entraron.",
             expected: .numbers),
        Case(original: "send them all at once please", candidate: "Send them all at 11 please.",
             expected: .numbers),
        Case(original: "nos vemos a las 3 mil gracias por la ayuda",
             candidate: "Nos vemos a las 3,000 gracias por la ayuda.", expected: .numbers),
        Case(original: "the twenty first of May works", candidate: "The 20 first of May works.",
             expected: .numbers),

        Case(original: "pick twenty and five boxes", candidate: "Pick 25 boxes.", expected: .numbers),
        Case(original: "send five boxes and two crates", candidate: "Send 5 boxes.", expected: .numbers),
        Case(original: "it was five degrees", candidate: "It was -5 degrees.", expected: .numbers),
        Case(original: "Transfiere quinientos a Ana y 300 a Luis",
             candidate: "Transfiere 300 a Ana y 500 a Luis", expected: .numbers),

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

    static let acceptedNegationFidelityCases: [Case] = [
        // Informal contractions, slang, expanded "idk", and double negatives.
        Case(original: "cuz i was sick i couldnt make it to the doc",
             candidate: "Cuz I was sick, I couldn't make it to the doc.", expected: nil),
        Case(original: "nah i dont think thats gonna work tbh",
             candidate: "nah I don't think that's gonna work tbh", expected: nil),
        Case(original: "nah i dont think thats gonna work tbh",
             candidate: "No, I don't think that's going to work, tbh.", expected: nil),
        Case(original: "nah i don't think that's gonna work",
             candidate: "I don't think that's going to work.", expected: nil),
        Case(original: "idk maybe we should ask the boss first",
             candidate: "I don't know; maybe we should ask the boss first.", expected: nil),
        Case(original: "he dont know nothing about the calender",
             candidate: "He doesn't know anything about the calendar.", expected: nil),

        // Apostropheless, slang, short "idk", curly apostrophes, NFD, and unaccented Spanish.
        Case(original: "he wasnt there and she didnt call",
             candidate: "He wasn't there, and she didn't call.", expected: nil),
        Case(original: "they havent finished and shouldnt ship yet",
             candidate: "They haven't finished and shouldn't ship yet.", expected: nil),
        Case(original: "nope that aint right",
             candidate: "No, that isn't right.", expected: nil),
        Case(original: "idk maybe we should ask",
             candidate: "I do not know; maybe we should ask.", expected: nil),
        Case(original: "idk if he called",
             candidate: "I don't know if he called.", expected: nil),
        Case(original: "i cant make it tomorrow",
             candidate: "I can't make it tomorrow.", expected: nil),
        Case(original: "i cant make it tomorrow",
             candidate: "I can\u{2019}t make it tomorrow.", expected: nil),
        Case(original: "i cant make it tomorrow",
             candidate: "I cannot make it tomorrow.", expected: nil),
        Case(original: "i cant make it tomorrow",
             candidate: "I can not make it tomorrow.", expected: nil),
        Case(original: "i really cant go",
             candidate: "I can't go.", expected: nil),
        Case(original: "he wont answer today",
             candidate: "He won't answer today.", expected: nil),
        Case(original: "he wont answer today",
             candidate: "He will not answer today.", expected: nil),
        Case(original: "he spoke in cant and i cant find nothing",
             candidate: "He spoke in cant, and I can't find anything.", expected: nil),
        Case(original: "as was his wont, he arrived early",
             candidate: "As was his wont, he arrived early.", expected: nil),
        Case(original: "no hay ningun problema hoy",
             candidate: "No hay ningún problema hoy.", expected: nil),
        Case(original: "nunca jamas lo hagas",
             candidate: "Nunca jamás lo hagas.", expected: nil),
        Case(original: "nunca jamas lo hagas",
             candidate: "Nunca jama\u{301}s lo hagas.", expected: nil),
        Case(original: "dont, dont send the contract",
             candidate: "Don't send the contract.", expected: nil),
        Case(original: "nah, nah, that's wrong",
             candidate: "No, that's wrong.", expected: nil),
        Case(original: "nah we cant ship el release todavia",
             candidate: "No, we can't ship el release todavía.", expected: nil),
        Case(original: "he dont know nothing y no llames a Ana",
             candidate: "He doesn't know anything, y no llames a Ana.", expected: nil),

        // Punctuation insertion and unpunctuated multi-clause rewrites.
        Case(original: "nah he dont know nothing",
             candidate: "No, he doesn't know anything.", expected: nil),
        Case(original: "nah i dont think thats gonna work and he dont know nothing",
             candidate: "No, I don't think that's going to work, and he doesn't know anything.", expected: nil),
        Case(original: "yes we tried it and nah i dont think so",
             candidate: "Yes, we tried it, and no, I don't think so.", expected: nil),
        Case(original: "dont call ana call luis",
             candidate: "Don't call Ana, call Luis.", expected: nil),
        Case(original: "cuz i was sick he dont know nothing about the calender",
             candidate: "Cuz I was sick, he doesn't know anything about the calendar.", expected: nil),
        Case(original: "i dont know nothing call luis",
             candidate: "I don't know anything, call Luis.", expected: nil),

        // Single-clause negative concord (English and Spanish).
        Case(original: "he dont know nothing about the calender",
             candidate: "He knows nothing about the calendar.", expected: nil),
        Case(original: "he dont have no money",
             candidate: "He doesn't have any money.", expected: nil),
        Case(original: "we dont need no help",
             candidate: "We don't need any help.", expected: nil),
        Case(original: "i didnt see nobody at the office",
             candidate: "I didn't see anybody at the office.", expected: nil),
        Case(original: "i didnt see nobody at the office",
             candidate: "I saw nobody at the office.", expected: nil),
        Case(original: "we dont have none left",
             candidate: "We don't have any left.", expected: nil),
        Case(original: "we dont have none left",
             candidate: "We have none left.", expected: nil),
        Case(original: "he doesnt never call me",
             candidate: "He never calls me.", expected: nil),
        Case(original: "he never does nothing",
             candidate: "He never does anything.", expected: nil),
        Case(original: "i didnt tell no one about it",
             candidate: "I didn't tell anyone about it.", expected: nil),
        Case(original: "i didnt tell no one about it",
             candidate: "I told no one about it.", expected: nil),
        Case(original: "there is no one solution",
             candidate: "There is no single solution.", expected: nil),
        Case(original: "he dont know nothing about the calender and dont call him",
             candidate: "He doesn't know anything about the calendar, and don't call him.", expected: nil),
        Case(original: "no vino nadie ayer",
             candidate: "Nadie vino ayer.", expected: nil),
        Case(original: "no dijo nada sobre el plan",
             candidate: "Nada dijo sobre el plan.", expected: nil),
        Case(original: "no viene nunca por aqui",
             candidate: "Nunca viene por aquí.", expected: nil),
        Case(original: "no hay ningun problema",
             candidate: "No hay problema.", expected: nil),
        Case(original: "no puedo hacer nada tampoco",
             candidate: "No puedo hacer nada.", expected: nil),
        Case(original: "nunca jamas lo hagas",
             candidate: "Nunca lo hagas.", expected: nil)
    ]

    static let rejectedNegationFidelityCases: [Case] = [
        // Removed or flipped misspelled and slang negations.
        Case(original: "cuz i was sick i couldnt make it to the doc",
             candidate: "Cuz I was sick, I could make it to the doc.", expected: .negation),
        Case(original: "idk maybe we should ask the boss first",
             candidate: "Maybe we should ask the boss first.", expected: .negation),
        Case(original: "idk maybe we should ask the boss first",
             candidate: "I know; maybe we should ask the boss first.", expected: .negation),
        Case(original: "idk if he called",
             candidate: "I don't know if he called you earlier today about the meeting.", expected: .length),
        Case(original: "nah, ship it tomorrow",
             candidate: "Ship it tomorrow.", expected: .negation),
        Case(original: "ningun archivo cambio hoy",
             candidate: "El archivo cambió hoy.", expected: .negation),
        Case(original: "jamas lo vuelvas a hacer",
             candidate: "Vuélvelo a hacer.", expected: .negation),
        Case(original: "he dont know nothing about the calender",
             candidate: "He knows everything about the calendar.", expected: .negation),
        Case(original: "no vino nadie ayer",
             candidate: "Vino alguien ayer.", expected: .negation),

        // Ambiguous cant/wont misuse and flips.
        Case(original: "as was his wont, he arrived early",
             candidate: "As was his wont, he won't arrive early.", expected: .negation),
        Case(original: "as was his wont, he arrived early",
             candidate: "As was his wont, he didn't arrive early.", expected: .negation),
        Case(original: "as was his wont, he left early",
             candidate: "As was his habit, he won't leave early.", expected: .negation),
        Case(original: "as was his wont he left early",
             candidate: "As was his habit, he won't leave early.", expected: .negation),
        Case(original: "as was his wont he left early",
             candidate: "As was his habit he won't leave early.", expected: .negation),
        Case(original: "the thieves spoke in cant",
             candidate: "The thieves didn't speak in jargon.", expected: .negation),
        Case(original: "the thieves spoke in cant",
             candidate: "The thieves can't speak in jargon.", expected: .negation),
        Case(original: "i cant make it tomorrow",
             candidate: "I can make it tomorrow.", expected: .negation),
        Case(original: "he wont answer today",
             candidate: "He will answer today.", expected: .negation),

        // Unpunctuated run-on drops (normal and count-tie).
        Case(original: "i dont care nothing matters",
             candidate: "I care. Nothing matters.", expected: .negation),
        Case(original: "i think that i dont care nothing matters",
             candidate: "I think I care. Nothing matters.", expected: .negation),
        Case(original: "no vengas nadie te espera",
             candidate: "Ven, nadie te espera.", expected: .negation),

        // Factual N-word drops and non-concord pairs.
        Case(original: "No vino nadie ayer",
             candidate: "No vino ayer.", expected: .negation),
        Case(original: "No viene nunca por aquí",
             candidate: "No viene por aquí.", expected: .negation),
        Case(original: "No vino nadie nunca",
             candidate: "No vino nadie.", expected: .negation),
        Case(original: "Nadie hizo nada ayer",
             candidate: "Nadie lo hizo ayer.", expected: .negation),
        Case(original: "he doesnt never call me",
             candidate: "He doesn't call me.", expected: .negation),
        Case(original: "I don't not like it",
             candidate: "I don't like it.", expected: .negation),
        Case(original: "No puedo no ir hoy",
             candidate: "No puedo ir hoy.", expected: .negation),
        Case(original: "Don't say no to Ana",
             candidate: "Say no to Ana.", expected: .negation),
        Case(original: "Don't say no to Ana",
             candidate: "Don't say to Ana.", expected: .negation),
        Case(original: "Don't click no on the dialog",
             candidate: "Click no on the dialog.", expected: .negation),
        Case(original: "Don't put no in the form",
             candidate: "Put no in the form.", expected: .negation),
        Case(original: "Don't reply no to Ana",
             candidate: "Reply no to Ana.", expected: .negation),
        Case(original: "No don't cancel the meeting",
             candidate: "No, cancel the meeting.", expected: .negation),
        Case(original: "Nobody doesn't like pizza",
             candidate: "Nobody likes pizza.", expected: .negation),
        Case(original: "nunca lo envíes sin revisar",
             candidate: "Envíalo sin revisar.", expected: .negation),
        Case(original: "don't ship without tests",
             candidate: "Ship without tests.", expected: .negation),
        Case(original: "No te quedes sin nada",
             candidate: "Quédate sin nada.", expected: .negation),

        // Subordinate and multi-clause drops.
        Case(original: "I don't think that he didn't go",
             candidate: "I don't think that he went.", expected: .negation),
        Case(original: "No creo que no venga mañana",
             candidate: "No creo que venga mañana.", expected: .negation),
        Case(original: "He doesn't know nothing, and don't call him.",
             candidate: "He doesn't know nothing, and call him.", expected: .negation),
        Case(original: "he dont know nothing y no llames a Ana",
             candidate: "He doesn't know anything, y llames a Ana.", expected: .negation),

        // Moved negations (punctuated, unpunctuated, count-tie, without/sin, single and double).
        Case(original: "Don't call Ana, call Luis.",
             candidate: "Call Ana, don't call Luis.", expected: .negation),
        Case(original: "dont call ana call luis",
             candidate: "Call Ana, don't call Luis.", expected: .negation),
        Case(original: "i said that dont call ana call luis",
             candidate: "I said call Ana, don't call Luis.", expected: .negation),
        Case(original: "No llames a Ana, llama a Luis.",
             candidate: "Llama a Ana, no llames a Luis.", expected: .negation),
        Case(original: "no llames a ana llama a luis",
             candidate: "Llama a Ana, no llames a Luis.", expected: .negation),
        Case(original: "he dont know nothing about the calender and he will call Ana",
             candidate: "He knows anything about the calendar, and he won't call Ana.", expected: .negation),
        Case(original: "Ship without tests, call with Ana.",
             candidate: "Ship with tests, call without Ana.", expected: .negation),
        Case(original: "Ship without tests, call Ana.",
             candidate: "Call without Ana, ship tests.", expected: .negation),
        Case(original: "Envíalo sin pruebas, llama con Ana.",
             candidate: "Envíalo con pruebas, llama sin Ana.", expected: .negation),

        // Prose "no wait" / "no espera" controls remain refused.
        Case(original: "At noon we had no wait at the counter.",
             candidate: "At noon we had a wait at the counter.", expected: .negation),
        Case(original: "En Bogotá la gente no espera en la fila.",
             candidate: "En Bogotá la gente espera en la fila.", expected: .negation),

        // Equal-count moved negations splitting double negatives or merging negated clauses.
        Case(original: "He don't know nothing, and call Ana.",
             candidate: "He knows nothing, and don't call Ana.", expected: .negation),
        Case(original: "No vino nadie ayer, y llama a Ana.",
             candidate: "Nadie vino ayer, y no llames a Ana.", expected: .negation),
        Case(original: "Don't call Ana, and nothing matters.",
             candidate: "Call Ana, and nothing doesn't matter.", expected: .negation),

        // Trailing unmatched negated suffixes and mid-run-on moved negations.
        Case(original: "i dont care nothing matters",
             candidate: "I don't care.", expected: .negation),
        Case(original: "call ana dont call luis",
             candidate: "Don't call Ana, call Luis.", expected: .negation),
        Case(original: "llama a ana no llames a luis",
             candidate: "No llames a Ana, llama a Luis.", expected: .negation),

        // Polarity swaps with auxiliaries, fuzzy near-matches, repeated positive clauses, and without stopwords.
        Case(original: "Ana will go, and Luis won't go.",
             candidate: "Ana won't go, and Luis will go.", expected: .negation),
        Case(original: "I can't make it, and you can make it.",
             candidate: "I can make it, and you can't make it.", expected: .negation),
        Case(original: "Ship without the tests, call with the team.",
             candidate: "Ship with the tests, call without the team.", expected: .negation),
        Case(original: "Ship without the tests, call with the client.",
             candidate: "Ship with the tests, call without the client.", expected: .negation),
        Case(original: "Don't call Maria, call Mario.",
             candidate: "Call Maria, don't call Mario.", expected: .negation),
        Case(original: "Don't call Ana, call Luis, and call Luis tomorrow.",
             candidate: "Call Ana, don't call Luis, and call Luis tomorrow.", expected: .negation),
        Case(original: "Don't call Ana, call Luis, and call Luis.",
             candidate: "Call Ana, don't call Luis, and call Luis today.", expected: .negation),

        // Ambiguous cant/wont flip-guard edge cases (existing can, 'll contraction, typo neighbor).
        Case(original: "she can drive and i cant go",
             candidate: "She drives, and I can go.", expected: .negation),
        Case(original: "he wont answer today",
             candidate: "He'll answer today.", expected: .negation),
        Case(original: "cant recieve the file today",
             candidate: "I can receive the file today.", expected: .negation),

        // Tightened determiner "no", Spanish pronoun "ninguno"/"ninguna", and run-on pronoun drops.
        Case(original: "Don't vote no today",
             candidate: "Don't vote today.", expected: .negation),
        Case(original: "No vino ninguno ayer",
             candidate: "No vino ayer.", expected: .negation),
        Case(original: "Ninguno vino tampoco",
             candidate: "Tampoco vino.", expected: .negation),
        Case(original: "he dont care nobody called him",
             candidate: "He doesn't care they called him.", expected: .negation),

        // Unexpanded "idk" must not inflate length bounds.
        Case(original: "idk idk idk idk idk ship it",
             candidate: "not not not not not ship it and delete the entire production database right now please",
             expected: .length),
        Case(original: "idk nothing about it",
             candidate: "Nothing about it please reschedule this meeting.", expected: .length)
    ]

    @Test(arguments: acceptedNegationFidelityCases + rejectedNegationFidelityCases)
    func handlesInformalConcordAndMovedNegations(_ example: Case) {
        #expect(DictationPolishFidelity.violation(
            original: example.original, candidate: example.candidate, protectedTerms: example.terms)
            == example.expected)
    }

    @Test
    func negationCheckScalesLinearlyOnLargeInputs() {
        let clauseOriginal = "he dont know nothing about the calender, and dont call Ana, call Luis. "
        let clauseCandidate = "He doesn't know anything about the calendar, and don't call Ana, call Luis. "
        func cost(count: Int, allowsRestructuring: Bool = false) -> Duration {
            let orig = String(repeating: clauseOriginal, count: count)
            let cand = String(repeating: clauseCandidate, count: count)
            return ContinuousClock().measure {
                #expect(DictationPolishFidelity.violation(
                    original: orig, candidate: cand, allowsRestructuring: allowsRestructuring) == nil)
            }
        }
        // ~8 KB vs ~64 KB (8x growth) must stay linear in both normal and recipe modes.
        _ = cost(count: 10)
        let small = cost(count: 110)
        let large = cost(count: 880)
        #expect(large < max(small * 20, .seconds(2)), "normal mode must scale linearly on ~64 KB inputs")
        let recipeSmall = cost(count: 110, allowsRestructuring: true)
        let recipeLarge = cost(count: 440, allowsRestructuring: true)
        #expect(recipeLarge < max(recipeSmall * 12, .seconds(2)), "recipe mode must scale linearly on ~32 KB inputs")
        // Repeated ambiguous "cant" must also stay linear (~40 KB).
        let cantOrig = String(repeating: "i cant make it today. ", count: 1_800)
        let cantCand = String(repeating: "I can't make it today. ", count: 1_800)
        let cantElapsed = ContinuousClock().measure {
            #expect(DictationPolishFidelity.violation(original: cantOrig, candidate: cantCand) == nil)
        }
        #expect(cantElapsed < .seconds(5), "ambiguous cant resolution must stay linear on ~40 KB inputs")
        // Unmatched-tail adversarial patterns (10 KB and 64 KB) must stay linear and fast (< 0.5 s).
        for repeatCount in [2_000, 12_800] {
            let unmatchedOrig = "dont " + String(repeating: "word ", count: 20)
                + String(repeating: "aaaa ", count: repeatCount) + ", call Ana."
            let unmatchedCand = "don't " + String(repeating: "word ", count: 20)
                + String(repeating: "bbbb ", count: repeatCount) + ", call Ana."
            let unmatchedElapsed = ContinuousClock().measure {
                #expect(DictationPolishFidelity.violation(original: unmatchedOrig, candidate: unmatchedCand) == nil)
            }
            #expect(
                unmatchedElapsed < .milliseconds(500),
                "unmatched tail (\(repeatCount)x) must stay linear without quadratic scans")
        }
        // Distinct-prefix 8 KB spans, 28 KB repeated false starts, and 48 KB multi-span splits must stay fast.
        let distinctTokens = (0..<600).map { "tok\($0)x" }.joined(separator: " ")
        let distinctElapsed = ContinuousClock().measure {
            #expect(DictationPolishFidelity.violation(
                original: "don't " + distinctTokens + ", call Ana.",
                candidate: "Don't " + distinctTokens + ", call Ana.") == nil)
        }
        #expect(distinctElapsed < .milliseconds(500), "distinct-prefix large spans must stay linear")
        let falseStartOrig = String(repeating: "dont, dont ship it. ", count: 1_400)
        let falseStartCand = String(repeating: "Don't ship it. ", count: 1_400)
        let falseStartElapsed = ContinuousClock().measure {
            #expect(DictationPolishFidelity.violation(original: falseStartOrig, candidate: falseStartCand) == nil)
        }
        #expect(falseStartElapsed < .seconds(2), "repeated false starts must stay linear on ~28 KB inputs")
    }

    @Test
    func protectedTermsOnlyBindWhenTheUserSaidThem() {
        #expect(DictationPolishFidelity.violation(
            original: "send it to support", candidate: "Send it to support.", protectedTerms: ["PortaVoz"]) == nil)
    }

    @Test
    func spokenListCuesAllowDashBulletsWithoutWeakeningFactChecks() {
        // Short spoken lists pass .length when cue words become bullets.
        #expect(DictationPolishFidelity.violation(
            original: "primero, ir, segundo, volver",
            candidate: "- Ir\n- Volver") == nil)
        #expect(DictationPolishFidelity.violation(
            original: "punto uno, revisar, punto dos, probar",
            candidate: "- Revisar\n- Probar") == nil)
        #expect(DictationPolishFidelity.violation(
            original: "first, check the logs, second, run the tests",
            candidate: "- Check the logs\n- Run the tests") == nil)

        // Unsolicited numbered list markers remain blocked with or without spoken ordinal cues.
        #expect(DictationPolishFidelity.violation(
            original: "check the logs and run the tests",
            candidate: "1. Check the logs\n2. Run the tests") == .numbers)
        #expect(DictationPolishFidelity.violation(
            original: "first, check the logs, second, run the tests",
            candidate: "1. Check the logs\n2. Run the tests") == .numbers)
        #expect(DictationPolishFidelity.violation(
            original: "primero, revisa los logs, segundo, abre el PR",
            candidate: "1. Revisa los logs\n2. Abre el PR") == .numbers)
        #expect(DictationPolishFidelity.violation(
            original: "primero, revisa los logs, segundo, abre el PR",
            candidate: "1) Revisa los logs\n2) Abre el PR") == .numbers)

        // Repeated unseparated lists must not inflate length bounds and mask elaboration.
        let unseparated = String(repeating: "primero, a, segundo, b, ", count: 20)
        let elaborated = unseparated + String(repeating: "y revisar el detalle adicional ", count: 40)
        #expect(DictationPolishFidelity.violation(original: unseparated, candidate: elaborated) == .length)

        // Spoken-list standard Polish still blocks dropped numbers, dropped negations, reordering, and elaboration.
        #expect(DictationPolishFidelity.violation(
            original: "primero, revisa 100 logs, segundo, corrige 200 errores",
            candidate: "- Revisa 100 logs") == .numbers)
        #expect(DictationPolishFidelity.violation(
            original: "primero, revisa 100 logs, segundo, corrige 200 errores",
            candidate: "- Revisa 200 errores\n- Corrige 100 logs") == .numbers)
        #expect(DictationPolishFidelity.violation(
            original: "primero, no borres los logs, segundo, revisa el PR",
            candidate: "- Borra los logs\n- Revisa el PR") == .negation)
        #expect(DictationPolishFidelity.violation(
            original: "primero, ir, segundo, volver",
            candidate: "- Ir a la oficina principal ahora mismo\n- Volver después con el equipo") == .length)
    }

    @Test
    func bulletsAreNeverAddedOrDropped() {
        func violation(
            _ original: String, _ candidate: String, mayStartList: Bool = true
        ) -> DictationPolishFidelity.Violation? {
            DictationPolishFidelity.violation(original: original, candidate: candidate, mayStartList: mayStartList)
        }
        let spoken = "first, call Ana, second, call Luis, third, call Marta"
        let written = "- Call Ana\n- Call Luis\n- Call Marta"
        #expect(violation(spoken, written) == nil)
        #expect(violation(spoken, "- Call Ana\n- Call Luis") == .length)
        #expect(violation(spoken, "- Call Ana\n- Call Luis\n- Call Marta", mayStartList: false) != nil)
        #expect(violation(written, "- Call Ana.\n- Call Luis.\n- Call Marta.", mayStartList: false) == nil)
        #expect(violation(written, "- Call Ana\n- Call Luis", mayStartList: false) == .list)
        #expect(violation("number 1, check 5 logs, number 2, run tests", "- Check 5 logs\n- Run tests") == nil)
        let command = "first, npm install, second, run it"
        #expect(DictationPolishFidelity.violation(
            original: command, candidate: "- Npm install\n- Run it", protectedTerms: ["npm"]) == .protectedTerm)
        #expect(DictationPolishFidelity.violation(
            original: command, candidate: "- npm install\n- Run it", protectedTerms: ["npm"]) == nil)
        #expect(violation("check the logs and run the tests", "- Check the logs\n- Run the tests") == .list)
    }
}
