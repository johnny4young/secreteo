import DictationKit
import Testing

@testable import DictationKit

struct DictationAdaptiveLearningTests {
    private static let testLexicon = DictationLexicon { word, spanish in
        if spanish {
            return ["secreto", "notas", "texto", "hola", "con", "el", "la", "de", "Cristina"].contains(word)
        }
        return ["secret", "marker", "notes", "hello", "with", "the", "and", "Cristina"].contains(word)
    }

    @Test
    func bilingualPhoneticTierFixesAccentedDistanceTwoMisspellingsSafely() {
        let vocab = [
            "Kubernetes", "Cognosos", "Secreteo", "FastAPI", "Antigravity",
            "GitHub", "Schemas", "Webpack", "Ubuntu", "Krystina", "Hashes"
        ]
        let input = "deploy cubernetis on kognosus using sekretio, fastapy, antigrabity, "
            + "guithub, skemas, uebpack, obuntu; Cristina vio hachís y el secreto del marker."
        let actual = DictationVocabularyNormalizer.applying(vocab, to: input, lexicon: Self.testLexicon)
        #expect(
            actual == "deploy Kubernetes on Cognosos using Secreteo, FastAPI, Antigravity, "
                + "GitHub, Schemas, Webpack, Ubuntu; Cristina vio hachís y el secreto del marker.")
        #expect(
            DictationVocabularyNormalizer.bilingualPhoneticKey("schema")
                == DictationVocabularyNormalizer.bilingualPhoneticKey("skema"))

        // Fails closed when either dictionary is missing.
        let englishOnly = DictationLexicon { _, spanish in spanish ? nil : false }
        #expect(DictationVocabularyNormalizer.applying(
            vocab, to: "deploy cubernetis", lexicon: englishOnly) == "deploy cubernetis")
    }

    @Test
    func editLearnerExtractsSingleAccentCorrectionFromManualPostPasteEdit() {
        let fastAPI = DictationEditLearner.extract(
            pasted: "Vamos a desplegar fase API y no JS en Kubernetes.",
            edited: "Vamos a desplegar FastAPI y no JS en Kubernetes.")
        #expect(fastAPI == DictationReplacement(trigger: "fase API", replacement: "FastAPI"))

        let nodeJS = DictationEditLearner.extract(
            pasted: "Vamos a desplegar FastAPI y no JS en Kubernetes.",
            edited: "Vamos a desplegar FastAPI y Node.js en Kubernetes.")
        #expect(nodeJS == DictationReplacement(trigger: "no JS", replacement: "Node.js"))

        let punctuated = DictationEditLearner.extract(
            pasted: "Vamos a desplegar fases. PI en Kubernetes.",
            edited: "Vamos a desplegar FastAPI en Kubernetes.")
        #expect(punctuated == DictationReplacement(trigger: "fases. PI", replacement: "FastAPI"))

        let shortPhrase = DictationEditLearner.extract(
            pasted: "sign off",
            edited: "Best regards")
        #expect(shortPhrase == DictationReplacement(trigger: "sign off", replacement: "Best regards"))

        // Balanced trailing delimiters in code expressions stay intact.
        let codeCall = DictationEditLearner.extract(
            pasted: "call print function here",
            edited: "call print() here")
        #expect(codeCall == DictationReplacement(trigger: "print function", replacement: "print()"))

        // Internal whitespace in heard trigger collapses to a single space.
        let spaced = DictationEditLearner.extract(
            pasted: "deploy fase   API now",
            edited: "deploy FastAPI now")
        #expect(spaced == DictationReplacement(trigger: "fase API", replacement: "FastAPI"))
    }

    @Test
    func editLearnerIgnoresInsertionsDeletionsNumbersFunctionWordsAndExistingRules() {
        // Pure insertion (user kept typing)
        #expect(DictationEditLearner.extract(
            pasted: "Vamos hoy", edited: "Vamos hoy temprano") == nil)
        // Trailing multi-word continuation at end of sentence
        #expect(DictationEditLearner.extract(
            pasted: "Vamos a comer hoy.", edited: "Vamos a comer en casa ahora.") == nil)
        // Pure deletion (user backspaced)
        #expect(DictationEditLearner.extract(
            pasted: "Vamos hoy temprano", edited: "Vamos hoy") == nil)
        // Only outer punctuation changed
        #expect(DictationEditLearner.extract(
            pasted: "Vamos hoy", edited: "Vamos hoy.") == nil)
        // Run-on sentence split capitalization
        #expect(DictationEditLearner.extract(
            pasted: "I'll send it now thanks", edited: "I'll send it now. Thanks") == nil)
        #expect(DictationEditLearner.extract(
            pasted: "Hola Juan buenos días", edited: "Hola Juan,\nBuenos días") == nil)
        // Sentence case at the start of the paste
        #expect(DictationEditLearner.extract(
            pasted: "hola mundo", edited: "Hola mundo") == nil)
        #expect(DictationEditLearner.extract(
            pasted: "Github is down", edited: "github is down") == nil)
        // Numeric fact change
        #expect(DictationEditLearner.extract(
            pasted: "Send 3 copies today", edited: "Send 4 copies today") == nil)
        // Single trivial function word swap (including accented Spanish)
        #expect(DictationEditLearner.extract(
            pasted: "Put it in the box", edited: "Put it on the box") == nil)
        #expect(DictationEditLearner.extract(
            pasted: "Dime sí puedes venir", edited: "Dime si puedes venir") == nil)
        // Too wide (> 3 changed words / two separate edits)
        #expect(DictationEditLearner.extract(
            pasted: "a b c d e f", edited: "a X c d Y f") == nil)
        // Already known rule
        let existing = [DictationReplacement(trigger: "fase API", replacement: "FastAPI")]
        #expect(DictationEditLearner.extract(
            pasted: "desplegar fase API hoy", edited: "desplegar FastAPI hoy", existing: existing) == nil)
    }

    @Test
    func bilingualSpokenUrlsSchemesDotArtifactsAndPathsAssembleSafely() {
        let lexicon = DictationLexicon { word, spanish in
            if spanish {
                return ["empresas", "burbuja", "revisa", "en", "con", "hoy", "barra"].contains(word)
            }
            return ["apple", "many", "companies", "check", "slash", "fast", "past", "face"].contains(word)
        }
        let cases: [(String, String)] = [
            ("Check github dot.com slash secreteo.", "Check github.com/secreteo."),
            ("Visita github punto.com barra secreteo hoy", "Visita github.com/secreteo hoy"),
            (
                "Revisa en HTTPS. dos puntos slash slash github.com slash secreteo.",
                "Revisa en https://github.com/secreteo."
            ),
            (
                "Open https colon slash slash github dot com slash johnny4young slash secreteo",
                "Open https://github.com/johnny4young/secreteo"
            ),
            (
                "Check HTTPS slash github.com slash secreteo.",
                "Check https://github.com/secreteo."
            ),
            (
                "Abre http dos puntos barra barra api punto secreteo punto dev diagonal v1.0 diagonal health.",
                "Abre http://api.secreteo.dev/v1.0/health."
            ),
            (
                "Go to https:// github.com, slash docs, slash api",
                "Go to https://github.com/docs/api"
            ),
            (
                "Open apple dot com slash store",
                "Open apple.com/store"
            ),
            (
                "Visit https slash slash apple dot com",
                "Visit https://apple.com"
            ),
            // Prose, sentence boundaries, emails, and plain words must stay untouched.
            ("Check https://github.com. Slash is a guitarist.", "Check https://github.com. Slash is a guitarist."),
            ("Visit example.com/foo. Slash is cool.", "Visit example.com/foo. Slash is cool."),
            ("Visita cafe\u{0301} punto com hoy", "Visita café.com hoy"),
            ("Email hi@github.com slash foo", "Email hi@github.com slash foo"),
            ("Many dot com companies failed", "Many dot com companies failed"),
            ("Las empresas punto com quebraron", "Las empresas punto com quebraron"),
            ("HTTP is a protocol", "HTTP is a protocol")
        ]
        for (input, expected) in cases {
            let actual = DictationTextRules.apply(
                input, replacements: [], removeFillers: false, spokenCommands: true, lexicon: lexicon)
            #expect(actual == expected, "input: \(input)")
        }

        // Explicit user triggers spanning a spoken URL phrase keep it literal for the replacement pass.
        let rules = [
            DictationReplacement(trigger: "github.com slash secreteo", replacement: "REPO_URL"),
            DictationReplacement(trigger: "https slash slash github dot com", replacement: "GH_HOME")
        ]
        #expect(DictationTextRules.apply(
            "Check github.com slash secreteo and https slash slash github dot com",
            replacements: rules, removeFillers: false, spokenCommands: true, lexicon: lexicon)
            == "Check REPO_URL and GH_HOME")
    }

    @Test
    func multiWordReplacementTriggersTolerateRecognizerPausePunctuation() {
        let rules = [
            DictationReplacement(trigger: "no JS", replacement: "Node.js"),
            DictationReplacement(trigger: "fase API", replacement: "FastAPI"),
            DictationReplacement(trigger: "sign off", replacement: "Best regards"),
            DictationReplacement(trigger: "fases. PI", replacement: "FastAPI-Exact"),
            DictationReplacement(trigger: "fases PI", replacement: "FastAPI-Loose")
        ]
        let actual = DictationTextRules.apply(
            "Desplegar fase. API y no. JS; also fase, API and no, JS. Sign. off",
            replacements: rules, removeFillers: false, spokenCommands: true,
            vocabulary: ["FastAPI", "Node.js"], lexicon: Self.testLexicon)
        #expect(actual == "Desplegar FastAPI y Node.js; also FastAPI and Node.js. Best regards")

        // Exact punctuation-bearing trigger still wins over a shorter pause-tolerant trigger.
        #expect(DictationTextRules.apply(
            "deploy fases. PI and fases PI", replacements: rules, removeFillers: false)
            == "deploy FastAPI-Exact and FastAPI-Loose")

        // Never match across line breaks or exclamation/question sentence boundaries.
        #expect(DictationTextRules.apply(
            "no\nJS and no! JS and no? JS", replacements: rules, removeFillers: false)
            == "no\nJS and no! JS and no? JS")
    }

    @Test
    func spokenDotAndPhoneticSplitCompoundsNormalizeWithoutFalsePositives() {
        let lexicon = DictationLexicon { word, spanish in
            if spanish {
                return ["fase", "fases", "no", "vino", "el", "la", "de"].contains(word)
            }
            return [
                "fast", "past", "face", "app", "get", "hub", "node", "next", "just", "in", "it", "is", "docs",
                "open", "graph", "run", "build", "migrate", "files", "spec", "dashboard", "pipeline"
            ].contains(word)
        }
        let vocab = [
            "FastAPI", "PostgreSQL", "GraphQL", "GitHub", "Node.js", "Next.js", "OpenAI", "Mariano", "Justin"
        ]
        let input = "deploy fase API, guit hub, graf QL, post gresql, node gs, node dot js, node punto js, next dot.js."
        let actual = DictationVocabularyNormalizer.applying(vocab, to: input, lexicon: lexicon)
        #expect(
            actual == "deploy FastAPI, GitHub, GraphQL, PostgreSQL, Node.js, Node.js, Node.js, Next.js.")

        // Anti-false-positive guards: real English phrases, distinct acronyms, sentence periods, and flat names.
        let safeProse = "the past API, face API, fast app, get hub, open API spec, open api, fast KPI dashboard, "
            + "graph ML pipeline, node TS files, node ts. It is fast. API docs. María no vino just in time."
        #expect(DictationVocabularyNormalizer.applying(vocab, to: safeProse, lexicon: lexicon) == safeProse)

        // Missing dictionary fails closed on fuzzy split compounds, while spoken-dot exact terms still work.
        let missing = DictationLexicon { _, _ in nil }
        #expect(DictationVocabularyNormalizer.applying(
            vocab, to: "guit hub and node dot js", lexicon: missing) == "guit hub and Node.js")
    }
}
