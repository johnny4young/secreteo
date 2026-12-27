import DictationKit
import XCTest

final class DictationTextRulesTests: XCTestCase {
    func testFillersDisappearInBothLanguagesWithSeamsRepaired() {
        XCTAssertEqual(
            DictationTextRules.apply(
                "Um, hello there uh let's start",
                replacements: [], removeFillers: true),
            "hello there let's start")
        XCTAssertEqual(
            DictationTextRules.apply(
                "eh, dame un momento ehm para revisar",
                replacements: [], removeFillers: true),
            "dame un momento para revisar")
        // A filler right before closing punctuation must not strand a space.
        XCTAssertEqual(
            DictationTextRules.apply(
                "so that works um.", replacements: [], removeFillers: true),
            "so that works.")
    }

    func testFillerRemovalNeverTouchesRealWordsContainingFillerLetters() {
        // "um" inside "summer"/"museum", "eh" inside "vehemente".
        XCTAssertEqual(
            DictationTextRules.apply(
                "summer at the museum was vehemente",
                replacements: [], removeFillers: true),
            "summer at the museum was vehemente")
    }

    func testFillerRemovalKeepsAcronymsCompoundsAndTagQuestions() {
        let kept = [
            "She is in the ER right now.",
            "Uh-huh, I agree.",
            "Qu\u{E9} bonito, \u{BF}eh?",
            "That works, eh?"
        ]
        for text in kept {
            XCTAssertEqual(DictationTextRules.apply(text, replacements: [], removeFillers: true), text)
        }
        XCTAssertEqual(
            DictationTextRules.apply("Er, hello. Um, again", replacements: [], removeFillers: true),
            "hello. again", "a capitalized filler still goes")
    }

    func testFillerFilterOffLeavesTextVerbatim() {
        XCTAssertEqual(
            DictationTextRules.apply(
                "um, as I was saying", replacements: [], removeFillers: false),
            "um, as I was saying")
    }

    func testReplacementsMatchWholeWordsCaseInsensitively() {
        let rules = [DictationReplacement(trigger: "gancho", replacement: "Gancho")]
        XCTAssertEqual(
            DictationTextRules.apply(
                "abre GANCHO y busca gancho, no el desganchado",
                replacements: rules, removeFillers: false),
            "abre Gancho y busca Gancho, no el desganchado")
    }

    func testLongestTriggerWinsOverItsPrefix() {
        let rules = [
            DictationReplacement(trigger: "pull", replacement: "PULL"),
            DictationReplacement(trigger: "pull request", replacement: "PR"),
        ]
        XCTAssertEqual(
            DictationTextRules.apply(
                "open a pull request and pull main",
                replacements: rules, removeFillers: false),
            "open a PR and PULL main")
    }

    func testReplacementsAreSinglePassAndNeverCascade() {
        let rules = [
            DictationReplacement(trigger: "alpha", replacement: "beta"),
            DictationReplacement(trigger: "beta", replacement: "gamma"),
        ]
        XCTAssertEqual(
            DictationTextRules.apply(
                "alpha then beta", replacements: rules, removeFillers: false),
            "beta then gamma",
            "a replacement must not become input to a later rule")
    }

    func testTriggersWithRegexMetacharactersMatchLiterally() {
        let rules = [DictationReplacement(trigger: "c++", replacement: "C++")]
        XCTAssertEqual(
            DictationTextRules.apply(
                "learn c++ today", replacements: rules, removeFillers: false),
            "learn C++ today")
        // A replacement containing template metacharacters stays literal.
        let dollar = [DictationReplacement(trigger: "price", replacement: "$100")]
        XCTAssertEqual(
            DictationTextRules.apply(
                "the price exactly", replacements: dollar, removeFillers: false),
            "the $100 exactly")
    }

    func testCodecRoundTripsAndToleratesGarbage() {
        let rules = [
            DictationReplacement(trigger: "lvgt", replacement: "LVGT"),
            DictationReplacement(trigger: "que es ele", replacement: "QESL"),
        ]
        XCTAssertEqual(
            DictationTextRules.decode(
                replacements: DictationTextRules.encode(rules)),
            rules)
        XCTAssertEqual(DictationTextRules.decode(replacements: "not json"), [])
        XCTAssertEqual(DictationTextRules.decode(replacements: ""), [])
    }

