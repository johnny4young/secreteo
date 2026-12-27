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
        // Unsupported languages
        ("Translate to French.", .unsupportedLanguage),
        ("Traduce al alemán.", .unsupportedLanguage),
        ("Pásalo a portugués.", .unsupportedLanguage),
        ("Turn it into Italian.", .unsupportedLanguage),
        // Mixed translation + style/edit
        ("Translate it and make it formal.", .unsupportedCombination),
        ("Make it formal and translate to Spanish.", .unsupportedCombination),
        ("Tradúcelo al inglés y hazlo corto.", .unsupportedCombination),
        ("Pásalo a inglés pero más formal.", .unsupportedCombination),
        ("Translate into formal English.", .unsupportedCombination),
        // Exclusions and non-translation recipes route to Polish (nil)
        ("Make it formal, don't translate code.", nil),
        ("Make it formal and don't translate code.", nil),
        ("Make it formal and don\u{2019}t translate code.", nil),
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
        FidelityCase(original: "Send three boxes today.", candidate: "Envía tres cajas hoy.", expected: nil)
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
