import Foundation
import Testing

@testable import DictationKit

struct DictationCleanListsTests {
    @Test
    func formatsSpanishOrdinalLists() {
        let cases: [(String, String)] = [
            (
                "primero, revisar los logs, segundo, correr el benchmark",
                "- Revisar los logs\n- Correr el benchmark"
            ),
            (
                "primero, revisar los logs, segundo, correr el benchmark, tercero, abrir el PR",
                "- Revisar los logs\n- Correr el benchmark\n- Abrir el PR"
            ),
            (
                "primero, diseñar; segundo, implementar; tercero, probar; cuarto, publicar.",
                "- Diseñar\n- Implementar\n- Probar\n- Publicar."
            ),
            (
                "primero, revisar logs, y segundo, correr pruebas",
                "- Revisar logs\n- Correr pruebas"
            ),
            (
                "primero, no borres los logs, segundo, no hagas push",
                "- No borres los logs\n- No hagas push"
            ),
            (
                "primero: revisar los logs, segundo: correr pruebas, tercero: desplegar",
                "- Revisar los logs\n- Correr pruebas\n- Desplegar"
            ),
            (
                "primero - revisar los logs, segundo - abrir el PR",
                "- Revisar los logs\n- Abrir el PR"
            )
        ]
        for (input, expected) in cases {
            #expect(DictationCleanLists.applying(to: input) == expected, "input: \(input)")
            #expect(DictationCleanLists.containsSpokenListCue(in: input), "input: \(input)")
        }
    }

    @Test
    func formatsEnglishAndCodeSwitchedOrdinalLists() {
        let cases: [(String, String)] = [
            (
                "first, check the logs, second, run the benchmark",
                "- Check the logs\n- Run the benchmark"
            ),
            (
                "first, check the logs, second, run the benchmark, third, open the PR",
                "- Check the logs\n- Run the benchmark\n- Open the PR"
            ),
            (
                "first, design; second, build; third, test; fourth, release!",
                "- Design\n- Build\n- Test\n- Release!"
            ),
            (
                "primero, check the logs, segundo, run the benchmark, and tercero, open the PR",
                "- Check the logs\n- Run the benchmark\n- Open the PR"
            ),
            (
                "first, revisar iOS build, second, update API docs",
                "- Revisar iOS build\n- Update API docs"
            ),
            (
                "first, check https://secreteo.app, second, visit secreteo.app",
                "- Check https://secreteo.app\n- Visit secreteo.app"
            )
        ]
        for (input, expected) in cases {
            #expect(DictationCleanLists.applying(to: input) == expected, "input: \(input)")
            #expect(DictationCleanLists.containsSpokenListCue(in: input), "input: \(input)")
        }
    }

    @Test
    func formatsLabeledNumberListsWithoutMixingFamilies() {
        let cases: [(String, String)] = [
            (
                "punto uno, revisar logs, punto dos, correr pruebas",
                "- Revisar logs\n- Correr pruebas"
            ),
            (
                "número uno, diseñar, número dos, implementar, numero tres, probar",
                "- Diseñar\n- Implementar\n- Probar"
            ),
            (
                "number one, check logs, number two, run tests",
                "- Check logs\n- Run tests"
            ),
            (
                "point 1, check logs, point 2, run tests, item 3, open PR",
                "- Check logs\n- Run tests\n- Open PR"
            )
        ]
        for (input, expected) in cases {
            #expect(DictationCleanLists.applying(to: input) == expected, "input: \(input)")
            #expect(DictationCleanLists.containsSpokenListCue(in: input), "input: \(input)")
        }

        let mixed = "primero, revisar logs, numero dos, correr pruebas"
        #expect(DictationCleanLists.applying(to: mixed) == mixed)
        #expect(!DictationCleanLists.containsSpokenListCue(in: mixed))
    }