    func testDecodeStoredDistinguishesMissingReadableAndUnreadable() {
        for raw in [nil, "", "   \n\t "] as [String?] {
            let decoded = DictationTextRules.decodeStored(replacements: raw)
            XCTAssertEqual(decoded, .missing)
            XCTAssertEqual(decoded.rules, [])
            XCTAssertEqual(decoded.writableRules, [])
            XCTAssertFalse(decoded.isUnreadable)
        }

        XCTAssertEqual(DictationTextRules.decodeStored(replacements: "[]"), .readable([]))
        let additive = #"[{"trigger":"  sig ","replacement":"Signature","futureField":true}]"#
        let expected = [DictationReplacement(trigger: "sig", replacement: "Signature")]
        let readable = DictationTextRules.decodeStored(replacements: additive)
        XCTAssertEqual(readable, .readable(expected))
        XCTAssertEqual(readable.writableRules, expected)

        let unreadableInputs = [
            "not json",
            #"[{"trigger":"sig""#,
            #"[{"trigger":"a","replacement":"b"},{"trigger":"c"}]"#,
            "{}",
            "null",
            "42"
        ]
        for raw in unreadableInputs {
            let decoded = DictationTextRules.decodeStored(replacements: raw)
            XCTAssertEqual(decoded, .unreadable, raw)
            XCTAssertEqual(decoded.rules, [], raw)
            XCTAssertNil(decoded.writableRules, raw)
            XCTAssertTrue(decoded.isUnreadable, raw)
            XCTAssertEqual(DictationTextRules.decode(replacements: raw), [], raw)
        }
    }

    func testCodecCanonicalizesCorruptOrDuplicateStoredRules() {
        let rules = [
            DictationReplacement(trigger: "  gancho  ", replacement: "old"),
            DictationReplacement(trigger: "", replacement: "dead"),
            DictationReplacement(trigger: "GANCHO", replacement: "Gancho"),
            DictationReplacement(trigger: "keep", replacement: "   "),
        ]
        XCTAssertEqual(
            DictationTextRules.decode(
                replacements: DictationTextRules.encode(rules)),
            [DictationReplacement(trigger: "GANCHO", replacement: "Gancho")])
    }

    func testFillerPassRunsBeforeReplacementsAndResultIsTrimmed() {
        // The user's rule sees the cleaned text, and an edge filler leaves
        // no leading/trailing whitespace behind.
        let rules = [DictationReplacement(trigger: "hello", replacement: "Hi")]
        XCTAssertEqual(
            DictationTextRules.apply(
                "um hello world uh", replacements: rules, removeFillers: true),
            "Hi world")
    }

    func testSpokenCommandsBreakLinesAndAbsorbRecognizerPunctuation() {
        let cases = [
            ("Hola. Nueva línea. Mundo.", "Hola.\nMundo."),
            ("Hola, nueva línea, mundo", "Hola\nmundo"),
            ("Dear team, new paragraph, thanks for waiting.", "Dear team\n\nthanks for waiting."),
            ("Primero punto y aparte segundo", "Primero\n\nsegundo"),
            ("Nuevo párrafo. Listo", "\n\nListo"),
            ("Ship it new line", "Ship it\n")
        ]
        for (heard, typed) in cases {
            XCTAssertEqual(DictationTextRules.apply(heard, replacements: [], removeFillers: false,
                                                    spokenCommands: true), typed, heard)
        }
    }

    func testSpokenCommandsNeedWholePhrasesAndYieldToUserTriggers() {
        XCTAssertEqual(DictationTextRules.apply("the newline character", replacements: [],
                                                removeFillers: false, spokenCommands: true),
                       "the newline character")
        XCTAssertEqual(DictationTextRules.apply("Hola, nueva línea, mundo", replacements: [],
                                                removeFillers: false, spokenCommands: false),
                       "Hola, nueva línea, mundo")
        let rules = [DictationReplacement(trigger: "Nueva línea", replacement: "Nueva Línea Aérea")]
        XCTAssertEqual(DictationTextRules.apply("Vuelo con nueva línea hoy", replacements: rules,
                                                removeFillers: false, spokenCommands: true),
                       "Vuelo con Nueva Línea Aérea hoy")
    }

    func testSpokenCommandsKeepEarlierTrimmingAndWholeWordUserAuthority() {
        let signature = [DictationReplacement(trigger: "sig", replacement: "Best,\nJohn\n")]
        XCTAssertEqual(DictationTextRules.apply("sig", replacements: signature, removeFillers: false,
                                                spokenCommands: true),
                       "Best,\nJohn", "a newline no command produced is trimmed as before")
        XCTAssertEqual(DictationTextRules.apply("Hola nueva li\u{301}nea mundo", replacements: [],
                                                removeFillers: false, spokenCommands: true),
                       "Hola\nmundo", "a decomposed accent still reads as the command")
        let rule = [DictationReplacement(trigger: "aparte", replacement: "Aparte")]
        XCTAssertEqual(DictationTextRules.apply("Punto y aparte", replacements: rule, removeFillers: false,
                                                spokenCommands: true),
                       "Punto y Aparte", "a user trigger inside a phrase keeps it literal")
    }

