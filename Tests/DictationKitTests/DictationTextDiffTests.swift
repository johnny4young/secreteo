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
            let diff = DictationTextDiff.compute(original: original, delivered: delivered)
            #expect(diff.originalRuns.map(\.text).joined() == original)
            #expect(diff.deliveredRuns.map(\.text).joined() == delivered)
        }
    }

    @Test
    func fillerRemovalAndSentenceStartCaseStayCleanWithOtherChanges() {
        let spanish = DictationTextDiff.compute(
            original: "eh no borres estas notas",
            delivered: "No borres estas notas.")
        #expect(!spanish.isTruncatedFallback)
        #expect(spanish.originalRuns == [
            .init(text: "eh", kind: .removed),
            .init(text: " no borres estas notas", kind: .unchanged)
        ])
        #expect(spanish.deliveredRuns == [
            .init(text: "No borres estas notas", kind: .unchanged),
            .init(text: ".", kind: .added)
        ])
        #expect(spanish.teachCandidates.isEmpty)

        let english = DictationTextDiff.compute(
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
        #expect(english.teachCandidates == [.init(heard: "cubernetis", delivered: "Kubernetes")])
    }

    @Test
    func sentenceStartCapitalizationPromotesWhenSoleDifference() {
        let diff = DictationTextDiff.compute(original: "hello world", delivered: "Hello world")
        #expect(diff.originalRuns == [
            .init(text: "hello", kind: .replaced),
            .init(text: " world", kind: .unchanged)
        ])
        #expect(diff.deliveredRuns == [
            .init(text: "Hello", kind: .added),
            .init(text: " world", kind: .unchanged)
        ])
        #expect(diff.teachCandidates.isEmpty)
    }

    @Test
    func sentenceStartCapitalizationWorksAfterOpeningPunctuationAndLineBreaks() {
        let inverted = DictationTextDiff.compute(
            original: "¿eh hola mundo?",
            delivered: "¿Hola mundo?")
        #expect(inverted.originalRuns == [
            .init(text: "¿", kind: .unchanged),
            .init(text: "eh", kind: .removed),
            .init(text: " hola mundo?", kind: .unchanged)
        ])
        #expect(inverted.deliveredRuns == [.init(text: "¿Hola mundo?", kind: .unchanged)])

        let multiline = DictationTextDiff.compute(
            original: "first line.\nsecond cubernetis",
            delivered: "First line.\nSecond Kubernetes")
        #expect(multiline.deliveredRuns == [
            .init(text: "First line.\nSecond ", kind: .unchanged),
            .init(text: "Kubernetes", kind: .added)
        ])
        #expect(multiline.teachCandidates == [.init(heard: "cubernetis", delivered: "Kubernetes")])
    }

    @Test
    func midSentenceAndAcronymCasingHighlightAndEmitTeachCandidates() {
        let acronym = DictationTextDiff.compute(original: "abrir el pr", delivered: "abrir el PR")
        #expect(acronym.originalRuns == [
            .init(text: "abrir el ", kind: .unchanged),
            .init(text: "pr", kind: .replaced)
        ])
        #expect(acronym.deliveredRuns == [
            .init(text: "abrir el ", kind: .unchanged),
            .init(text: "PR", kind: .added)
        ])
        #expect(acronym.teachCandidates == [.init(heard: "pr", delivered: "PR")])

        let camel = DictationTextDiff.compute(original: "use fastapi", delivered: "use FastAPI")
        #expect(camel.originalRuns == [
            .init(text: "use ", kind: .unchanged),
            .init(text: "fastapi", kind: .replaced)
        ])
        #expect(camel.deliveredRuns == [
            .init(text: "use ", kind: .unchanged),
            .init(text: "FastAPI", kind: .added)
        ])
        #expect(camel.teachCandidates == [.init(heard: "fastapi", delivered: "FastAPI")])
    }

    @Test
    func multiWordMishearingCoalescesInnerSpaceAndKeepsOuterSpacesUnchanged() {
        let diff = DictationTextDiff.compute(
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
        #expect(diff.teachCandidates == [.init(heard: "con osos", delivered: "Cognosos")])
    }

    @Test
    func fillerPeelingHandlesPunctuationAndPreservesAllCapsER() {
        let fillers = DictationTextDiff.compute(
            original: "um, uh, cubernetis",
            delivered: "Kubernetes")
        #expect(fillers.originalRuns == [
            .init(text: "um, uh,", kind: .removed),
            .init(text: " ", kind: .unchanged),
            .init(text: "cubernetis", kind: .replaced)
        ])
        #expect(fillers.deliveredRuns == [.init(text: "Kubernetes", kind: .added)])
        #expect(fillers.teachCandidates == [.init(heard: "cubernetis", delivered: "Kubernetes")])

        let trailing = DictationTextDiff.compute(
            original: "cubernetis, uh",
            delivered: "Kubernetes")
        #expect(trailing.originalRuns == [
            .init(text: "cubernetis", kind: .replaced),
            .init(text: ", uh", kind: .removed)
        ])
        #expect(trailing.teachCandidates == [.init(heard: "cubernetis", delivered: "Kubernetes")])

        let domainWithTrailingFiller = DictationTextDiff.compute(
            original: "open google.con, uh now",
            delivered: "open google.com now")
        #expect(domainWithTrailingFiller.teachCandidates == [.init(heard: "google.con", delivered: "google.com")])

        let allCapsER = DictationTextDiff.compute(
            original: "ER",
            delivered: "emergency room")
        #expect(allCapsER.originalRuns == [.init(text: "ER", kind: .replaced)])
        #expect(allCapsER.deliveredRuns == [.init(text: "emergency room", kind: .added)])
        #expect(allCapsER.teachCandidates == [.init(heard: "ER", delivered: "emergency room")])
    }

    @Test
    func symmetricFullWordBoundaryExpansionExpandsCompoundsAndDropsAsymmetricPunctuation() {
        let domain = DictationTextDiff.compute(original: "open google.con now", delivered: "open google.com now")
        #expect(domain.teachCandidates == [.init(heard: "google.con", delivered: "google.com")])

        let contraction = DictationTextDiff.compute(original: "we're ready", delivered: "we've ready")
        #expect(contraction.teachCandidates == [.init(heard: "we're", delivered: "we've")])

        let hyphen = DictationTextDiff.compute(original: "use node-js here", delivered: "use Node.js here")
        #expect(hyphen.teachCandidates == [.init(heard: "node-js", delivered: "Node.js")])

        let questionEn = DictationTextDiff.compute(
            original: "are you there question mark",
            delivered: "Are you there?")
        #expect(questionEn.teachCandidates.isEmpty)

        let questionEs = DictationTextDiff.compute(
            original: "secreteo signo de pregunta",
            delivered: "secreteo?")
        #expect(questionEs.teachCandidates.isEmpty)

        let spokenDomain = DictationTextDiff.compute(
            original: "visit amazon punto com",
            delivered: "visit amazon.com")
        #expect(spokenDomain.teachCandidates.isEmpty)
    }

    @Test
    func learnerGuardsExcludeFunctionWordsSingleLettersNumbersNewlinesAndLongRewrites() {
        let functionWordEn = DictationTextDiff.compute(original: "it is fine", delivered: "it are fine")
        #expect(functionWordEn.teachCandidates.isEmpty)

        let functionWordEs = DictationTextDiff.compute(original: "ver la casa", delivered: "ver el casa")
        #expect(functionWordEs.teachCandidates.isEmpty)

        let singleLetter = DictationTextDiff.compute(original: "and i went", delivered: "and I went")
        #expect(singleLetter.originalRuns.contains(.init(text: "i", kind: .replaced)))
        #expect(singleLetter.teachCandidates.isEmpty)

        let numericToWord = DictationTextDiff.compute(original: "buy 3 apples", delivered: "buy three apples")
        #expect(numericToWord.teachCandidates.isEmpty)

        let numericToNumber = DictationTextDiff.compute(original: "buy 10 apples", delivered: "buy 20 apples")
        #expect(numericToNumber.teachCandidates.isEmpty)

        let spokenPunct = DictationTextDiff.compute(original: "signo de pregunta", delivered: "?")
        #expect(spokenPunct.originalRuns == [.init(text: "signo de pregunta", kind: .replaced)])
        #expect(spokenPunct.deliveredRuns == [.init(text: "?", kind: .added)])
        #expect(spokenPunct.teachCandidates.isEmpty)

        let longRewrite = DictationTextDiff.compute(
            original: "alpha beta gamma delta epsilon",
            delivered: "summary")
        #expect(longRewrite.teachCandidates.isEmpty)

        let longDelivered = DictationTextDiff.compute(
            original: "cubernetis",
            delivered: "one two three four five")
        #expect(longDelivered.teachCandidates.isEmpty)

        let multilineHunk = DictationTextDiff.compute(
            original: "check alpha\nbeta now",
            delivered: "check Gamma now")
        #expect(multilineHunk.teachCandidates.isEmpty)
    }

    @Test
    func teachCandidatesDeduplicateCaseInsensitivelyAndRespectCap() {
        let duplicate = DictationTextDiff.compute(
            original: "cubernetis and Cubernetis",
            delivered: "Kubernetes and Kubernetes")
        #expect(duplicate.teachCandidates == [.init(heard: "cubernetis", delivered: "Kubernetes")])

        let pairs = (1...8).map { ("heard\($0)", "Fixed\($0)") }
        let original = pairs.map(\.0).joined(separator: " keep ")
        let delivered = pairs.map(\.1).joined(separator: " keep ")
        let capped = DictationTextDiff.compute(original: original, delivered: delivered)
        #expect(capped.teachCandidates.count == DictationTextDiff.maximumTeachCandidates)
    }

    @Test
    func unicodeCanonicalEquivalenceAndNewlineBoundaryHandling() {
        let nfd = "caf\u{0065}\u{0301} cubernetis"
        let nfc = "caf\u{00E9} Kubernetes"
        let diff = DictationTextDiff.compute(original: nfd, delivered: nfc)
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

        let crlf = DictationTextDiff.compute(original: "um\r\nuh", delivered: "")
        #expect(crlf.originalRuns == [
            .init(text: "um", kind: .removed),
            .init(text: "\r\n", kind: .unchanged),
            .init(text: "uh", kind: .removed)
        ])
    }

    @Test
    func byteAndTokenGuardrailsHaveExactBoundaries() {
        let atByteLimit = String(repeating: "a", count: DictationTextDiff.maximumUTF8Bytes)
        let okBytes = DictationTextDiff.compute(original: atByteLimit, delivered: atByteLimit)
        #expect(!okBytes.isTruncatedFallback)
        #expect(okBytes.originalRuns == [.init(text: atByteLimit, kind: .unchanged)])

        let overByteLimit = String(repeating: "a", count: DictationTextDiff.maximumUTF8Bytes + 1)
        let fallbackBytes = DictationTextDiff.compute(original: overByteLimit, delivered: "short")
        #expect(fallbackBytes.isTruncatedFallback)
        #expect(fallbackBytes.originalRuns == [.init(text: overByteLimit, kind: .unchanged)])
        #expect(fallbackBytes.deliveredRuns == [.init(text: "short", kind: .unchanged)])
        #expect(fallbackBytes.teachCandidates.isEmpty)

        // 1024 words + 1023 spaces + 1 punctuation = 2048 tokens (exact limit).
        let atTokenLimit = (0..<1_024).map { "w\($0)" }.joined(separator: " ") + "."
        let okTokens = DictationTextDiff.compute(original: atTokenLimit, delivered: atTokenLimit)
        #expect(!okTokens.isTruncatedFallback)

        // Adding one more punctuation reaches 2049 tokens (over limit).
        let overTokenLimit = atTokenLimit + "!"
        let fallbackTokens = DictationTextDiff.compute(original: overTokenLimit, delivered: "short")
        #expect(fallbackTokens.isTruncatedFallback)
        #expect(fallbackTokens.originalRuns == [.init(text: overTokenLimit, kind: .unchanged)])
        #expect(fallbackTokens.deliveredRuns == [.init(text: "short", kind: .unchanged)])
        #expect(fallbackTokens.teachCandidates.isEmpty)
    }

    @Test
    func completelyDisjointInputsAtMaximumTokensPreserveRoundTrip() {
        // 1024 words + 1023 spaces = 2047 tokens, well under 24_000 bytes.
        let original = (0..<1_024).map { "a\($0)" }.joined(separator: " ")
        let delivered = (0..<1_024).map { "b\($0)" }.joined(separator: " ")
        let diff = DictationTextDiff.compute(original: original, delivered: delivered)
        #expect(!diff.isTruncatedFallback)
        #expect(diff.originalRuns == [.init(text: original, kind: .replaced)])
        #expect(diff.deliveredRuns == [.init(text: delivered, kind: .added)])
        #expect(diff.originalRuns.map(\.text).joined() == original)
        #expect(diff.deliveredRuns.map(\.text).joined() == delivered)
        #expect(diff.teachCandidates.isEmpty)
    }
}