    @Test
    func formatsLeadInSentencesAndMultipleLists() {
        let cases: [(String, String)] = [
            (
                "Plan de hoy: primero, revisar logs, segundo, abrir PR.",
                "Plan de hoy:\n- Revisar logs\n- Abrir PR."
            ),
            (
                "Para hoy, primero, revisar logs, segundo, abrir PR.",
                "Para hoy:\n- Revisar logs\n- Abrir PR."
            ),
            (
                "Necesito dos cosas. Primero, revisar logs. Segundo, abrir PR.",
                "Necesito dos cosas.\n- Revisar logs.\n- Abrir PR."
            ),
            (
                "Para hoy:\nprimero, revisar logs, segundo, abrir PR",
                "Para hoy:\n- Revisar logs\n- Abrir PR"
            ),
            (
                "Primero, a, segundo, b. Luego otra lista: primero, c, segundo, d.",
                "- A\n- B.\nLuego otra lista:\n- C\n- D."
            ),
            (
                "Para hoy \u{2014} primero, revisar logs, segundo, abrir PR",
                "Para hoy:\n- Revisar logs\n- Abrir PR"
            ),
            (
                "Wait - first, check logs, second, run tests",
                "Wait:\n- Check logs\n- Run tests"
            ),
            (
                "Primero, a, segundo, b, primero, c, segundo, d",
                "- A\n- B\n- C\n- D"
            ),
            (
                "Primero, a, segundo, visit example.com, primero, c, segundo, d",
                "- A\n- Visit example.com\n- C\n- D"
            ),
            (
                "Primero, a, segundo, check v1.2, primero, c, segundo, d",
                "- A\n- Check v1.2\n- C\n- D"
            ),
            (
                "Primero, a, segundo, check example.com. Luego otra lista: primero, c, segundo, d.",
                "- A\n- Check example.com.\nLuego otra lista:\n- C\n- D."
            )
        ]
        for (input, expected) in cases {
            #expect(DictationCleanLists.applying(to: input) == expected, "input: \(input)")
        }
    }

    @Test
    func preservesProseNarrativeAndNegativeCases() {
        let unchanged = [
            "primero revisa si funciona",
            "segundo, B, primero, A",
            "primero, A, tercero, C",
            "Ana llegó primero, Pedro, segundo, y Luis, tercero.",
            "She finished first, Ana, second, and Luis, third.",
            "Y primero, revisar logs, segundo, abrir PR.",
            "¿Primero, revisamos logs, segundo, abrimos el PR?",
            "si primero revisas X, después Y",
            "si primero, revisas X, segundo, revisas Y",
            "when first, check X, second, check Y",
            "my first draft, my second draft",
            "first draft, second draft",
            "por segundo año",
            "primero de mayo",
            "a first step, a second step",
            "primero; segundo",
            "primero, , segundo, algo",
            "\"primero, revisar, segundo, probar\"",
            "use `primero, revisar, segundo, probar` here",
            "```sh\nprimero, revisar, segundo, probar\n```",
            "- Primero, revisar, segundo, probar",
            "first-class support, second-hand notes",
            "1. Primero, revisar\n2. Segundo, probar",
            "se\u{0301}ptimo, no cue one, octavo, still none"
        ]
        for input in unchanged {
            #expect(DictationCleanLists.applying(to: input) == input, "input: \(input)")
            #expect(!DictationCleanLists.containsSpokenListCue(in: input), "input: \(input)")
        }
    }

