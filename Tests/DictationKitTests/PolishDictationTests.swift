import Testing
import DictationKit

struct PolishDictationTests {
    private struct Polisher: DictationTextPolishing {
        let reply: @Sendable (String) async throws -> String

        func polish(_ text: String, recipe: String?, vocabulary _: [String]) async throws -> String { try await reply(text) }
    }

    private struct Failure: Error {}

    private func polish(
        _ text: String, timeout: Duration = .seconds(5), terms: [String] = [],
        reply: @escaping @Sendable (String) async throws -> String
    ) async -> DictationPolishOutcome {
        await PolishDictation(polisher: Polisher(reply: reply), timeout: timeout)(text, protectedTerms: terms)
    }

    @Test
    func aFaithfulRewriteIsPasted() async {
        let outcome = await polish("so we ship it tomorrow") { _ in "  So we ship it tomorrow.\n" }
        #expect(outcome == .polished("So we ship it tomorrow."))
    }

    @Test
    func shortAndLongDictationsNeverReachTheEngine() async {
        let short = await polish("ship it") { _ in Issue.record("called"); return "" }
        #expect(short == .kept(.tooShort))
        let long = await polish(String(repeating: "word ", count: 401)) { _ in Issue.record("called"); return "" }
        #expect(long == .kept(.tooLong))
    }

    @Test
    func anUnavailableEngineKeepsItsReason() async {
        let outcome = await polish("so we ship it tomorrow") { _ in
            throw DictationPolishUnavailable(reason: "Apple Intelligence is off.")
        }
        #expect(outcome == .kept(.unavailable("Apple Intelligence is off.")))
    }

