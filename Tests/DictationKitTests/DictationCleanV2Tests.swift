import DictationKit
import Foundation
import Testing

@testable import DictationKit

struct DictationCleanV2Tests {
    @Test
    func spokenPunctuationFormatsEnglishAndSpanishWhileProtectingMetaProse() {
        let cases: [(String, String)] = [
            ("are you ready question mark", "are you ready?"),
            ("what is that question mark", "what is that?"),
            ("can we ship this question mark", "can we ship this?"),
            ("are you ready question mark?", "are you ready?"),
            ("ship it now exclamation mark", "ship it now!"),
            ("what a win, exclamation point.", "what a win!"),
            ("first part semicolon second part", "first part; second part"),
            ("use open parenthesis fast mode close parenthesis today", "use (fast mode) today"),
            ("use open parenthesis, fast mode close parenthesis", "use (fast mode)"),
            ("step one open parenthesis optional close parenthesis", "step one (optional)"),
            ("see open parenthesis apples, etc. close parenthesis. Next.", "see (apples, etc.). Next."),
            ("see open parenthesis section 2 close parenthesis, and more", "see (section 2), and more"),
            ("vamos hoy signo de interrogación", "vamos hoy?"),
            ("es esta signo de interrogación", "es esta?"),
            ("listo signo de exclamación.", "listo!"),
            ("primero punto y coma segundo", "primero; segundo"),
            ("ver abrir paréntesis detalle cerrar paréntesis aquí", "ver (detalle) aquí"),
            // Article/possessive-framed prose mentions stay literal.
            ("add a question mark at the end", "add a question mark at the end"),
            ("falta el signo de interrogación", "falta el signo de interrogación"),
            ("forget the semicolon here", "forget the semicolon here")
        ]
        for (input, expected) in cases {
            let actual = DictationTextRules.apply(
                input, replacements: [], removeFillers: false, spokenCommands: true)
            #expect(actual == expected, "input: \(input)")
        }
        // Literal mode (spokenCommands: false) leaves spoken punctuation untouched.
        #expect(DictationTextRules.apply(
            "are you ready question mark", replacements: [], removeFillers: false, spokenCommands: false)
            == "are you ready question mark")
    }

    @Test
    func aTriggerStaysProtectedAfterAnEarlierSelfCorrection() {
        let rules = [DictationReplacement(trigger: "borra eso ya", replacement: "BORRADO")]
        #expect(DictationTextRules.apply(
            "Compra pan, borra eso, compra leche. Luego, borra eso ya.",
            replacements: rules, removeFillers: false, spokenCommands: true)
            == "Compra leche. Luego, BORRADO.")
        let adjacent = [DictationReplacement(trigger: "scratch that, please", replacement: "STP")]
        #expect(DictationTextRules.apply(
            "Buy milk, scratch that, scratch that, please.",
            replacements: adjacent, removeFillers: false, spokenCommands: true)
            == "STP.")
        let spanish = [DictationReplacement(trigger: "borra eso, por favor", replacement: "BORRADO")]
        #expect(DictationTextRules.apply(
            "¿Mal, borra eso, borra eso, por favor?",
            replacements: spanish, removeFillers: false, spokenCommands: true)
            == "¿BORRADO?")
    }

    @Test
    func manyTriggersStillClaimTheirPhrases() {
        let triggers = (0..<40).map { "term \($0)" } + ["big question mark"]
        let claimed = DictationTextRules.claims(triggers)
        #expect(claimed("a big question mark here"))
        #expect(claimed("Term 12"))
        #expect(!claimed("question mark"))
        #expect(!DictationTextRules.claims([" ", ""])("anything"))
    }

    @Test
    func spokenPunctuationAndSelfCorrectionsYieldToMultiWordAndNFDTriggers() {
        let rules = [
            DictationReplacement(trigger: "big question mark", replacement: "???"),
            DictationReplacement(trigger: "scratch that idea", replacement: "DROP"),
            DictationReplacement(trigger: "signo de interrogacio\u{0301}n", replacement: "INTERROG")
        ]
        #expect(DictationTextRules.apply(
            "put big question mark and scratch that idea and signo de interrogación",
            replacements: rules, removeFillers: false, spokenCommands: true)
            == "put ??? and DROP and INTERROG")
        // Accented edits ahead of a trigger must not drift its protected range.
        let accented = String(repeating: "signo de interrogación ", count: 24)
        let shifted = DictationTextRules.apply(
            accented + "x close parenthesis", replacements: [.init(trigger: "x close parenthesis", replacement: "WRAP")],
            removeFillers: false, spokenCommands: true)
        #expect(shifted.hasSuffix("WRAP"))
    }

    @Test
    func safeSelfCorrectionsDropDiscardedClausesAndProtectProseAndAbbreviations() {
        let cases: [(String, String)] = [
            ("Let's ship Monday. Send it today, scratch that, hold it until Tuesday.",
             "Let's ship Monday. Hold it until Tuesday."),
            ("Let's ship Monday. Send it today. Scratch that, hold it until Tuesday.",
             "Let's ship Monday. Hold it until Tuesday."),
            ("Are we meeting Monday? Scratch that, Tuesday.", "Tuesday."),
            ("Let's ship Monday. Send it today, scratch that.", "Let's ship Monday."),
            ("Send it today scratch that", ""),
            ("Scratch that.", "Scratch that."),
            ("Monday, scratch that, Tuesday, scratch that, Wednesday", "Wednesday"),
            ("Send it, scratch that, scratch that, hold it", "Hold it"),
            ("Deploy v1.2 today, scratch that, deploy v1.3 tomorrow.", "Deploy v1.3 tomorrow."),
            ("Call Dr. Smith today, scratch that, call Jones.", "Call Jones."),
            ("Update to v1.2. Scratch that, keep v1.1.", "Keep v1.1."),
            ("First line, new line, wrong line, scratch that, right line", "First line\nright line"),
            ("Are you ready question mark send it now, scratch that, wait", "Are you ready? wait"),
            ("Enviamos el lunes, borra eso, mejor el martes.", "Mejor el martes."),
            ("¿Vamos el lunes, borra eso, vamos el martes?", "¿Vamos el martes?"),
            ("Primero revisa. Llama hoy, olvida eso, escribe mañana.", "Primero revisa. Escribe mañana."),
            // Mid-clause transitive verbs and literal prose stay untouched.
            ("I will scratch that off the list", "I will scratch that off the list"),
            ("Did you scratch that car?", "Did you scratch that car?"),
            ("Did you scratch that?", "Did you scratch that?"),
            ("Él borra eso del disco", "Él borra eso del disco"),
            ("Ella siempre olvida eso cuando sale", "Ella siempre olvida eso cuando sale"),
            ("Please don't scratch that finish", "Please don't scratch that finish"),
            ("He literally said \"scratch that\" in the meeting", "He literally said \"scratch that\" in the meeting")
        ]
        for (input, expected) in cases {
            let actual = DictationTextRules.apply(
                input, replacements: [], removeFillers: false, spokenCommands: true)
            #expect(actual == expected, "input: \(input)")
        }
    }

    @Test
    func trailingSpanishImperativeCuesStayLiteralWithoutSentenceBoundary() {
        let untouched = [
            "Cuando termines, borra eso.",
            "Cuando termines borra eso",
            "Primero revisa. Cuando termines, borra eso.",
            "Si no sirve, olvida eso.",
            "Llama hoy, borra eso.",
            "Envía al Dr. borra eso."
        ]
        for input in untouched {
            let actual = DictationTextRules.apply(
                input, replacements: [], removeFillers: false, spokenCommands: true)
            #expect(actual == input, "must stay untouched: \(input)")
        }

        let repaired: [(String, String)] = [
            ("Primero revisa. Envía eso. Borra eso.", "Primero revisa."),
            ("Llama hoy, borra eso, borra eso.", ""),
            ("Primero revisa. Llama hoy, borra eso, escribe mañana.", "Primero revisa. Escribe mañana."),
            ("Send it today, scratch that, new line", "\n"),
            ("Dile que no. Borra eso.", ""),
            ("Compra pan, leche, etc. Borra eso.", ""),
            ("Vamos con el plan B. Borra eso.", ""),
            ("Llama hoy, borra eso, nueva línea", "\n"),
            ("Llama hoy; borra eso.", ""),
            ("Llama hoy — borra eso.", "")
        ]
        for (input, expected) in repaired {
            let actual = DictationTextRules.apply(
                input, replacements: [], removeFillers: false, spokenCommands: true)
            #expect(actual == expected, "input: \(input)")
        }
    }

    @Test
    func polishFidelityAllowsClauseDelimitedSelfCorrectionsAndBlocksNegationInversions() {
        // Explicit clause-delimited self-corrections pass (including long discarded clauses).
        #expect(DictationPolishFidelity.violation(
            original: "let's meet at 3, actually no, at 4 tomorrow",
            candidate: "Let's meet at 4 tomorrow.") == nil)
        #expect(DictationPolishFidelity.violation(
            original: "envía 2 copias, espera no, 5 copias hoy",
            candidate: "Envía 5 copias hoy.") == nil)
        #expect(DictationPolishFidelity.violation(
            original: "Tell Sarah we are shipping the new build this afternoon, wait no, Tell Sarah to hold off",
            candidate: "Tell Sarah to hold off.") == nil)
        // Conservative Polish keeping the cue must NOT fail .negation or .length.
        #expect(DictationPolishFidelity.violation(
            original: "actually no, we need more time",
            candidate: "Actually, no, we need more time.") == nil)
        #expect(DictationPolishFidelity.violation(
            original: "I mean yes",
            candidate: "I mean, yes.") == nil)

        // Real negation inversions MUST still fail .negation.
        #expect(DictationPolishFidelity.violation(
            original: "There is actually no budget for this project",
            candidate: "There is budget for this project.") == .negation)
        #expect(DictationPolishFidelity.violation(
            original: "El cliente espera no pagar cargos adicionales",
            candidate: "El cliente espera pagar cargos adicionales.") == .negation)
        #expect(DictationPolishFidelity.violation(
            original: "Can we merge this today? Actually no.",
            candidate: "Can we merge this today? Yes.") == .negation)

        // Unrelated numbers in earlier sentences MUST NOT be dropped during a self-correction.
        #expect(DictationPolishFidelity.violation(
            original: "Order 50 laptops and 12 monitors. Meet at 3, actually no, at 4.",
            candidate: "Order laptops and monitors. Meet at 4.") == .numbers)
        #expect(DictationPolishFidelity.violation(
            original: "Order 50 laptops and 12 monitors. Meet at 3, actually no, at 4.",
            candidate: "Order 50 laptops and 12 monitors. Meet at 4.") == nil)
        #expect(DictationPolishFidelity.violation(
            original: "let's meet at 3, actually no, at 4 tomorrow",
            candidate: "Let's meet at 9 tomorrow.") == .numbers)
        #expect(DictationPolishFidelity.violation(
            original: "don't meet at 3, actually no, don't meet at 4",
            candidate: "Meet at 4.") == .negation)
    }

    @Test
    func polishFidelityAllowsNoPrefixVocabularyFixesWithoutOpeningStopwordLoopholes() {
        #expect(DictationPolishFidelity.violation(
            original: "vamos a desplegar con no JS en Kubernetes hoy",
            candidate: "Vamos a desplegar con Node.js en Kubernetes hoy.",
            protectedTerms: ["Node.js", "Kubernetes"]) == nil)
        #expect(DictationPolishFidelity.violation(
            original: "vamos a desplegar con no. GS en Kubernetes hoy",
            candidate: "Vamos a desplegar con Node.js en Kubernetes hoy.",
            protectedTerms: ["Node.js", "Kubernetes"]) == nil)

        // A pause mark after a negating "no" is a real clause end.
        #expect(DictationPolishFidelity.violation(
            original: "The answer was no. JS developers disagree with it.",
            candidate: "The answer was Node.js developers disagree with it.",
            protectedTerms: ["Node.js"]) == .negation)
        #expect(DictationPolishFidelity.violation(
            original: "If I say no, JS breaks the build today.",
            candidate: "If I say Node.js breaks the build today.",
            protectedTerms: ["Node.js"]) == .negation)

        // Common Spanish/English stopwords after "no" ("no es", "no te") MUST still fail .negation.
        #expect(DictationPolishFidelity.violation(
            original: "Esto no es compatible con node js hoy",
            candidate: "Esto es compatible con Node.js hoy.",
            protectedTerms: ["Node.js"]) == .negation)
        #expect(DictationPolishFidelity.violation(
            original: "Esto no te sirve con node hoy",
            candidate: "Esto te sirve con Node hoy.",
            protectedTerms: ["Node"]) == .negation)
        #expect(DictationPolishFidelity.violation(
            original: "no quiero usar Node.js en este servicio",
            candidate: "Quiero usar Node.js en este servicio.",
            protectedTerms: ["Node.js"]) == .negation)
    }

    @Test
    func profilePresetsCodeTokenProtectionAndNormalizedDecoding() throws {
        #expect(DictationProfilePreset.suggested(for: "com.tinyspeck.slackmacgap") == .chat)
        #expect(DictationProfilePreset.suggested(for: "com.apple.mail") == .email)
        #expect(DictationProfilePreset.suggested(for: "com.apple.Terminal") == .code)
        #expect(DictationProfilePreset.suggested(for: "com.example.unknown") == nil)

        let codeProfile = DictationProfilePreset.code.makeProfile(bundleIdentifier: "com.apple.Terminal")
        #expect(codeProfile.mode == .clean)
        #expect(codeProfile.keepsCodeTokens)

        // Legacy JSON and unnormalized fields decode identically to init(...).
        let unnormalizedJSON = #"{"bundleIdentifier":"com.apple.Terminal","mode":"clean","preservesCodeTokens":false,"polishRecipeID":"builtin.formal"}"#
        let decoded = try JSONDecoder().decode(
            DictationApplicationTextProfile.self, from: Data(unnormalizedJSON.utf8))
        #expect(decoded == DictationApplicationTextProfile(bundleIdentifier: "com.apple.Terminal", mode: .clean))
        #expect(decoded.preservesCodeTokens == nil)
        #expect(decoded.polishRecipeID == nil)

        // Code token protection keeps camelCase (even matching vocab), parenthesized/key=val flags, and backticks verbatim.
        let lexicon = DictationLexicon { _, _ in false }
        let input = "run (--secreteo) --app=secreteo fastApi gitHub `secreteo` with secreteo and fast api"
        let actual = DictationTextRules.apply(
            input, replacements: [], removeFillers: false, spokenCommands: true,
            vocabulary: ["Secreteo", "FastAPI", "GitHub"], preservesCodeTokens: true, lexicon: lexicon)
        #expect(actual == "run (--secreteo) --app=secreteo fastApi gitHub `secreteo` with Secreteo and FastAPI")
        #expect(DictationTextRules.apply(
            "open my_secreteo_file", replacements: [], removeFillers: false, spokenCommands: true,
            vocabulary: ["Secreteo"], preservesCodeTokens: true, lexicon: lexicon) == "open my_secreteo_file")
    }

    @Test
    func terminalsSuggestCodeWhileIDEsAreNotTerminals() {
        for bundleID in ["com.github.wez.wezterm", "net.kovidgoyal.kitty", "org.alacritty", "dev.herdr.app"] {
            #expect(DictationProfilePreset.suggested(for: bundleID) == .code, "\(bundleID)")
            #expect(DictationProfilePreset.isTerminal(bundleIdentifier: bundleID), "\(bundleID)")
        }
        #expect(DictationProfilePreset.suggested(for: "com.apple.dt.Xcode") == .code)
        #expect(DictationProfilePreset.isTerminal(bundleIdentifier: "co.zeit.hyper"))
        #expect(!DictationProfilePreset.isTerminal(bundleIdentifier: "com.apple.dt.Xcode"))
        #expect(!DictationProfilePreset.isTerminal(bundleIdentifier: nil))
    }

    @Test
    func codeTokenProtectionPreservesBranchesPathsFlagsAndKebabTokensWithScopedVocabExemptions() {
        let lexicon = DictationLexicon { _, _ in false }
        let vocab = [
            "Secreteo", "Claude", "Codex", "OpenCode", "Herdr",
            "MCP", "CLI", "FastAPI", "GitHub", "GPT-5", "Antigravity",
            "fetch_users", "dictation_session", "Node.js", "O'Brien"
        ]
        let cases: [(String, String)] = [
            ("git checkout feat/secreteo-fix and fix/claude-hook and chore/herdr-relevo",
             "git checkout feat/secreteo-fix and fix/claude-hook and chore/herdr-relevo"),
            ("cd Sources/secreteo/ and open Sources/secreteo for claude/codex",
             "cd Sources/secreteo/ and open Sources/secreteo for claude/codex"),
            ("cd secreteo/ and git diff HEAD~1 -- secreteo/ for secreteo",
             "cd secreteo/ and git diff HEAD~1 -- secreteo/ for Secreteo"),
            ("Herdr-mcp runs secreteo-mcp, herdr-relevo, secreteo-MCP, herdr-CLI, and MCP-secreteo with claude and mcp",
             "Herdr-mcp runs secreteo-mcp, herdr-relevo, secreteo-MCP, herdr-CLI, and MCP-secreteo with Claude and MCP"),
            ("docker run --secreteo --fast-api --model=gpt-5 --target=secreteo:test --dry-run -Xswiftc for secreteo",
             "docker run --secreteo --fast-api --model=gpt-5 --target=secreteo:test --dry-run -Xswiftc for Secreteo"),
            ("run --build-arg=APP=secreteo --selector=app=secreteo --tags=foo,secreteo --my_flag=secreteo -I/secreteo for secreteo",
             "run --build-arg=APP=secreteo --selector=app=secreteo --tags=foo,secreteo --my_flag=secreteo -I/secreteo for Secreteo"),
            ("keep fetch-users, dictation-session, node-js, and o-brien verbatim while fixing gpt-5 and anti-gravity",
             "keep fetch-users, dictation-session, node-js, and o-brien verbatim while fixing GPT-5 and Antigravity"),
            ("Revisa fastApi gitHub my_secreteo_file https://github.com/secreteo con secreteo, claude, codex, open code, herdr, gpt-5 y anti-gravity",
             "Revisa fastApi gitHub my_secreteo_file https://github.com/secreteo con Secreteo, Claude, Codex, OpenCode, Herdr, GPT-5 y Antigravity")
        ]
        for (input, expected) in cases {
            let actual = DictationTextRules.apply(
                input, replacements: [], removeFillers: false, spokenCommands: true,
                vocabulary: vocab, preservesCodeTokens: true, lexicon: lexicon)
            #expect(actual == expected, "input: \(input)")
        }
    }

    @Test
    func hyphenatedTermsWithADotOrASpaceApplyInCodeMode() {
        let cases = [
            ("GPT-5.1", "use gpt-5.1 here", "use GPT-5.1 here"),
            ("GPT-5 Turbo", "use gpt-5 turbo here", "use GPT-5 Turbo here"),
            ("Wi-Fi 6E", "on wi-fi 6e", "on Wi-Fi 6E"),
            ("GPT-5 Turbo", "run gpt-5-codex", "run gpt-5-codex")
        ]
        for (term, text, expected) in cases {
            #expect(
                DictationVocabularyNormalizer.applying(
                    [term], to: text, preservesCodeTokens: true, lexicon: DictationLexicon { _, _ in false })
                    == expected, "\(term)")
        }
    }

    @Test
    func anchoredParallelSelfCorrectionsRepairSpanAndProtectProse() {
        let cases: [(String, String)] = [
            ("Vamos el martes, no mejor el miércoles a las tres.", "Vamos el miércoles a las tres."),
            ("Vamos el martes no mejor el miércoles a las tres.", "Vamos el miércoles a las tres."),
            ("Dile a Juan, no perdón a Carlos que revise el contrato.", "Dile a Carlos que revise el contrato."),
            ("El pipeline de CI falló en unit tests, no espera, en smoke tests.",
             "El pipeline de CI falló en smoke tests."),
            ("Hazle rebase al branch de develop, no perdón al de main antes de abrir el PR.",
             "Hazle rebase al de main antes de abrir el PR."),
            ("El martes, no mejor el miércoles.", "El miércoles."),
            ("¿Vamos el martes, no mejor el miércoles?", "¿Vamos el miércoles?"),
            ("Let's meet on Tuesday, no wait, on Wednesday.", "Let's meet on Wednesday."),
            ("On Tuesday, no wait, on Wednesday.", "On Wednesday."),
            ("On Tuesday — no wait, on Wednesday.", "On Wednesday."),
            ("On Tuesday – no wait, on Wednesday.", "On Wednesday."),
            ("On Tuesday - no wait, on Wednesday.", "On Wednesday."),
            ("On Tuesday; no wait, on Wednesday.", "On Wednesday."),
            ("En martes no, espera en miércoles.", "En miércoles."),
            ("On Tuesday... no wait, on Wednesday.", "On Wednesday."),
            ("On Tuesday… no wait, on Wednesday.", "On Wednesday."),
            ("On Tuesday -- no wait, on Wednesday.", "On Wednesday."),
            ("On Tuesday--no wait, on Wednesday.", "On Wednesday."),
            ("On Tuesday- no wait, on Wednesday.", "On Wednesday."),
            // Contractions only stop the two cues that collide with prose.
            ("Meet at the place that's downtown, no sorry, at the office.", "Meet at the office."),
            ("In the room that's blue, no sorry, in the room that's red.", "In the room that's red."),
            ("On the day it's due, no wait, on Friday.", "On Friday."),
            ("In the room that's blue, no wait, in the red one.", "In the red one."),
            ("Deploy to staging, wait no, to production.", "Deploy to production."),
            ("Let's ship on Tuesday, actually wait, make it Wednesday.", "Let's ship on Wednesday."),
            ("Meet at three thirty, no sorry, make it four.", "Meet at four."),
            ("Meet at $40, no sorry, make it $50.", "Meet at $50."),
            // Non-parallel prose, colons, negations, and long unrelated prefixes stay untouched.
            ("Dijo exactamente: no mejor lo hacemos después.", "Dijo exactamente: no mejor lo hacemos después."),
            ("Actually, no, we need more time.", "Actually, no, we need more time."),
            ("El cliente espera no pagar cargos adicionales.", "El cliente espera no pagar cargos adicionales."),
            ("I actually like the current layout better.", "I actually like the current layout better."),
            ("The release shipped last Friday and passed every gate, no wait, the metrics lagged.",
             "The release shipped last Friday and passed every gate, no wait, the metrics lagged."),
            ("We arrived at noon and there was no wait at the counter.",
             "We arrived at noon and there was no wait at the counter."),
            ("Trabaja en casa y no espera en la oficina.",
             "Trabaja en casa y no espera en la oficina."),
            ("Llegó el lunes y el jefe no espera el reporte.",
             "Llegó el lunes y el jefe no espera el reporte."),
            ("I want to go, no wait, make it a party.",
             "I want to go, no wait, make it a party."),
            ("El pipeline de CI falló en unit tests no espera en smoke tests.",
             "El pipeline de CI falló en unit tests no espera en smoke tests."),
            ("En Bogotá la gente no espera en la fila.",
             "En Bogotá la gente no espera en la fila."),
            ("A esta hora el banco no espera a nadie.",
             "A esta hora el banco no espera a nadie."),
            ("Para este proyecto el cliente no espera para pagar.",
             "Para este proyecto el cliente no espera para pagar."),
            ("At peak hours there's no wait at the counter.",
             "At peak hours there's no wait at the counter."),
            ("At peak hours there’s no wait at the counter.",
             "At peak hours there’s no wait at the counter."),
            ("At peak hours there's, no wait, at the counter.",
             "At peak hours there's, no wait, at the counter."),
            ("At peak hours there’s, no wait, at the counter.",
             "At peak hours there’s, no wait, at the counter."),
            ("En el proyecto anti-no espera en el otro.",
             "En el proyecto anti-no espera en el otro."),
            // Before an article only a comma counts as the pause.
            ("Llegó el jefe; no espera el reporte.", "Llegó el jefe; no espera el reporte."),
            ("Llegó el jefe — no espera el reporte.", "Llegó el jefe — no espera el reporte."),
            ("El banco - no espera el cliente.", "El banco - no espera el cliente."),
            ("I like the clinic; no wait, the staff is quick.", "I like the clinic; no wait, the staff is quick."),
            ("El jefe en Madrid no espera. En la oficina todos trabajan.",
             "El jefe en Madrid no espera. En la oficina todos trabajan."),
            ("We arrived at noon, no wait. At 1pm we ate.",
             "We arrived at noon, no wait. At 1pm we ate.")
        ]
        for (input, expected) in cases {
            let actual = DictationTextRules.apply(
                input, replacements: [], removeFillers: false, spokenCommands: true)
            #expect(actual == expected, "input: \(input)")
        }
        // User replacement output after a first repair keeps its shifted exclusion range intact.
        let shifted = DictationTextRules.apply(
            "Vamos el martes no mejor el miércoles y pide k8s",
            replacements: [.init(trigger: "k8s", replacement: "en alpha no mejor en beta")],
            removeFillers: false, spokenCommands: true)
        #expect(shifted == "Vamos el miércoles y pide en alpha no mejor en beta")
        // NFD text with no match returns byte-for-byte without NFC normalization drift.
        let nfd = "caf\u{65}\u{301} normal"
        #expect(DictationCleanCommands.applyingParallelRepairs(to: nfd).utf8.elementsEqual(nfd.utf8))
        // User trigger claiming a repair cue wins over Clean self-correction.
        let claimed = DictationTextRules.apply(
            "Vamos el martes no mejor el miércoles",
            replacements: [.init(trigger: "no mejor", replacement: "O MEJOR")],
            removeFillers: false, spokenCommands: true)
        #expect(claimed == "Vamos el martes O MEJOR el miércoles")
    }

    @Test
    func fillerRemovalKeepsThePauseBeforeAmbiguousRepairs() {
        let cases: [(String, String)] = [
            ("On Tuesday um, no wait on Wednesday.", "On Wednesday."),
            ("En martes eh, no espera en miércoles.", "En miércoles."),
            ("On Tuesday um, uh, no wait on Wednesday.", "On Wednesday."),
            ("Llegó el jefe eh, no espera el reporte.", "Llegó el jefe no espera el reporte."),
            // Without a repair the filler takes its comma with it, as usual.
            ("El cliente eh, no espera a nadie.", "El cliente no espera a nadie."),
            ("The store um, no wait at the counter.", "The store no wait at the counter."),
            ("On Tuesday um, no wait, um, on Wednesday.", "On Wednesday."),
            ("On Tuesday um, no wait uh on Wednesday.", "On Wednesday."),
            ("On Tuesday um; no wait on Wednesday.", "On Wednesday."),
            ("On Tuesday no um, wait on Wednesday.", "On Wednesday."),
            ("On 5% um, no wait on 6%.", "On 6%."),
            ("On the \"beta\" um, no wait on the stable.", "On the stable."),
            // One correction's pause never carries over to another cue.
            ("On Tuesday um, no wait on Wednesday, and on Friday no wait on Saturday.",
             "On Wednesday, and on Friday no wait on Saturday.")
        ]
        for (input, expected) in cases {
            let actual = DictationTextRules.apply(
                input, replacements: [], removeFillers: true, spokenCommands: true)
            #expect(actual == expected, "input: \(input)")
        }
        #expect(DictationTextRules.apply(
            "On Tuesday um, no wait on Wednesday.",
            replacements: [], removeFillers: true) == "On Tuesday no wait on Wednesday.")
    }

    @Test
    func waitIdiomsAfterRepairCuesStayProse() {
        let untouched = [
            "I need a break, no wait a minute, let me think.",
            "Give me a hand, actually wait a second.",
            "Dame un café, no espera un momento."
        ]
        for input in untouched {
            let actual = DictationTextRules.apply(
                input, replacements: [], removeFillers: false, spokenCommands: true)
            #expect(actual == input, "must stay untouched: \(input)")
        }
        #expect(DictationTextRules.apply(
            "Let's meet in a week, no wait, in a month.",
            replacements: [], removeFillers: false, spokenCommands: true) == "Let's meet in a month.")
    }

    @Test
    func implicitDirectQuestionsFormatBilingualInterrogativesWithoutTouchingProseOrCode() {
        let positive: [(String, String)] = [
            ("A qué hora empieza la demo de mañana.", "¿A qué hora empieza la demo de mañana?"),
            ("a qué hora empieza la demo de mañana", "¿a qué hora empieza la demo de mañana?"),
            ("Cuándo sale el próximo release.", "¿Cuándo sale el próximo release?"),
            ("Dónde quedó guardado el reporte.", "¿Dónde quedó guardado el reporte?"),
            ("Quién revisó el pull request ayer.", "¿Quién revisó el pull request ayer?"),
            ("Cuál es el plan para hoy", "¿Cuál es el plan para hoy?"),
            ("Cómo vamos a probar la migración.", "¿Cómo vamos a probar la migración?"),
            ("Cuándo sale el próximo release?", "¿Cuándo sale el próximo release?"),
            ("Cuándo sale el próximo release,", "¿Cuándo sale el próximo release?"),
            ("Which one is ready for review.", "Which one is ready for review?"),
            ("What did he say the issue was.", "What did he say the issue was?"),
            ("What time does the demo start tomorrow.", "What time does the demo start tomorrow?"),
            ("where did you put the release notes", "where did you put the release notes?"),
            ("How do we run the smoke suite.", "How do we run the smoke suite?"),
            ("Why did the build fail yesterday", "Why did the build fail yesterday?"),
            ("Who is on call this week.", "Who is on call this week?")
        ]
        for (input, expected) in positive {
            let actual = DictationTextRules.apply(
                input, replacements: [], removeFillers: false, spokenCommands: true)
            #expect(actual == expected, "input: \(input)")
        }

        // Statements, noun clauses, headings, exclamations, Code mode, and Literal mode stay untouched.
        let untouched = [
            "What I meant was simple.",
            "How it works is documented in the guide.",
            "When the build finishes, merge it.",
            "Where you put the file matters.",
            "What a win!",
            "Cómo configurar el servidor local",
            "Qué hacer antes de publicar",
            "Qué buena idea tuvimos hoy.",
            "Cuando termine el test avísame.",
            "Which is why we moved.",
            "What is clear is that we need time.",
            "Who was there doesn't matter.",
            "¡Cuánto tiempo sin verte",
            "Cuánto te quiero.",
            "“Cómo estás”, me dijo.",
            "Dónde ir de vacaciones"
        ]
        for input in untouched {
            let actual = DictationTextRules.apply(
                input, replacements: [], removeFillers: false, spokenCommands: true)
            #expect(actual == input, "must stay untouched: \(input)")
        }
        #expect(DictationTextRules.apply(
            "what is the status", replacements: [], removeFillers: false, spokenCommands: true,
            preservesCodeTokens: true) == "what is the status")
        #expect(DictationTextRules.apply(
            "A qué hora empieza la demo.", replacements: [], removeFillers: false, spokenCommands: false)
            == "A qué hora empieza la demo.")
    }
}