    @Test
    func respectsLiteralCodeModeClaimedTriggersExcludedRangesAndIdempotency() {
        let input = "primero, revisar logs, segundo, abrir PR"
        let expected = "- Revisar logs\n- Abrir PR"

        #expect(DictationTextRules.apply(
            input, replacements: [], removeFillers: false, spokenCommands: true) == expected)
        #expect(DictationTextRules.apply(
            input, replacements: [], removeFillers: false, spokenCommands: false) == input)
        #expect(DictationTextRules.apply(
            input, replacements: [], removeFillers: false, spokenCommands: true,
            preservesCodeTokens: true) == input)

        // Claimed trigger anywhere in the sequence fails closed for the whole list.
        #expect(DictationTextRules.apply(
            input,
            replacements: [DictationReplacement(trigger: "primero", replacement: "FIRST")],
            removeFillers: false, spokenCommands: true) == "FIRST, revisar logs, segundo, abrir PR")
        #expect(DictationTextRules.apply(
            input,
            replacements: [DictationReplacement(trigger: "segundo", replacement: "SECOND")],
            removeFillers: false, spokenCommands: true) == "primero, revisar logs, SECOND, abrir PR")

        // Excluded range overlapping a cue fails closed for the whole list.
        let secondRange = input.range(of: "segundo")!
        #expect(DictationCleanLists.applying(to: input, excludedRanges: [secondRange]) == input)

        // Decomposed accents map excludedRanges cleanly onto NFD input.
        let nfd = "se\u{0301}ptimo"
        let listNFD = "primero, uno, segundo, dos, tercero, tres, cuarto, cuatro, quinto, cinco, "
            + "sexto, seis, \(nfd), siete"
        let nfdRange = listNFD.range(of: nfd)!
        #expect(DictationCleanLists.applying(to: listNFD, excludedRanges: [nfdRange]) == listNFD)

        // Idempotent when applied twice.
        #expect(DictationCleanLists.applying(to: expected) == expected)

        // List output never gets wrapped in inverted question marks.
        let questionList = "primero, podemos lanzar hoy, segundo, abrimos el PR"
        #expect(DictationTextRules.apply(
            questionList, replacements: [], removeFillers: false, spokenCommands: true)
            == "- Podemos lanzar hoy\n- Abrimos el PR")

        // "primero punto y coma segundo" stays punctuation only.
        #expect(DictationTextRules.apply(
            "primero punto y coma segundo", replacements: [], removeFillers: false, spokenCommands: true)
            == "primero; segundo")
    }

    @Test
    func scalesLinearlyOnLargeInputs() {
        let base = "primero, revisar los logs, segundo, correr el benchmark, tercero, abrir el PR. "
        let input8K = String(repeating: base, count: 110) // ~8.6K chars
        let input16K = String(repeating: base, count: 220) // ~17.2K chars
        let prose16K = String(repeating: "este es un texto largo sin listas ni comandos. ", count: 350)

        let out8K = DictationCleanLists.applying(to: input8K)
        let out16K = DictationCleanLists.applying(to: input16K)
        let outProse = DictationCleanLists.applying(to: prose16K)

        #expect(out8K.contains("- Revisar los logs\n- Correr el benchmark\n- Abrir el PR."))
        #expect(out16K.components(separatedBy: "- Revisar los logs").count - 1 == 220)
        #expect(outProse == prose16K)
        #expect(!DictationCleanLists.containsSpokenListCue(in: prose16K))
        #expect(DictationCleanLists.containsSpokenListCue(in: input16K))

        let clock = ContinuousClock()
        let elapsed = clock.measure {
            _ = DictationCleanLists.applying(to: input16K)
            _ = DictationCleanLists.applying(to: prose16K)
        }
        #expect(elapsed < .seconds(2))

        // Unseparated repeated lists on one line must stay linear in output size.
        let unseparated = String(repeating: "primero, a, segundo, b, ", count: 320)
        let outUnseparated = DictationCleanLists.applying(to: unseparated)
        #expect(outUnseparated.count <= unseparated.count)
        #expect(outUnseparated.components(separatedBy: "- A\n- B").count - 1 == 320)
    }

    @Test
    func handlesTenItemLimitAndIgnoresEleventhOrdinal() {
        let ten = "primero, a, segundo, b, tercero, c, cuarto, d, quinto, e, "
            + "sexto, f, s\u{E9}ptimo, g, octavo, h, noveno, i, d\u{E9}cimo, j"
        let expected = "- A\n- B\n- C\n- D\n- E\n- F\n- G\n- H\n- I\n- J"
        #expect(DictationCleanLists.applying(to: ten) == expected)
    }
}
