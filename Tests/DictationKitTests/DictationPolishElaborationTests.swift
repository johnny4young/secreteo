import DictationKit
import Testing

struct DictationPolishElaborationTests {
    @Test(arguments: [
        ("what time does the meeting start today", "The meeting starts at noon today."),
        ("Should we ship the release build today?", "Yes, we should ship the release build today."),
        ("¿A qué hora sale el vuelo?", "El vuelo sale temprano hoy."),
        ("What did Alice say about the release plan?", "What did Alice say about the release plan? Wait Monday."),
        ("Wait for the checks. Did every single build pass?", "Wait for the checks. Did every single build pass? Yes smoothly."),
        ("Can we deploy the updated service build right now", "Yes, we can deploy the updated service build right now."),
        ("¿Podemos enviar el informe hoy?", "Sí, podemos enviar el informe hoy."),
        ("¿Podemos enviar el informe hoy?", "¿Podemos enviar el informe hoy? Sí."),
        ("She asked \"Are we ready?\"", "She asked \"Yes, we are ready.\""),
        ("is the build ready for testing today", "Is the build ready for testing today? Yes smoothly."),
        ("Is the build ready? Did the tests pass today?", "The build is ready. Did the tests pass today?"),
        ("can we deploy the updated service build right now", "Yes, we can deploy the updated service build right now!"),
        ("can we deploy the updated service build right now", "Yes we can deploy the updated service build right now"),
        ("hey can we deploy the updated service build right now", "Hey, yes, we can deploy the updated service build now."),
        ("oye podemos enviar el informe hoy", "S\u{ED}, podemos enviar el informe hoy."),
        ("hey is the build ready for testing today", "Hey, the build is ready for testing today."),
        ("what time does the meeting start today", "The meeting starts at noon today!"),
        ("cuando llega el paquete", "El paquete llega mañana tarde."),
    ])
    func interrogativesMustNotBeAnswered(_ original: String, _ candidate: String) {
        #expect(DictationPolishFidelity.violation(original: original, candidate: candidate) == .answeredQuestion)
    }