    @Test
    func failuresAndChangedFactsKeepTheCleanText() async {
        #expect(await polish("so we ship it tomorrow") { _ in throw Failure() } == .kept(.failed))
        #expect(await polish("don't ship it tomorrow") { _ in "Ship it tomorrow." }
            == .kept(.changedMeaning(.negation)))
        #expect(await polish("send it to PortaVoz now", terms: ["PortaVoz"]) { _ in "Send it to Portavoz now." }
            == .kept(.changedMeaning(.protectedTerm)))
    }

    @Test
    func amountsTheModelSpellsOutAreWrittenAgain() async {
        #expect(await polish("it costs $20.50 today") { _ in "It costs twenty dollars and fifty cents today." }
            == .polished("It costs $20.50 today."))
        #expect(await polish("hubo un descuento de 35% ayer") { _ in
            "Hubo un descuento de treinta y cinco por ciento ayer."
        } == .polished("Hubo un descuento de 35% ayer."))
        #expect(await polish("it costs $20.50 today") { _ in "It costs thirty dollars today." }
            == .kept(.changedMeaning(.numbers)))
        // Words the user kept stay words, in a selection or after "literal".
        #expect(await polish("it costs twenty dollars today") { _ in "It costs twenty dollars today." }
            == .polished("It costs twenty dollars today."))
        #expect(await polish("type twenty dollars today", terms: ["twenty dollars"]) { _ in "Type $20 today." }
            == .kept(.changedMeaning(.numbers)))
    }

    @Test(arguments: [
        ("it costs $20 today", "It costs twenty euros today."), ("it costs $20 today", "It costs €20 today."),
        ("it costs $20 today", "It costs 20 today."), ("it costs 20 today", "It costs $20 today."),
        ("it grew by 5% today", "It grew by $5 today."), ("un modelo de 600M parámetros", "Un modelo de 600B parámetros."),
        ("a model with 600 million parameters", "A model with 600B parameters."),
        ("a model with 600M parameters", "A model with six hundred billion parameters."),
        ("we need 5 to 10 million dollars", "We need $5 to €10 million."),
        ("we need 5 to 10 million dollars", "We need $5K to $10 million."),
        ("it costs $20 and €30 today", "It costs €20 and $30 today.")
    ])
    func aRewriteKeepsTheUnitOfEveryAmount(_ original: String, _ reply: String) async {
        #expect(await polish(original) { _ in reply } == .kept(.changedMeaning(.numbers)))
        #expect(DictationPolishFidelity.violation(
            original: "it costs 20 dollars", candidate: "It costs 20 pesos.") == .numbers)
    }

    @Test(arguments: [
        ("it costs $20 today", "It costs 20 dollars today."), ("la venta subió 35% ayer", "La venta subió 35 por ciento ayer."),
        ("it costs 20 to 30 dollars today", "It costs $20 to $30 today."),
        ("the model has 7b parameters", "The model has 7B parameters."),
        ("we raised 5 million dollars today", "We raised $5M today."),
        ("we need 5 to 10 million dollars", "We need $5 to $10 million."),
        ("we need 5 to 10 million dollars", "We need $5–10 million."),
        ("pide entre 5 y 10 millones de dólares", "Pide entre $5 y $10 millones."),
        ("cuesta $50,000 al mes", "Cuesta 50,000 pesos al mes."), ("entre 20 y 30 pesos", "Entre $20 y $30."),
        ("me debe 500 pesos mexicanos", "Me debe $500 pesos mexicanos."),
        ("fueron 1.500 millones de pesos", "Fueron $1.500 millones."),
        ("he gave me a 20 dollar bill", "He gave me a 20-dollar bill."),
        ("a 10 percent increase this year", "A 10-percent increase this year."),
        ("it cost 20 US dollars in total", "It cost US$20 in total."), ("it cost 50 Canadian dollars", "It cost CA$50."),
        ("I have 20 more dollars", "I have $20 more."), ("it costs £20 today", "It costs 20 pounds today.")
    ])
    func aRewriteMayWriteAUnitAnotherWay(_ original: String, _ reply: String) async {
        #expect(await polish(original) { _ in reply } == .polished(reply))
    }

    @Test
    func aLiteralPhraseMayStartASentence() async {
        func polished(_ reply: String) async -> DictationPolishOutcome {
            await PolishDictation(polisher: Polisher { _ in reply })(
                "new line means a break", literalPhrases: ["new line"])
        }
        #expect(await polished("New line means a break.") == .polished("New line means a break."))
        #expect(await polished("Newline means a break.") == .kept(.changedMeaning(.protectedTerm)))
    }

    @Test
    func aSlowEngineTimesOut() async {
        let outcome = await polish("so we ship it tomorrow", timeout: .milliseconds(50)) { text in
            try await Task.sleep(for: .seconds(30))
            return text
        }
        #expect(outcome == .kept(.timedOut))
    }

    /// With spoken corrections on, Clean leaves the amount in words, so its unit is checked there too.
    @Test(arguments: [
        ("it costs twenty dollars today", "It costs twenty dollars today.", true),
        ("it costs twenty dollars today", "It costs 20 dollars today.", true),
        ("cuesta veinte pesos hoy", "Cuesta 20 pesos hoy.", true),
        ("we grew twenty percent today", "We grew twenty percent today.", true),
        ("it costs in euros twenty today", "It costs twenty euros today.", true),
        ("between twenty and thirty dollars today", "Between twenty dollars and thirty dollars today.", true),
        ("it costs twenty dollars today", "It costs twenty euros today.", false),
        ("it costs twenty dollars today", "It costs 20 euros today.", false),
        ("it costs twenty dollars today", "It costs €20 today.", false),
        ("it costs twenty dollars today", "It costs twenty percent today.", false),
        ("it costs five million dollars today", "It costs five billion dollars today.", false)
    ])
    func anAmountInWordsKeepsItsUnit(_ clean: String, _ rewrite: String, _ isAccepted: Bool) {
        #expect((DictationPolishFidelity.violation(original: clean, candidate: rewrite) == nil) == isAccepted)
    }

    @Test
    func contextTermsForwardWithoutBecomingProtectedAndAllowSegmentAdjustedLength() async {
        actor Capture {
            var contextTerms: [String] = []
            func record(_ terms: [String]) { contextTerms = terms }
        }
        struct ContextPolisher: DictationTextPolishing {
            let capture: Capture
            let reply: @Sendable (String) -> String

            func polish(_ text: String, recipe _: String?, vocabulary _: [String]) async throws -> String { reply(text) }

            func polish(
                _ text: String,
                recipe _: String?,
                vocabulary _: [String],
                accentCorrections _: [DictationReplacement],
                contextTerms: [String]
            ) async throws -> String {
                await capture.record(contextTerms)
                return reply(text)
            }
        }

        let capture = Capture()
        let camelOutcome = await PolishDictation.$contextTerms.withValue(["DictationCapsuleView"]) {
            await PolishDictation(polisher: ContextPolisher(capture: capture) { _ in "Open DictationCapsuleView" })(
                "open dictation capsule view")
        }
        #expect(camelOutcome == .polished("Open DictationCapsuleView"))
        #expect(await capture.contextTerms == ["DictationCapsuleView"])

        let snakeOutcome = await PolishDictation.$contextTerms.withValue(["user_profile_view"]) {
            await PolishDictation(polisher: ContextPolisher(capture: capture) { _ in "Open user_profile_view" })(
                "open user profile view")
        }
        #expect(snakeOutcome == .polished("Open user_profile_view"))

        let casingOutcome = await PolishDictation.$contextTerms.withValue(["DictationCapsuleView"]) {
            await PolishDictation(polisher: ContextPolisher(capture: capture) { _ in "Open DictationCapsuleView now" })(
                "open dictationcapsuleview now")
        }
        #expect(casingOutcome == .polished("Open DictationCapsuleView now"))

        // Context terms are never added to allProtected, so changing their casing never raises .protectedTerm.
        let recased = await PolishDictation.$contextTerms.withValue(["DictationCapsuleView"]) {
            await PolishDictation(polisher: ContextPolisher(capture: capture) { _ in "Open dictationcapsuleview now" })(
                "open DictationCapsuleView now")
        }
        #expect(recased == .polished("Open dictationcapsuleview now"))

        // Unrelated shortening is still rejected as .length.
        let shortened = DictationPolishFidelity.violation(
            original: "please send the full quarterly report tomorrow morning",
            candidate: "Send it.",
            rules: .init(contextTerms: ["DictationCapsuleView"]))
        #expect(shortened == .length)

        // Duplicate context terms must not inflate segment count.
        let duplicateAttempt = DictationPolishFidelity.violation(
            original: "open dictation capsule view please check everything carefully",
            candidate: "Open DictationCapsuleView",
            rules: .init(contextTerms: ["DictationCapsuleView", "dictationcapsuleview"]))
        #expect(duplicateAttempt == .length)

        // Curly apostrophes normalize identically to straight apostrophes (no spurious +1 segment delta).
        let curlyApostrophe = DictationPolishFidelity.violation(
            original: "ask o brien about everything tomorrow morning",
            candidate: "Ask O\u{2019}Brien",
            rules: .init(contextTerms: ["O\u{2019}Brien"]))
        #expect(curlyApostrophe == .length)
    }
}
