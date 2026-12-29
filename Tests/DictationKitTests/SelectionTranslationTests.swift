import Testing
import DictationKit

struct SelectionTranslationTests {
    @Test(arguments: [
        // Bare plain requests
        ("Translate.", SelectionTranslationRequest.translate(target: nil)),
        ("Translate this.", .translate(target: nil)),
        ("Please translate it.", .translate(target: nil)),
        ("Can you translate the selection?", .translate(target: nil)),
        ("Por favor, tradúcelo.", .translate(target: nil)),
        ("Tradúcela", .translate(target: nil)),
        ("Tradúcelos", .translate(target: nil)),
        ("Tradúcelas.", .translate(target: nil)),
        ("Traduce esto.", .translate(target: nil)),
        ("Traduce el texto.", .translate(target: nil)),
        ("Traduce la selección.", .translate(target: nil)),
        ("¿Puedes traducirlo?", .translate(target: nil)),
        // Explicit English / Spanish targets
        ("Translate this to Spanish.", .translate(target: .spanish)),
        ("Could you please translate it into English?", .translate(target: .english)),
        ("Translate the text in Spanish, please.", .translate(target: .spanish)),
        ("¿Puedes traducir esto al inglés?", .translate(target: .english)),
        ("Tradúcelo al español, por favor.", .translate(target: .spanish)),
        ("Tradúcelas al inglés.", .translate(target: .english)),
        ("Pásalo a inglés.", .translate(target: .english)),
        ("Pásala al español.", .translate(target: .spanish)),
        ("Pásalos a inglés.", .translate(target: .english)),
        ("Pásalas a español.", .translate(target: .spanish)),
        ("Pasa esto a inglés.", .translate(target: .english)),
        ("Ponlo en español.", .translate(target: .spanish)),
        ("Ponla en inglés.", .translate(target: .english)),
        ("Cámbialo al inglés.", .translate(target: .english)),
        ("Cámbiala a español.", .translate(target: .spanish)),
        ("Put this in Spanish.", .translate(target: .spanish)),
        ("Turn it into English.", .translate(target: .english)),
        ("Change this to Spanish.", .translate(target: .spanish)),
        ("Convert it into English.", .translate(target: .english)),
        ("Translate from English to Spanish.", .translate(target: .spanish)),
        ("Tradúcelo del español al inglés.", .translate(target: .english)),
        ("Pásalo de inglés a español.", .translate(target: .spanish)),
        ("¿Puedes pasarlo a inglés?", .translate(target: .english)),
        ("¿Me lo puedes pasar a inglés?", .translate(target: .english)),
        ("¿Puedes ponerlo en español?", .translate(target: .spanish)),
        ("Conviértelos al inglés.", .translate(target: .english)),
        ("Conviértelas al español.", .translate(target: .spanish)),
        ("¿Me los puedes traducir al inglés?", .translate(target: .english)),
        ("¿Lo puedes traducir al español?", .translate(target: .spanish)),
        // Unsupported languages
        ("Translate to French.", .unsupportedLanguage),
        ("Translate from French to Spanish.", .unsupportedLanguage),
        ("Traduce al alemán.", .unsupportedLanguage),
        ("Pásalo a portugués.", .unsupportedLanguage),
        ("Turn it into Italian.", .unsupportedLanguage),
        // Mixed translation + style/edit
        ("Translate it and make it formal.", .unsupportedCombination),
        ("Make it formal and translate to Spanish.", .unsupportedCombination),
        ("Tradúcelo al inglés y hazlo corto.", .unsupportedCombination),
        ("Pásalo a inglés pero más formal.", .unsupportedCombination),
        ("Translate into formal English.", .unsupportedCombination),
        ("Translate this to Spanish, don't translate the code.", .unsupportedCombination),
        ("Tradúcelo al inglés sin traducir los nombres.", .unsupportedCombination),
        // Exclusions and non-translation recipes route to Polish (nil)
        ("Make it formal, don't translate code.", nil),
        ("Make it formal and don't translate code.", nil),
        ("Make it formal and don\u{2019}t translate code.", nil),
        ("Don't put this in Spanish, make it formal.", nil),
        ("Keep it formal and don't change this to Spanish.", nil),
        ("Do not turn it into English.", nil),
        ("Don't switch this to English.", nil),
        ("Make it formal, don't switch to Spanish.", nil),
        ("Hazlo formal, no traducirlo.", nil),
        ("Try not to translate the code.", nil),
        ("No traduzcas los nombres.", nil),
        ("Hazlo formal sin traducir el código.", nil),
        ("Keep the word translate.", nil),
        ("Fix this translation.", nil),
        ("Pásalo a viñetas.", nil),
        ("Turn it into bullets.", nil),
        ("Make it concise.", nil),
        ("   ", nil)
    ] as [(String, SelectionTranslationRequest?)])
    func parsesSpokenInstructions(instruction: String, expected: SelectionTranslationRequest?) {
        #expect(SelectionTranslationRequest.parse(instruction) == expected)
    }

