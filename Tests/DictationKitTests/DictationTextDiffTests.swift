import DictationKit
import Foundation
import Testing

struct DictationTextDiffTests {
    @Test
    func hasMeaningfulDifferenceSuppressesTrimmedEqualAndEmptyOriginals() {
        #expect(!DictationTextDiff.hasMeaningfulDifference(original: "Ship the patch.", delivered: "Ship the patch."))
        #expect(!DictationTextDiff.hasMeaningfulDifference(original: "  Ship the patch.  ", delivered: "Ship the patch."))
        #expect(!DictationTextDiff.hasMeaningfulDifference(original: "\tShip the patch.\n", delivered: "Ship the patch."))
        #expect(!DictationTextDiff.hasMeaningfulDifference(original: "", delivered: "Ship the patch."))
        #expect(!DictationTextDiff.hasMeaningfulDifference(original: "   \n ", delivered: "Ship the patch."))
        #expect(DictationTextDiff.hasMeaningfulDifference(original: "eh ship the patch", delivered: "Ship the patch."))
        #expect(DictationTextDiff.hasMeaningfulDifference(original: "hello world", delivered: "Hello world"))
    }

    @Test
    func roundTripInvariantHoldsAcrossDiverseInputs() {
        let pairs: [(String, String)] = [
            ("", ""),
            ("", "Added text."),
            ("Removed text.", ""),
            ("um, check the cubernetis cluster at con osos", "Check the Kubernetes cluster at Cognosos"),
            ("line one\r\nline two\nline three", "Line one\r\nLine 2\nline three"),
            ("caf\u{0065}\u{0301} ☕️ rocket 🚀", "caf\u{00E9} ☕️ rocket 🚀"),
            ("google.con and we're using node-js", "google.com and we've using Node.js"),
            ("  leading   and\ttrailing  ", "leading and trailing")
        ]
        for (original, delivered) in pairs {
            let diff = DictationTextDiff(original: original, delivered: delivered)
            #expect(diff.originalRuns.map(\.text).joined() == original)
            #expect(diff.deliveredRuns.map(\.text).joined() == delivered)
        }
    }

