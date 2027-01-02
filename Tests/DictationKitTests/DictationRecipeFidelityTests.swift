import DictationKit
import Testing

struct DictationRecipeFidelityTests {
    @Test
    func aRecipeMayRestructureButNeverChangeFacts() {
        let original = "ship the 3 fixes on friday and email ana@example.com, don't forget the tests"
        let bullets = "- Ship the 3 fixes on Friday.\n- Email ana@example.com.\n- Don't forget the tests."
        #expect(DictationPolishFidelity.violation(
            original: original, candidate: bullets, allowsRestructuring: true) == nil)
        let numbered = "1. Ship the 3 fixes on Friday.\n2. Email ana@example.com.\n3. Don't forget the tests."
        #expect(DictationPolishFidelity.violation(
            original: original, candidate: numbered, allowsRestructuring: true) == nil)
        let changed = "- Ship the 4 fixes on Friday.\n- Email ana@example.com.\n- Don't forget the tests."
        #expect(DictationPolishFidelity.violation(
            original: original, candidate: changed, allowsRestructuring: true) == .numbers)
        let lostNegation = "- Ship the 3 fixes on Friday.\n- Email ana@example.com.\n- Forget the tests."
        #expect(DictationPolishFidelity.violation(
            original: original, candidate: lostNegation, allowsRestructuring: true) == .negation)
    }

    @Test
    func restructuringAllowsReorderedAmountsButStillChecksValuesAndNegationCounts() {
        let transfers = "Transfiere 500 a Ana y 300 a Luis"
        let reordered = "- Transfiere 300 a Luis.\n- Transfiere 500 a Ana."
        #expect(DictationPolishFidelity.violation(
            original: transfers, candidate: reordered, allowsRestructuring: true) == nil)
        let altered = "- Transfiere 350 a Luis.\n- Transfiere 500 a Ana."
        #expect(DictationPolishFidelity.violation(
            original: transfers, candidate: altered, allowsRestructuring: true) == .numbers)

        let spokenList = "tengo tareas, uno, llamar a Ana, dos, enviar el contrato, tres, pagar la factura"
        #expect(DictationPolishFidelity.violation(
            original: spokenList, candidate: "- Llamar a Ana\n- Enviar el contrato\n- Pagar la factura",
            allowsRestructuring: true) == nil)

        let repeatedAmounts = String(repeating: "x two ", count: 160) + String(repeating: "x three ", count: 120)
        let reorderedAmounts = String(repeating: "x 3 ", count: 120) + String(repeating: "x 2 ", count: 160)
        let elapsed = ContinuousClock().measure {
            #expect(DictationPolishFidelity.violation(
                original: repeatedAmounts + "x", candidate: reorderedAmounts + "x", allowsRestructuring: true) == nil)
        }
        #expect(elapsed < .seconds(5), "the check runs after Polish spent its deadline")

        let twoNegations = "No le mandes el contrato a Ana y no canceles la reunión"
        let droppedOne = "- Mándale el contrato a Ana.\n- No canceles la reunión."
        #expect(DictationPolishFidelity.violation(
            original: twoNegations, candidate: droppedOne, allowsRestructuring: true) == .negation)
    }

    @Test
    func restructuringAcceptsSingleClauseConcordAndRefusesRunOnDropsAndMoves() {
        let concordBullets = "he dont know nothing about the calender and dont forget the tests"
        let reorderedConcord = "- Don't forget the tests.\n- He doesn't know anything about the calendar."
        #expect(DictationPolishFidelity.violation(
            original: concordBullets, candidate: reorderedConcord, allowsRestructuring: true) == nil)

        let runOnOriginal = "i dont care nothing matters"
        let runOnDropped = "- Nothing matters.\n- I care."
        #expect(DictationPolishFidelity.violation(
            original: runOnOriginal, candidate: runOnDropped, allowsRestructuring: true) == .negation)

        let movedOriginal = "dont call ana call luis"
        let movedBullets = "- Call Ana.\n- Don't call Luis."
        #expect(DictationPolishFidelity.violation(
            original: movedOriginal, candidate: movedBullets, allowsRestructuring: true) == .negation)
        let movedReorderedBullets = "- Don't call Luis.\n- Call Ana."
        #expect(DictationPolishFidelity.violation(
            original: movedOriginal, candidate: movedReorderedBullets, allowsRestructuring: true) == .negation)

        #expect(DictationPolishFidelity.violation(
            original: "i dont care nothing matters", candidate: "- I don't care.",
            allowsRestructuring: true) == .negation)
        #expect(DictationPolishFidelity.violation(
            original: "dont ship alpha nothing works call beta", candidate: "- Nothing works.\n- Call beta.",
            allowsRestructuring: true) == .negation)
        #expect(DictationPolishFidelity.violation(
            original: "he dont know nothing tell nobody about the bug", candidate: "- He doesn't know anything.",
            allowsRestructuring: true) == .negation)
    }
}

struct PolishDictationRecipeTests {
    private struct Echo: DictationTextPolishing {
        let reply: @Sendable (String, String?) -> String
        func polish(_ text: String, recipe: String?, vocabulary _: [String]) async throws -> String { reply(text, recipe) }
    }

    @Test
    func theRecipeReachesTheEngineAndUnlocksStructure() async {
        let polish = PolishDictation(polisher: Echo { _, recipe in
            recipe == "bullets" ? "- Ship the fix.\n- Then write the release notes for everyone." : "unused"
        })
        #expect(await polish("ship the fix then notes", recipe: "bullets")
            == .polished("- Ship the fix.\n- Then write the release notes for everyone."))
        let conservative = PolishDictation(polisher: Echo { _, _ in
            "- Ship the fix.\n- Then write the release notes for everyone."
        })
        #expect(await conservative("ship the fix then notes") == .kept(.changedMeaning(.length)))
    }
}