    struct FidelityCase: Sendable, CustomStringConvertible {
        let original: String
        let candidate: String
        var terms: [String] = []
        let expected: DictationPolishFidelity.Violation?
        var description: String { "\(original) -> \(candidate)" }
    }

    static let acceptedTranslations: [FidelityCase] = [
        FidelityCase(original: "Total is 1,250.50 dollars.", candidate: "El total es de 1.250,50 dólares.", expected: nil),
        FidelityCase(original: "Ship 5,000 units today.", candidate: "Envía 5.000 unidades hoy.", expected: nil),
        FidelityCase(original: "Revenue hit 5 billion dollars.", candidate: "Los ingresos alcanzaron 5 mil millones de dólares.",
                     expected: nil),
        FidelityCase(original: "Los ingresos alcanzaron 5 mil millones de dólares.", candidate: "Revenue hit 5 billion dollars.",
                     expected: nil),
        FidelityCase(original: "Revenue was 2.125 million dollars.", candidate: "Los ingresos fueron 2,125 millones de dólares.",
                     expected: nil),
        FidelityCase(original: "Bring 3 laptops.", candidate: "Trae tres portátiles.", expected: nil),
        FidelityCase(original: "Son cinco mil pesos.", candidate: "It is 5,000 pesos.", expected: nil),
        FidelityCase(original: "We need three thousand boxes.", candidate: "Necesitamos 3,000 cajas.", expected: nil),
        FidelityCase(original: "Nos vemos a las tres y media.", candidate: "See you at 3:30.", expected: nil),
        FidelityCase(original: "Nos vemos a las 3 y media.", candidate: "See you at 3:30.", expected: nil),
        FidelityCase(original: "See you at 3:30.", candidate: "Nos vemos a las tres y media.", expected: nil),
        FidelityCase(original: "Nos vemos a las 3 y cuarto.", candidate: "See you at 3:15.", expected: nil),
        FidelityCase(original: "See you at 3:15.", candidate: "Nos vemos a las tres y cuarto.", expected: nil),
        FidelityCase(original: "Meet at quarter past three.", candidate: "Nos vemos a las 3:15.", expected: nil),
        FidelityCase(original: "Llegamos cuarto para las cuatro.", candidate: "We arrive at 3:45.", expected: nil),
        FidelityCase(original: "We arrive at 3:45.", candidate: "Llegamos a quarter to four.", expected: nil),
        FidelityCase(original: "Meet on May first.", candidate: "Reunión el 1 de mayo.", expected: nil),
        FidelityCase(original: "Reunión el 1 de mayo.", candidate: "Meeting on May first.", expected: nil),
        FidelityCase(original: "Of course, don't delete https://secreteo.app or ping @ana about #release.",
                     candidate: "Claro, no borres https://secreteo.app ni avises a @ana sobre #release.",
                     expected: nil),
        FidelityCase(original: "Email ana@example.com about PortaVoz.",
                     candidate: "Escribe a ana@example.com sobre PortaVoz.",
                     terms: ["PortaVoz"], expected: nil),
        FidelityCase(original: "Send three boxes today.", candidate: "Envía tres cajas hoy.", expected: nil),
        FidelityCase(original: "It costs five thousand dollars.", candidate: "Cuesta cinco mil dólares.", expected: nil),
        FidelityCase(original: "This one is better once you finish.", candidate: "Este es mejor cuando termines.",
                     expected: nil),
        FidelityCase(original: "First, send 1 box.", candidate: "Primero, envía 1 caja.", expected: nil),
        FidelityCase(original: "Bring ten laptops.", candidate: "Trae diez portátiles.", expected: nil),
        FidelityCase(original: "Trae diez portátiles.", candidate: "Bring ten laptops.", expected: nil),
        FidelityCase(original: "I have eleven boxes.", candidate: "Tengo once cajas.", expected: nil),
        FidelityCase(original: "Tengo once cajas.", candidate: "I have eleven boxes.", expected: nil),
        FidelityCase(original: "See you at half past ten.", candidate: "Nos vemos a las diez y media.", expected: nil),
        FidelityCase(original: "Nos vemos a las diez y media.", candidate: "See you at half past ten.", expected: nil),
        FidelityCase(original: "Mil gracias por tu ayuda.", candidate: "Thank you so much for your help.",
                     expected: nil),
        FidelityCase(original: "Mil gracias por tu ayuda.", candidate: "A thousand thanks for your help.",
                     expected: nil),
        FidelityCase(original: "Meet on the twenty-first floor.", candidate: "Reunión en el piso vigésimo primero.",
                     expected: nil),
        FidelityCase(original: "It is on the twenty-first floor.", candidate: "Está en el vigésimo primer piso.",
                     expected: nil),
        FidelityCase(original: "Wait one or two hours.", candidate: "Espera una o dos horas.", expected: nil),
        FidelityCase(original: "Espera una o dos horas.", candidate: "Wait one or two hours.", expected: nil),
        FidelityCase(original: "It takes one to three weeks.", candidate: "Toma una a tres semanas.", expected: nil),
        FidelityCase(original: "Toma una a tres semanas.", candidate: "It takes one to three weeks.", expected: nil),
        FidelityCase(original: "Wait one or eight hours.", candidate: "Espera una u ocho horas.", expected: nil),
        FidelityCase(original: "Wait one or two days.", candidate: "Espera un o dos días.", expected: nil),
        FidelityCase(original: "Wait 1 or 2 hours.", candidate: "Espera una o dos horas.", expected: nil),
        FidelityCase(original: "Cuesta dos mil trescientos millones.",
                     candidate: "It costs two billion three hundred million.", expected: nil),
        FidelityCase(original: "Agrega dos y media tazas.", candidate: "Add two and a half cups.", expected: nil),
        FidelityCase(original: "Set a twenty-second timer.", candidate: "Pon un temporizador de veinte segundos.",
                     expected: nil),
        FidelityCase(original: "You may first send 1 box.", candidate: "Primero puedes enviar 1 caja.", expected: nil),
        FidelityCase(original: "Mil gracias. Nos vemos el primero de mayo a las tres y media con dos invitados.",
                     candidate: "Thank you so much. See you on May 1 at 3:30 with two guests.", expected: nil),
        FidelityCase(original: "Pay $5 at 3:30.", candidate: "Paga 5 dólares a las tres y media.", expected: nil)
    ]