    @Test
    func fillerRemovalAndSentenceStartCaseStayCleanWithOtherChanges() {
        let spanish = DictationTextDiff(
            original: "eh no borres estas notas",
            delivered: "No borres estas notas.")
        #expect(spanish.originalRuns == [
            .init(text: "eh", kind: .removed),
            .init(text: " no borres estas notas", kind: .unchanged)
        ])
        #expect(spanish.deliveredRuns == [
            .init(text: "No borres estas notas", kind: .unchanged),
            .init(text: ".", kind: .added)
        ])
        #expect(spanish.replacements.isEmpty)

        let english = DictationTextDiff(
            original: "um, check the cubernetis",
            delivered: "Check the Kubernetes")
        #expect(english.originalRuns == [
            .init(text: "um,", kind: .removed),
            .init(text: " check the ", kind: .unchanged),
            .init(text: "cubernetis", kind: .replaced)
        ])
        #expect(english.deliveredRuns == [
            .init(text: "Check the ", kind: .unchanged),
            .init(text: "Kubernetes", kind: .added)
        ])
        #expect(english.replacements == [.init(trigger: "cubernetis", replacement: "Kubernetes")])
    }

    @Test
    func sentenceStartCapitalizationPromotesWhenSoleDifference() {
        let diff = DictationTextDiff(original: "hello world", delivered: "Hello world")
        #expect(diff.originalRuns == [
            .init(text: "hello", kind: .replaced),
            .init(text: " world", kind: .unchanged)
        ])
        #expect(diff.deliveredRuns == [
            .init(text: "Hello", kind: .added),
            .init(text: " world", kind: .unchanged)
        ])
        #expect(diff.replacements.isEmpty)
    }

    @Test
    func sentenceStartCapitalizationWorksAfterOpeningPunctuationAndLineBreaks() {
        let inverted = DictationTextDiff(
            original: "¿eh hola mundo?",
            delivered: "¿Hola mundo?")
        #expect(inverted.originalRuns == [
            .init(text: "¿", kind: .unchanged),
            .init(text: "eh", kind: .removed),
            .init(text: " hola mundo?", kind: .unchanged)
        ])
        #expect(inverted.deliveredRuns == [.init(text: "¿Hola mundo?", kind: .unchanged)])

        let multiline = DictationTextDiff(
            original: "first line.\nsecond cubernetis",
            delivered: "First line.\nSecond Kubernetes")
        #expect(multiline.deliveredRuns == [
            .init(text: "First line.\nSecond ", kind: .unchanged),
            .init(text: "Kubernetes", kind: .added)
        ])
        #expect(multiline.replacements == [.init(trigger: "cubernetis", replacement: "Kubernetes")])
    }

    @Test
    func caseChangesInsideASentenceAreMarkedButNotTaught() {
        let acronym = DictationTextDiff(original: "abrir el pr", delivered: "abrir el PR")
        #expect(acronym.originalRuns == [
            .init(text: "abrir el ", kind: .unchanged),
            .init(text: "pr", kind: .replaced)
        ])
        #expect(acronym.deliveredRuns == [
            .init(text: "abrir el ", kind: .unchanged),
            .init(text: "PR", kind: .added)
        ])
        #expect(acronym.replacements.isEmpty)
    }

    @Test(arguments: [
        ("I went home. Then I slept", "I went home, then I slept", "Then"),
        ("buy milk\ncall mom", "- Buy milk\n- Call mom", "call"),
        ("buy milk call mom", "1) Buy milk\n2) Call mom", "buy"),
        ("remember check the logs", "Remember: Check the logs", "check"),
        ("she said hello there", "She said \"Hello there\"", "hello")
    ])
    func capitalsOwedToThePositionAreNotChanges(original: String, delivered: String, word: String) {
        let diff = DictationTextDiff(original: original, delivered: delivered)
        #expect(!diff.originalRuns.contains { $0.kind == .replaced && $0.text.contains(word) })
        #expect(diff.replacements.isEmpty)
    }

    @Test(arguments: [
        // Said in another language.
        ("hola Ana, gracias por el informe", "Hello Ana, thanks for the report"),
        ("voy a londres con Ana", "I am going to London with Ana"),
        // Only the case or the accents.
        ("i love new york", "I love New York"),
        ("visual studio code and react native", "Visual Studio Code and React Native"),
        ("la casa esta lejos", "la casa está lejos"),
        // The capital of a sentence over an ordinary word.
        ("wich one is it", "Which one is it?"),
        // Spoken commands.
        ("deploy cubernetis period", "Deploy Kubernetes."),
        ("hay que revisar cubernetis punto", "Hay que revisar Kubernetes."),
        ("deploy the cubernetis new line", "Deploy the Kubernetes\n"),
        // Formatting marks.
        ("ship it tomorow", "Ship it \u{2014} tomorrow"),
        ("run comit now", "Run `commit` now"),
        ("deploy cubernetis and test it", "Deploy **Kubernetes** and test it"),
        ("we need cubernetis today", "We need\n- Kubernetes today"),
        // Grammar.
        ("they was here", "They were here"), ("we are here", "We am here"),
        ("a dash b", "a \u{2014} b"), ("see you on monday then", "See you on Mondays then"),
        ("we're ready", "we've ready")
    ])
    func doubtfulCorrectionsAreNotTaught(original: String, delivered: String) {
        let diff = DictationTextDiff(original: original, delivered: delivered)
        #expect(diff.replacements.isEmpty, "\(diff.replacements)")
    }

    @Test
    func aTextMostlyInOtherWordsTeachesNothing() {
        let unknown = DictationLexicon { _, _ in false }
        let translated = DictationTextDiff(
            original: "hoy, londres, gracias", delivered: "Today, London, thanks", lexicon: unknown)
        #expect(translated.replacements.isEmpty)
        let corrected = DictationTextDiff(
            original: "today, lundon, thanks", delivered: "Today, London, thanks", lexicon: unknown)
        #expect(corrected.replacements == [.init(trigger: "lundon", replacement: "London")])
    }

    @Test
    func anEverydayWordIsNotTaughtAlone() {
        let lexicon = DictationLexicon { word, spanish in !spanish && ["June", "cloud", "code"].contains(word) }
        let taught = { (original: String, delivered: String) in
            DictationTextDiff(original: original, delivered: delivered, lexicon: lexicon).replacements.map(\.trigger)
        }
        #expect(taught("we meet in june with the team", "We meet in July with the team").isEmpty)
        #expect(taught("ask cloud about the plan", "Ask Claude about the plan").isEmpty)
        #expect(taught("check the cubernetis cluster", "Check the Kubernetes cluster") == ["cubernetis"])
        #expect(taught("we meet in con osos today", "We meet in Cognosos today") == ["con osos"])
    }

    @Test(arguments: [
        ("check the cubernetis cluster", "Check the Kubernetes cluster.", "cubernetis", "Kubernetes"),
        ("I use Cubernetis daily", "I use Kubernetes daily", "Cubernetis", "Kubernetes"),
        ("deploy fase api today", "Deploy FastAPI today.", "fase api", "FastAPI"),
        ("open fase eh api now", "Open FastAPI now.", "fase api", "FastAPI"),
        ("fase api is ready now", "FastAPI is ready now", "fase api", "FastAPI"),
        ("antes de ir a con osos", "Antes de ir a Cognosos.", "con osos", "Cognosos"),
        ("use node-js here", "Use Node.js here", "node-js", "Node.js")
    ])
    func misheardTermsAreTaught(original: String, delivered: String, trigger: String, replacement: String) {
        let diff = DictationTextDiff(original: original, delivered: delivered)
        #expect(diff.replacements == [.init(trigger: trigger, replacement: replacement)])
    }

    @Test
    func multiWordMishearingCoalescesInnerSpaceAndKeepsOuterSpacesUnchanged() {
        let diff = DictationTextDiff(
            original: "en con osos antes",
            delivered: "en Cognosos antes")
        #expect(diff.originalRuns == [
            .init(text: "en ", kind: .unchanged),
            .init(text: "con osos", kind: .replaced),
            .init(text: " antes", kind: .unchanged)
        ])
        #expect(diff.deliveredRuns == [
            .init(text: "en ", kind: .unchanged),
            .init(text: "Cognosos", kind: .added),
            .init(text: " antes", kind: .unchanged)
        ])
        #expect(diff.replacements == [.init(trigger: "con osos", replacement: "Cognosos")])
    }

    @Test
    func fillerPeelingHandlesPunctuationAndPreservesAllCapsER() {
        let fillers = DictationTextDiff(
            original: "um, uh, cubernetis",
            delivered: "Kubernetes")
        #expect(fillers.originalRuns == [
            .init(text: "um, uh,", kind: .removed),
            .init(text: " ", kind: .unchanged),
            .init(text: "cubernetis", kind: .replaced)
        ])
        #expect(fillers.deliveredRuns == [.init(text: "Kubernetes", kind: .added)])

        let trailing = DictationTextDiff(
            original: "cubernetis, uh",
            delivered: "Kubernetes")
        #expect(trailing.originalRuns == [
            .init(text: "cubernetis", kind: .replaced),
            .init(text: ", uh", kind: .removed)
        ])

        let domainWithTrailingFiller = DictationTextDiff(
            original: "open google.con, uh now",
            delivered: "open google.com now")
        #expect(domainWithTrailingFiller.replacements == [.init(trigger: "google.con", replacement: "google.com")])

        let allCapsER = DictationTextDiff(
            original: "ER",
            delivered: "emergency room")
        #expect(allCapsER.originalRuns == [.init(text: "ER", kind: .replaced)])
        #expect(allCapsER.deliveredRuns == [.init(text: "emergency room", kind: .added)])
    }

    @Test
    func symmetricFullWordBoundaryExpansionExpandsCompoundsAndDropsAsymmetricPunctuation() {
        let domain = DictationTextDiff(original: "open google.con now", delivered: "open google.com now")
        #expect(domain.replacements == [.init(trigger: "google.con", replacement: "google.com")])

        let hyphen = DictationTextDiff(original: "use node-js here", delivered: "use Node.js here")
        #expect(hyphen.replacements == [.init(trigger: "node-js", replacement: "Node.js")])

        let questionEn = DictationTextDiff(
            original: "are you there question mark",
            delivered: "Are you there?")
        #expect(questionEn.replacements.isEmpty)

        let questionEs = DictationTextDiff(
            original: "secreteo signo de pregunta",
            delivered: "secreteo?")
        #expect(questionEs.replacements.isEmpty)

        let spokenDomain = DictationTextDiff(
            original: "visit amazon punto com",
            delivered: "visit amazon.com")
        #expect(spokenDomain.replacements.isEmpty)
    }

    @Test
    func learnerGuardsExcludeFunctionWordsSingleLettersNumbersAndLongRewrites() {
        let functionWordEn = DictationTextDiff(original: "it is fine", delivered: "it are fine")
        #expect(functionWordEn.replacements.isEmpty)

        let functionWordEs = DictationTextDiff(original: "ver la casa", delivered: "ver el casa")
        #expect(functionWordEs.replacements.isEmpty)

        let singleLetter = DictationTextDiff(original: "and i went", delivered: "and I went")
        #expect(singleLetter.originalRuns.contains(.init(text: "i", kind: .replaced)))
        #expect(singleLetter.replacements.isEmpty)

        let numericToWord = DictationTextDiff(original: "buy 3 apples", delivered: "buy three apples")
        #expect(numericToWord.replacements.isEmpty)

        let numericToNumber = DictationTextDiff(original: "buy 10 apples", delivered: "buy 20 apples")
        #expect(numericToNumber.replacements.isEmpty)

        let spokenPunct = DictationTextDiff(original: "signo de pregunta", delivered: "?")
        #expect(spokenPunct.originalRuns == [.init(text: "signo de pregunta", kind: .replaced)])
        #expect(spokenPunct.deliveredRuns == [.init(text: "?", kind: .added)])
        #expect(spokenPunct.replacements.isEmpty)

        let longRewrite = DictationTextDiff(
            original: "alpha beta gamma delta epsilon",
            delivered: "summary")
        #expect(longRewrite.replacements.isEmpty)

        let longDelivered = DictationTextDiff(
            original: "cubernetis",
            delivered: "one two three four five")
        #expect(longDelivered.replacements.isEmpty)
    }

    @Test
    func everyDistinctCorrectionIsReportedOnce() {
        let repeated = DictationTextDiff(
            original: "check cubernetis and then Cubernetis again",
            delivered: "check Kubernetes and then Kubernetes again")
        #expect(repeated.replacements == [.init(trigger: "cubernetis", replacement: "Kubernetes")])

        let pairs = [
            ("cubernetis", "Kubernetes"), ("fase api", "FastAPI"), ("con osos", "Cognosos"), ("node-js", "Node.js"),
            ("grafanna", "Grafana"), ("terrafrom", "Terraform"), ("ansibel", "Ansible"), ("yubikei", "YubiKey")
        ]
        let many = DictationTextDiff(
            original: pairs.map { "and then \($0.0)" }.joined(separator: " "),
            delivered: pairs.map { "and then \($0.1)" }.joined(separator: " "))
        #expect(many.replacements.map(\.replacement) == pairs.map(\.1))
    }

    @Test
    func unicodeCanonicalEquivalenceAndNewlineBoundaryHandling() {
        let nfd = "caf\u{0065}\u{0301} cubernetis"
        let nfc = "caf\u{00E9} Kubernetes"
        let diff = DictationTextDiff(original: nfd, delivered: nfc)
        #expect(diff.originalRuns == [
            .init(text: "caf\u{0065}\u{0301} ", kind: .unchanged),
            .init(text: "cubernetis", kind: .replaced)
        ])
        #expect(diff.deliveredRuns == [
            .init(text: "caf\u{00E9} ", kind: .unchanged),
            .init(text: "Kubernetes", kind: .added)
        ])
        #expect(diff.originalRuns.map(\.text).joined().utf8.elementsEqual(nfd.utf8))
        #expect(diff.deliveredRuns.map(\.text).joined().utf8.elementsEqual(nfc.utf8))

        let crlf = DictationTextDiff(original: "um\r\nuh", delivered: "")
        #expect(crlf.originalRuns == [
            .init(text: "um", kind: .removed),
            .init(text: "\r\n", kind: .unchanged),
            .init(text: "uh", kind: .removed)
        ])
    }

    @Test
    func textsOverTheByteOrTokenLimitStayUnmarked() {
        // 1,024 words, 1,023 spaces and a closing mark are 2,048 tokens.
        let words = (0..<1_024).map { "w\($0)" }.joined(separator: " ")
        let long = String(repeating: "a", count: DictationTextDiff.maximumUTF8Bytes)
        for (original, delivered, isMarked) in [
            (words + ".", words + "?", true), (words + ".!", words + "?", false),
            (long, "short", true), (long + "a", "short", false)
        ] {
            let diff = DictationTextDiff(original: original, delivered: delivered)
            #expect(diff.originalRuns.contains { $0.kind != .unchanged } == isMarked)
            #expect(diff.deliveredRuns.contains { $0.kind != .unchanged } == isMarked)
            #expect(diff.originalRuns.map(\.text).joined() == original)
            #expect(diff.deliveredRuns.map(\.text).joined() == delivered)
        }
    }

    @Test
    func completelyDisjointInputsAtMaximumTokensPreserveRoundTrip() {
        // 1024 words + 1023 spaces = 2047 tokens, well under 24_000 bytes.
        let original = (0..<1_024).map { "a\($0)" }.joined(separator: " ")
        let delivered = (0..<1_024).map { "b\($0)" }.joined(separator: " ")
        let diff = DictationTextDiff(original: original, delivered: delivered)
        #expect(diff.originalRuns == [.init(text: original, kind: .replaced)])
        #expect(diff.deliveredRuns == [.init(text: delivered, kind: .added)])
        #expect(diff.originalRuns.map(\.text).joined() == original)
        #expect(diff.deliveredRuns.map(\.text).joined() == delivered)
        #expect(diff.replacements.isEmpty)
    }

    @Test
    func unspacedMarksCostNoMoreThanQuadraticTime() {
        // Four times the size is about sixteen times the work; it was over fifty.
        func fastest(_ count: Int) -> Duration {
            let original = String(repeating: ",.", count: count / 2)
            let delivered = String(repeating: ";.!", count: count / 3)
            return (0..<3).map { _ in
                ContinuousClock().measure { _ = DictationTextDiff(original: original, delivered: delivered) }
            }.min() ?? .zero
        }
        let ratio = fastest(1_024) / fastest(256)
        #expect(ratio < 32, "\(ratio)")
    }
}
