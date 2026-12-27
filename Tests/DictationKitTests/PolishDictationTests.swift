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
    func aSlowEngineTimesOut() async {
        let outcome = await polish("so we ship it tomorrow", timeout: .milliseconds(50)) { text in
            try await Task.sleep(for: .seconds(30))
            return text
        }
        #expect(outcome == .kept(.timedOut))
    }

    @Test
    func postPolishFormatsSpokenQuantitiesAndGuardsHallucinations() async {
        let dollars = await PolishDictation(polisher: Polisher { _ in
            "It costs twenty dollars and fifty cents today."
        })("it costs $20.50 today", formatSpokenQuantities: true)
        #expect(dollars == .polished("It costs $20.50 today."))

        let percent = await PolishDictation(polisher: Polisher { _ in
            "Hubo un descuento de treinta y cinco por ciento."
        })("hubo un descuento de 35%", formatSpokenQuantities: true)
        #expect(percent == .polished("Hubo un descuento de 35%."))

        // Hallucinated amount still fails fidelity as .numbers.
        let hallucinated = await PolishDictation(polisher: Polisher { _ in
            "It costs thirty dollars today."
        })("it costs $20.50 today", formatSpokenQuantities: true)
        #expect(hallucinated == .kept(.changedMeaning(.numbers)))

        // Selection Rewrite leaves formatSpokenQuantities off by default.
        let defaultOff = await PolishDictation(polisher: Polisher { _ in
            "It costs twenty dollars today."
        })("it costs twenty dollars today")
        #expect(defaultOff == .polished("It costs twenty dollars today."))
    }

    @Test
    func postPolishFallsBackToRawCandidateWhenFormattedNumberFailsFidelity() async {
        // Clean left disfluent "twenty, um, dollars" unformatted; Polish removed "um" -> "twenty dollars".
        // Formatting to "$20" trips isDelimited against "twenty, um, dollars", so raw candidate is accepted.
        let outcome = await PolishDictation(polisher: Polisher { _ in
            "It costs twenty dollars today."
        })("it costs twenty, um, dollars today", formatSpokenQuantities: true)
        #expect(outcome == .polished("It costs twenty dollars today."))
    }

    @Test
    func postPolishExcludesAndEnforcesLiteralTerms() async {
        let preserved = await PolishDictation(polisher: Polisher { _ in
            "Type twenty dollars today."
        })("type twenty dollars today", literalTerms: ["twenty dollars"], formatSpokenQuantities: true)
        #expect(preserved == .polished("Type twenty dollars today."))

        // Even a numeric rewrite that numbersMatch allows ("twenty" -> "20") is rejected when escaped as literal.
        let violated = await PolishDictation(polisher: Polisher { _ in
            "Type 20 dollars today."
        })("type twenty dollars today", literalTerms: ["twenty dollars"], formatSpokenQuantities: true)
        #expect(violated == .kept(.changedMeaning(.protectedTerm)))

        let commandViolated = await PolishDictation(polisher: Polisher { _ in
            "Type ? today."
        })("type question mark today", literalTerms: ["question mark"], formatSpokenQuantities: true)
        #expect(commandViolated == .kept(.changedMeaning(.protectedTerm)))

        // #15: NFD candidate matches NFC literalTerms without formatting the escaped quantity.
        let nfdCandidate = "Type veinte do\u{0301}lares today."
        let nfdPreserved = await PolishDictation(polisher: Polisher { _ in
            nfdCandidate
        })("type veinte d\u{F3}lares today", literalTerms: ["veinte d\u{F3}lares"], formatSpokenQuantities: true)
        #expect(nfdPreserved == .polished(nfdCandidate))
    }
}