    func testSpokenCommandsStayLiteralInsideProseAndStillBreakWhenCommanded() {
        let prose = [
            "Lanzamos una nueva línea de crédito.",
            "Lanzamos una nueva li\u{301}nea de cre\u{301}dito.",
            "La nueva línea del metro abre en marzo.",
            "La nueva li\u{301}nea del metro abre en marzo.",
            "Agrega un nuevo párrafo sobre los riesgos.",
            "Agrega un nuevo pa\u{301}rrafo sobre los riesgos.",
            "Each new line of code needs a test.",
            "Abre la nueva línea.",
            "El título del nuevo párrafo es corto.",
            "Every new paragraph matters.",
            "Nueva línea de crédito.",
            "Nuevo párrafo para el informe.",
            "New line for billing.",
            "Eso es un punto y aparte.",
            "He said \"new line\" aloud.",
            "A new line appears.",
            "Done. A new line follows.",
            "Listo. Nueva línea de crédito aprobada."
        ]
        for sentence in prose {
            XCTAssertEqual(
                DictationTextRules.apply(sentence, replacements: [], removeFillers: false, spokenCommands: true),
                sentence, sentence)
        }

        let active = [
            ("Hola, nueva línea, mundo", "Hola\nmundo"),
            ("Hola. Nueva línea. Mundo.", "Hola.\nMundo."),
            ("Ship it new line", "Ship it\n"),
            ("I already told you that new line thanks", "I already told you that\nthanks"),
            ("Una nueva línea, nueva línea", "Una nueva línea\n"),
            ("Nuevo párrafo. Listo", "\n\nListo"),
            ("Primero punto y aparte segundo", "Primero\n\nsegundo"),
            ("Hola nueva li\u{301}nea mundo", "Hola\nmundo"),
            ("Hola, nueva línea, para mañana.", "Hola\npara mañana."),
            ("Uno new paragraph new line dos", "Uno\n\n\ndos"),
            ("Gracias por venir punto y aparte para la próxima reunión", "Gracias por venir\n\npara la próxima reunión"),
            ("Terminamos ayer, punto y aparte de momento no hay más", "Terminamos ayer\n\nde momento no hay más"),
            ("Opción A nueva línea opción B nueva línea opción C", "Opción A\nopción B\nopción C"),
            ("Option A new line option B new line option C", "Option A\noption B\noption C"),
            ("Plan A nueva línea, plan B", "Plan A\nplan B"),
            ("Opción a nueva línea opción b", "Opción a\nopción b"),
            ("One after another new line next item", "One after another\nnext item"),
            ("Dame otro nueva línea gracias", "Dame otro\ngracias"),
            ("Nos vemos a la una nueva línea trae el informe", "Nos vemos a la una\ntrae el informe"),
            ("Hola Juan, nueva línea para mañana", "Hola Juan\npara mañana"),
            ("Dear team. New paragraph for the meeting", "Dear team.\n\nfor the meeting"),
            ("Thanks, new paragraph for tomorrow", "Thanks\n\nfor tomorrow"),
            ("Hola nueva línea nueva línea para mañana", "Hola\n\npara mañana")
        ]
        for (heard, typed) in active {
            XCTAssertEqual(
                DictationTextRules.apply(heard, replacements: [], removeFillers: false, spokenCommands: true),
                typed, heard)
        }
    }

    func testSpokenCommandsStayInsideLongerUserTriggers() {
        let rules = [
            DictationReplacement(trigger: "intro", replacement: "Hi"),
            DictationReplacement(trigger: "intro new line test", replacement: "INTRO"),
            DictationReplacement(trigger: "nueva línea roja", replacement: "LINEA_ROJA"),
            DictationReplacement(trigger: "line items", replacement: "Line Items"),
            DictationReplacement(trigger: "acme new", replacement: "AN")
        ]
        let cases = [
            ("Intro new line test", "INTRO"),
            ("Hola new line items for sale", "Hola\nitems for sale"),
            ("Send to Acme new line thanks", "Send to Acme\nthanks"),
            ("Intro nuevo pa\u{301}rrafo nueva li\u{301}nea roja", "Hi\n\nLINEA_ROJA")
        ]
        for (heard, typed) in cases {
            XCTAssertEqual(
                DictationTextRules.apply(heard, replacements: rules, removeFillers: false, spokenCommands: true),
                typed, heard)
        }
    }