    @Test
    func shortAnsweredQuestionStillFailsLengthBeforeElaboration() {
        #expect(DictationPolishFidelity.violation(
            original: "Should we ship today?",
            candidate: "Yes, we should definitely ship today.") == .length)
    }

    @Test
    func currencyPrefixExclusionRequiresShortASCIICodeBeforeSymbolAndDigit() {
        #expect(DictationPolishFidelity.violation(
            original: "it cost 50 Canadian dollars today",
            candidate: "It cost CA$50 today.") == nil)
        #expect(DictationPolishFidelity.violation(
            original: "it cost 20 US dollars today",
            candidate: "It cost US$20 today.") == nil)
        #expect(DictationPolishFidelity.violation(
            original: "we paid R$50 for lunch today",
            candidate: "We paid R$50 for lunch today.") == nil)
        #expect(DictationPolishFidelity.violation(
            original: "we paid 20 dollars today",
            candidate: "We paid 20 dollars R$50.") != .addedContent)
        #expect(DictationPolishFidelity.violation(
            original: "we paid 20 dollars today",
            candidate: "We paid 20 dollars bonus$extra secret€.") == .addedContent)
    }

    @Test(arguments: [
        ("what time is it", "What time is it?"),
        ("¿qué hora es?", "¿Qué hora es?"),
        ("should we ship today", "Should we ship today?"),
        ("hey what time is it we should leave", "Hey, what time is it? We should leave."),
        ("como dijo ana ayer", "Como dijo Ana ayer."),
        ("how to deploy the app", "How to deploy the app."),
    ])
    func purePunctuationAndCasingOnQuestionsStayAllowed(_ original: String, _ candidate: String) {
        #expect(DictationPolishFidelity.violation(original: original, candidate: candidate) == nil)
    }

    @Test(arguments: [
        (
            "we are meeting tomorrow to discuss the launch plan",
            "We are meeting tomorrow to discuss launch. Bring coffee feedback."
        ),
        (
            "we will review the project roadmap with stakeholders today",
            "We will review the roadmap today. Send updated slides ASAP."
        ),
        (
            "enviamos el correo mañana temprano con el equipo local",
            "Enviamos el correo mañana temprano. Agregamos saludos cordiales hoy."
        ),
        (
            "today we review the sprint metrics and backlog",
            "Today we review sprint metrics. Flag any blockers immediately."
        ),
        (
            "write a short poem about the sea",
            "The sea sings blue songs tonight."
        ),
    ])
    func inventedProseWithinLengthWindowIsRejected(_ original: String, _ candidate: String) {
        #expect(DictationPolishFidelity.violation(original: original, candidate: candidate) == .addedContent)
    }

    @Test(arguments: [
        ("um so we don't ship it tomorrow", "So we do not ship it tomorrow."),
        ("it's going to work really well today", "It is going to work really well today."),
        ("eh pues vamos a revisar el informe mañana", "Vamos a revisar el informe mañana."),
        ("revisamos el plan mañana temprano", "Revisamos si el plan mañana temprano."),
        ("it cost 20 US dollars and 50 US dollars today", "It cost US$20 and US$50 today."),
        ("we should deploy FastAPI and PostgreSQL today", "We should deploy FastAPI and PostgreSQL today."),
        ("send it to https://example.com/docs right away", "Send it to https://example.com/docs right away."),
        ("open a pool request for the main brunch", "Open a pull request for the main branch."),
        ("teh servre is brokn again", "The server is broken again."),
        ("hay que aser el deploi manana", "Hay que hacer el deploy mañana."),
        ("Can you? Can you send the report today?", "Can you send the report today?"),
        ("is broken again after the update", "It is broken again after the update."),
        ("should be fine by tomorrow I guess", "It should be fine by tomorrow, I guess."),
        ("is the build ready I think the test is broken", "Is the build ready? I think the test is broken."),
        ("oye puedes mandarme el archivo del cliente", "Oye, \u{BF}puedes mandarme el archivo del cliente?"),
        ("Can we meet on Monday? Sorry no, can we meet on Tuesday?", "Can we meet on Tuesday?"),
        ("So the build failed again? I will look at it after lunch today.",
         "So the build failed again. I will look at it after lunch today."),
        ("You know? We ship the release tomorrow morning.", "We ship the release tomorrow morning."),
        ("Is the build ready? I fixed the bill script yesterday.", "Is the build ready? I fixed the build script yesterday."),
        ("cuando llegues a la casa llamame", "Ll\u{E1}mame cuando llegues a la casa."),
        ("si, vamos a enviar el informe hoy", "S\u{ED}, vamos a enviar el informe hoy."),
        ("can you send the report to jon its urgent", "Can you send the report to John? It's urgent."),
        ("when the bill passes run the unit tests", "When the build passes, run the unit tests."),
        ("the release costs twenty dollars today", "The release costs twenty dollars today."),
    ])
    func normalCleanupAndProtectedTermsStayAllowed(_ original: String, _ candidate: String) {
        #expect(DictationPolishFidelity.violation(
            original: original,
            candidate: candidate,
            protectedTerms: ["FastAPI", "PostgreSQL"]) == nil)
    }

    @Test
    func recipesMayAnswerOrRestructureWithoutElaborationViolations() {
        #expect(DictationPolishFidelity.violation(
            original: "what time does the meeting start today",
            candidate: "The meeting starts at noon today.",
            allowsRestructuring: true) == nil)
        #expect(DictationPolishFidelity.violation(
            original: "ship the release before friday",
            candidate: "- Ship the release before Friday.\n- Notify the team afterwards with updated notes.",
            allowsRestructuring: true) == nil)
    }

    @Test
    func numbersViolationRunsBeforeAddedContentSoSpokenQuantitiesCanRecover() {
        let violation = DictationPolishFidelity.violation(
            original: "it costs $20.50 today",
            candidate: "It costs twenty dollars and fifty cents today.")
        #expect(violation == .numbers)
    }

    @Test
    func protectedAndLiteralTermsDoNotTriggerAddedContent() {
        #expect(DictationPolishFidelity.violation(
            original: "please run secreteo with postgres today",
            candidate: "Please run Secreteo with PostgreSQL today.",
            protectedTerms: ["Secreteo", "PostgreSQL"]) == nil)
        #expect(DictationPolishFidelity.violation(
            original: "keep new line right here please",
            candidate: "Keep new line right here, please.",
            literalPhrases: ["new line"]) == nil)
    }

    @Test
    func repeatedContextAndLeakedContextTagsAreRejected() {
        let context = "Yesterday we merged the authentication patch cleanly."
        #expect(DictationPolishFidelity.repeatsContextPrefix(
            original: "Now we should test the login flow.",
            candidate: "Yesterday we merged the authentication patch cleanly. Now we should test the login flow.",
            context: context))
        #expect(DictationPolishFidelity.repeatsContextPrefix(
            original: "Now we should test the login flow.",
            candidate: "<context>Yesterday</context> Now we should test the login flow.",
            context: context))
        #expect(DictationPolishFidelity.repeatsContextPrefix(
            original: "Now we should test the login flow.",
            candidate: "<context role=\"x\">Yesterday</context > Now we should test the login flow.",
            context: context))
        #expect(!DictationPolishFidelity.repeatsContextPrefix(
            original: "Yesterday we merged the authentication patch cleanly again.",
            candidate: "Yesterday we merged the authentication patch cleanly again.",
            context: context))
        #expect(DictationPolishFidelity.repeatsContextPrefix(
            original: "Now we should test the login flow.",
            candidate: "Sounds good. Now we should test the login flow.",
            context: "Sounds good."))
        #expect(!DictationPolishFidelity.repeatsContextPrefix(
            original: "Sounds good to me as well.",
            candidate: "Sounds good to me as well.",
            context: "Sounds good."))
        #expect(!DictationPolishFidelity.repeatsContextPrefix(
            original: "We ned to check the logs too.",
            candidate: "We need to check the logs too.",
            context: "We need to check the build before lunch."))
        #expect(!DictationPolishFidelity.repeatsContextPrefix(
            original: "we gonna need to check the logs too",
            candidate: "We're going to need to check the logs too.",
            context: "We're going to need to wait."))
        #expect(!DictationPolishFidelity.repeatsContextPrefix(
            original: "I I think we should tell the client first.",
            candidate: "I think we should tell the client first.",
            context: "I think we should ship it on Friday."))
        #expect(!DictationPolishFidelity.repeatsContextPrefix(
            original: "We should test the login flow next.",
            candidate: "We should test the login flow next.",
            context: context))
    }
}
