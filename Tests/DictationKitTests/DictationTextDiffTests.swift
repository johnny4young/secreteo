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
    func midSentenceAndAcronymCasingHighlightAndSuggestReplacements() {
        let acronym = DictationTextDiff(original: "abrir el pr", delivered: "abrir el PR")
        #expect(acronym.originalRuns == [
            .init(text: "abrir el ", kind: .unchanged),
            .init(text: "pr", kind: .replaced)
        ])
        #expect(acronym.deliveredRuns == [
            .init(text: "abrir el ", kind: .unchanged),
            .init(text: "PR", kind: .added)
        ])
        #expect(acronym.replacements == [.init(trigger: "pr", replacement: "PR")])

        let closed = DictationTextDiff(original: "abrir el pr", delivered: "Abrir el PR.")
        #expect(closed.replacements == [.init(trigger: "pr", replacement: "PR")], "a closing mark is not a mishearing")

        let camel = DictationTextDiff(original: "use fastapi", delivered: "use FastAPI")
        #expect(camel.originalRuns == [
            .init(text: "use ", kind: .unchanged),
            .init(text: "fastapi", kind: .replaced)
        ])
        #expect(camel.deliveredRuns == [
            .init(text: "use ", kind: .unchanged),
            .init(text: "FastAPI", kind: .added)
        ])
        #expect(camel.replacements == [.init(trigger: "fastapi", replacement: "FastAPI")])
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
        #expect(fillers.replacements == [.init(trigger: "cubernetis", replacement: "Kubernetes")])

        let trailing = DictationTextDiff(
            original: "cubernetis, uh",
            delivered: "Kubernetes")
        #expect(trailing.originalRuns == [
            .init(text: "cubernetis", kind: .replaced),
            .init(text: ", uh", kind: .removed)
        ])
        #expect(trailing.replacements == [.init(trigger: "cubernetis", replacement: "Kubernetes")])

        let domainWithTrailingFiller = DictationTextDiff(
            original: "open google.con, uh now",
            delivered: "open google.com now")
        #expect(domainWithTrailingFiller.replacements == [.init(trigger: "google.con", replacement: "google.com")])

        let allCapsER = DictationTextDiff(
            original: "ER",
            delivered: "emergency room")
        #expect(allCapsER.originalRuns == [.init(text: "ER", kind: .replaced)])
        #expect(allCapsER.deliveredRuns == [.init(text: "emergency room", kind: .added)])
        #expect(allCapsER.replacements == [.init(trigger: "ER", replacement: "emergency room")])
    }

    @Test
    func symmetricFullWordBoundaryExpansionExpandsCompoundsAndDropsAsymmetricPunctuation() {
        let domain = DictationTextDiff(original: "open google.con now", delivered: "open google.com now")
        #expect(domain.replacements == [.init(trigger: "google.con", replacement: "google.com")])

        let contraction = DictationTextDiff(original: "we're ready", delivered: "we've ready")
        #expect(contraction.replacements == [.init(trigger: "we're", replacement: "we've")])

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
    func replacementsDeduplicateCaseInsensitivelyAndRespectCap() {
        let duplicate = DictationTextDiff(
            original: "cubernetis and Cubernetis",
            delivered: "Kubernetes and Kubernetes")
        #expect(duplicate.replacements == [.init(trigger: "cubernetis", replacement: "Kubernetes")])

        let pairs = (1...8).map { ("heard\($0)", "Fixed\($0)") }
        let original = pairs.map(\.0).joined(separator: " keep ")
        let delivered = pairs.map(\.1).joined(separator: " keep ")
        let capped = DictationTextDiff(original: original, delivered: delivered)
        #expect(capped.replacements.count == DictationTextDiff.maximumReplacements)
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
}