    static let rejectedTranslations: [FidelityCase] = [
        FidelityCase(original: "Revenue was 2.125 million dollars.", candidate: "Los ingresos fueron 2,125 dólares.",
                     expected: .numbers),
        FidelityCase(original: "Temperature dropped to -5 degrees.", candidate: "La temperatura bajó a cinco grados.",
                     expected: .numbers),
        FidelityCase(original: "It costs $5 today.", candidate: "Cuesta cinco hoy.", expected: .numbers),
        FidelityCase(original: "Ship 5,000 units today.", candidate: "Envía cinco mil unidades hoy.",
                     expected: .numbers),
        FidelityCase(original: "Revenue hit 5 billion dollars.", candidate: "Los ingresos alcanzaron 5 millones de dólares.",
                     expected: .numbers),
        FidelityCase(original: "Send three boxes.", candidate: "Envía 4 cajas.", expected: .numbers),
        FidelityCase(original: "First, send 1 box.", candidate: "Primero, envía la caja.", expected: .numbers),
        FidelityCase(original: "First, review the notes.", candidate: "Revisa 1 nota.", expected: .numbers),
        FidelityCase(original: "It costs $1 today.", candidate: "Primero, cuesta hoy.", expected: .numbers),
        FidelityCase(original: "Temperature is -1 degrees.", candidate: "Primero, hace frío.", expected: .numbers),
        FidelityCase(original: "It costs $3.30 today.", candidate: "Cuesta tres y media hoy.", expected: .numbers),
        FidelityCase(original: "El vigésimo primero de mayo.", candidate: "May 1.", expected: .numbers),
        FidelityCase(original: "May first, send 1 box.", candidate: "Primero de mayo, envía la caja.", expected: .numbers),
        FidelityCase(original: "Send three boxes today.", candidate: "Envía cuatro cajas hoy.", expected: .numbers),
        FidelityCase(original: "It costs five thousand dollars.", candidate: "Cuesta cinco dólares.", expected: .numbers),
        FidelityCase(original: "Send three boxes today.", candidate: "Envía las cajas hoy.", expected: .numbers),
        FidelityCase(original: "Send the boxes today.", candidate: "Envía cien cajas hoy.", expected: .numbers),
        FidelityCase(original: "Send 2 boxes and three cables.", candidate: "Envía 2 cajas y cincuenta cables.",
                     expected: .numbers),
        FidelityCase(original: "Send twenty boxes today.", candidate: "Envía las cajas hoy.", expected: .numbers),
        FidelityCase(original: "Wait one or two hours.", candidate: "Espera una o cuatro horas.", expected: .numbers),
        FidelityCase(original: "Bring ten laptops.", candidate: "Trae doce portátiles.", expected: .numbers),
        FidelityCase(original: "one hundred hundred hundred hundred hundred billion",
                     candidate: "cien cien cien cien cien mil millones", expected: .numbers),
        FidelityCase(original: "Envía cinco mil, gracias.", candidate: "Send them, thanks.", expected: .numbers),
        FidelityCase(original: "Necesitamos dos mil. Gracias.", candidate: "We need it. Thanks.", expected: .numbers),
        FidelityCase(original: "Envía mil, gracias.", candidate: "Send them, thanks.", expected: .numbers),
        FidelityCase(original: "Bring three. First, check the list.", candidate: "Trae todo. Primero, revisa la lista.",
                     expected: .numbers),
        FidelityCase(original: "Send five hundred. Second, review the report.",
                     candidate: "Envía todo. Segundo, revisa el informe.", expected: .numbers),
        FidelityCase(original: "Bring three or four. First, check the list.",
                     candidate: "Trae todo. Primero, revisa la lista.", expected: .numbers),
        FidelityCase(original: "Bring twenty. First, check the list.",
                     candidate: "Trae todo. Primero, revisa la lista.", expected: .numbers),
        FidelityCase(original: "It takes one to three weeks.", candidate: "Toma tres semanas.", expected: .numbers),
        FidelityCase(original: "Wait one or two hours.", candidate: "Espera dos horas.", expected: .numbers),
        FidelityCase(original: "Espera dos horas.", candidate: "Wait one or two hours.", expected: .numbers),
        FidelityCase(original: "Nos vemos a las tres y media.", candidate: "See you at 3:15.", expected: .numbers),
        FidelityCase(original: "Call two three five.", candidate: "Llama al 10.", expected: .numbers),
        FidelityCase(original: "Open https://secreteo.app/docs now.", candidate: "Abre https://secreteo.app ahora.",
                     expected: .identifiers),
        FidelityCase(original: "Write to ana@example.com today.", candidate: "Escribe a Ana@example.com hoy.",
                     expected: .identifiers),
        FidelityCase(original: "Ping @maria about #release.", candidate: "Avisa a María sobre el lanzamiento.",
                     expected: .identifiers),
        FidelityCase(original: "Send it to PortaVoz support.", candidate: "Envíalo al soporte de Portavoz.",
                     terms: ["PortaVoz"], expected: .protectedTerm),
        FidelityCase(original: "Don't delete these notes.", candidate: "   ", expected: .empty)
    ]

    @Test(arguments: acceptedTranslations + rejectedTranslations)
    func checksCrossLanguageTranslationFidelity(_ example: FidelityCase) {
        #expect(
            DictationPolishFidelity.translationViolation(
                original: example.original, candidate: example.candidate, protectedTerms: example.terms)
                == example.expected)
    }

    @Test
    func protectsOnlyNameLikeReplacementsForTranslation() {
        let replacements = [
            DictationReplacement(trigger: "omw", replacement: "on my way"),
            DictationReplacement(trigger: "ty", replacement: "thank you"),
            DictationReplacement(trigger: "gm", replacement: "Good morning"),
            DictationReplacement(trigger: "pv", replacement: "PortaVoz"),
            DictationReplacement(trigger: "sui", replacement: "SwiftUI"),
            DictationReplacement(trigger: "h2", replacement: "HTTP2"),
            DictationReplacement(trigger: "ai", replacement: "Apple Intelligence")
        ]
        #expect(
            DictationPolishFidelity.nameLikeReplacements(replacements)
                == ["PortaVoz", "SwiftUI", "HTTP2", "Apple Intelligence"])
    }
}