    func testSpokenDomainsBecomeAddressesInBothLanguages() {
        let cases = [
            ("x dot com", "x.com"),
            ("Open X dot com.", "Open x.com."),
            ("Visita github punto com hoy", "Visita github.com hoy"),
            ("www dot apple dot com", "www.apple.com"),
            ("docs punto my-site punto io", "docs.my-site.io"),
            ("Write to claude dot ai, please", "Write to claude.ai, please"),
            ("sat punto gob punto mx", "sat.gob.mx"),
            ("Go to google dot com.", "Go to google.com."),
            ("Entra a amazon punto com y compra", "Entra a amazon.com y compra"),
            ("Visit W W www.apple.com today.", "Visit www.apple.com today."),
            ("Visit W W W dot apple dot com today.", "Visit www.apple.com today."),
            ("Entra a w. w. w. punto google punto com", "Entra a www.google.com"),
            ("Open www dot github dot com now", "Open www.github.com now"),
            ("Visit W.W.W. dot apple dot com", "Visit www.apple.com"),
            ("Visit W. W. www.apple.com today.", "Visit www.apple.com today.")
        ]
        for (heard, typed) in cases {
            XCTAssertEqual(DictationTextRules.apply(heard, replacements: [], removeFillers: false,
                                                    spokenCommands: true, lexicon: Self.lexicon), typed, heard)
        }
    }

    func testSpokenDomainsLeaveProseAndLiteralModeAlone() {
        let prose = [
            "El punto es que no llegó",
            "The dot com bubble burst",
            "La punto com de mi primo",
            "Connect the dots com later",
            "We met at the dot",
            "x dot comedy",
            "La burbuja punto com",
            "Las empresas punto com quebraron",
            "Many dot com companies failed",
            "The early dot com days",
            "She built a polka dot app",
            "W W W wrestling is back",
            "Draw a w w",
            "W W W dot apple dot fr",
            "Visita w w w punto apple punto fr"
        ]
        for text in prose {
            XCTAssertEqual(DictationTextRules.apply(text, replacements: [], removeFillers: false,
                                                    spokenCommands: true, lexicon: Self.lexicon), text)
        }
        XCTAssertEqual(DictationTextRules.apply("x dot com", replacements: [], removeFillers: false,
                                                spokenCommands: false), "x dot com")
    }

    func testSpokenDomainsYieldToUserTriggersAndKeepTrimming() {
        let rules = [DictationReplacement(trigger: "acme dot com", replacement: "ACME.com")]
        XCTAssertEqual(DictationTextRules.apply("Buy at acme dot com", replacements: rules,
                                                removeFillers: false, spokenCommands: true, lexicon: Self.lexicon),
                       "Buy at ACME.com")
        for trigger in ["w w w dot acme dot com", "w www.acme.com"] {
            let spelled = [DictationReplacement(trigger: trigger, replacement: "our site")]
            XCTAssertEqual(DictationTextRules.apply("Visit \(trigger)", replacements: spelled, removeFillers: false,
                                                    spokenCommands: true, lexicon: Self.lexicon),
                           "Visit our site", trigger)
        }
        let signature = [DictationReplacement(trigger: "sig", replacement: "Best\n")]
        XCTAssertEqual(DictationTextRules.apply("x dot com sig", replacements: signature,
                                                removeFillers: false, spokenCommands: true, lexicon: Self.lexicon),
                       "x.com Best", "an address is not a break the user asked for")
    }

    func testSpokenDomainsStayWordsWhereTheDictionaryIsMissing() {
        let missing = DictationLexicon { _, _ in nil }
        let cases = [
            ("Visita github punto com", "Visita github punto com"),
            ("Many dot com companies", "Many dot com companies"),
            ("Open x dot com.", "Open x.com.")
        ]
        for (heard, typed) in cases {
            XCTAssertEqual(DictationTextRules.apply(heard, replacements: [], removeFillers: false,
                                                    spokenCommands: true, lexicon: missing), typed, heard)
        }
    }

    /// A fixed dictionary, so the result never depends on the language assets a Mac has.
    private static let lexicon = DictationLexicon { word, spanish in
        (spanish ? ["burbuja", "empresas", "era", "punto"] : ["many", "early", "polka", "google", "apple", "the", "www"])
            .contains(word)
    }
}
