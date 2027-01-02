import DictationKit
import Testing

struct DictationPolishChunkerTests {
    @Test
    func preservesAbbreviationsDecimalsURLsDomainsAndVersions() {
        let text = "Dr. Smith checked v1.7.0 at https://example.com and Node.js with e.g. 3.5 ms latency."
        let chunks = DictationPolishChunker.chunk(text)
        #expect(chunks.count == 1)
        #expect(chunks[0].text == text)

        let withBareDomain = "Please visit example.com and talk to Sra. Lopez vs. Mr. Green today. Then confirm."
        let domainChunks = DictationPolishChunker.chunk(withBareDomain, minCharacters: 40)
        #expect(domainChunks.count == 2)
        #expect(domainChunks[0].text == "Please visit example.com and talk to Sra. Lopez vs. Mr. Green today.")
        #expect(domainChunks[1].text == "Then confirm.")
    }

    @Test
    func keepsShortSentencesBufferedUntilThresholdAndPreservesSeparators() {
        let text = "Hi. Ok. We shipped the new build today.\n\nNext paragraph starts cleanly here."
        let chunks = DictationPolishChunker.chunk(text, minCharacters: 30)
        #expect(chunks.count == 2)
        #expect(chunks[0].text == "Hi. Ok. We shipped the new build today.")
        #expect(chunks[0].separatorAfter == "\n\n")
        #expect(chunks[1].text == "Next paragraph starts cleanly here.")
        #expect(DictationPolishChunker.stitch(chunks, texts: chunks.map(\.text)) == text)
    }

    @Test
    func splitsRunOnTextAboveMaximumAtClauseOrWhitespaceBoundary() {
        let clause = String(repeating: "alpha beta gamma delta epsilon, ", count: 80)
        let chunks = DictationPolishChunker.chunk(clause)
        #expect(chunks.count >= 2)
        for chunk in chunks {
            #expect(chunk.text.count <= DictationPolishChunker.defaultMaximumCharacters)
        }
        let noPunctuation = String(repeating: "word ", count: 450)
        let wordChunks = DictationPolishChunker.chunk(noPunctuation)
        #expect(wordChunks.count >= 2)
        for chunk in wordChunks {
            #expect(chunk.text.count <= DictationPolishChunker.defaultMaximumCharacters)
        }
    }

    @Test(arguments: [
        "We will all meet at the office at 5 p.m. tomorrow in the office. Then we leave.",
        "Nos vemos en la oficina del centro a las 5 p. m. en punto. Luego salimos.",
        "We read the whole report about the U.S. government last night. It was long.",
        "She works for the company called Acme Inc. in the big city of St. Louis now.",
        "I was thinking about the plan for today\u{2026} maybe we should wait.",
        "She turned around and asked me \"are you ready to go?\" and then left.",
        "We talked about phones for most of the day. iPhone sales went up again this year.",
        "1. First we need to buy milk and bread today. Then we go home.\n2. Call the bank.",
        "1. First item to ship today for testing\nHere is prose following the list right after.",
        "Thanks for the help with this release.  \n\n\n  Best regards,\n    Ana Ruiz\n\tSupport.\n \n Call me later.",
    ])
    func unchangedChunksStitchBackToTheSameText(_ text: String) {
        let chunks = DictationPolishChunker.chunk(text, minCharacters: 10)
        #expect(DictationPolishChunker.stitch(chunks, texts: chunks.map(\.text)) == text)
        #expect(chunks.dropFirst().allSatisfy { $0.text.first?.isLowercase == false })
    }

    @Test(arguments: [
        String(repeating: "we paid $1,500 and 10,000 more ", count: 70) + "today.",
        String(repeating: "\u{4ECA}\u{65E5}\u{306F}\u{3002}", count: 500),
    ])
    func longSentencesAreCutOnlyWhereTheTextHasAGap(_ text: String) {
        let chunks = DictationPolishChunker.chunk(text)
        #expect(chunks.count >= 2)
        #expect(chunks.allSatisfy { $0.text.last != "," })
        #expect(DictationPolishChunker.stitch(chunks, texts: chunks.map(\.text)) == text)
    }

    @Test
    func aCutKeepsBothHalvesInOneSentence() {
        let text = "Well, " + String(repeating: "we keep talking about it and then we go on ", count: 50) + "today."
        let chunks = DictationPolishChunker.chunk(text)
        #expect(chunks.count == 2)
        #expect(chunks.allSatisfy { $0.text.count >= DictationPolishChunker.defaultMaximumCharacters / 5 })
        // Each half comes back closed and capitalized, as a model writes a whole text.
        let rewritten = chunks.map { $0.text.prefix(1).uppercased() + $0.text.dropFirst() + ($0.endsSentence ? "" : ".") }
        #expect(DictationPolishChunker.stitch(chunks, texts: rewritten) == text)
    }

    @Test(arguments: ["We told the team.", "We told the team,.", "We told the team,"])
    func aCutKeepsItsCommaAndANameItsCapital(_ first: String) {
        let chunks = [
            DictationPolishChunker.Chunk(text: "we told the team,", separatorAfter: " ", endsSentence: false),
            DictationPolishChunker.Chunk(text: "um Ana and I left.", separatorAfter: "", endsSentence: true)
        ]
        #expect(DictationPolishChunker.stitch(chunks, texts: [first, "Ana and I left."])
            == "We told the team, Ana and I left.")
    }

    @Test(arguments: [
        "Reply within two business days. Contact support for help. Thank you",
        "Best regards,\n\nAna Ruiz",
        "one, two, three, four"
    ])
    func aPhraseOfTheUserStaysInOneChunk(_ phrase: String) {
        let before = String(repeating: "We are still going over the plan for the week. ", count: 12)
        let runOn = String(repeating: "and we go on ", count: 134)
        for lead in [before, runOn] {
            let text = lead + phrase + " " + before.trimmingCharacters(in: .whitespaces)
            let chunks = DictationPolishChunker.chunk(text, minCharacters: 10, keepingWhole: [phrase])
            #expect(chunks.count > 1)
            #expect(chunks.contains { $0.text.contains(phrase) })
            #expect(DictationPolishChunker.stitch(chunks, texts: chunks.map(\.text)) == text)
        }
    }

    @Test(arguments: [
        ("Next we check metrics.", "next we check metrics.", "Next we check metrics."),
        ("Iphone sales went up.", "iPhone sales went up.", "iPhone sales went up."),
        ("Um npm is slow today.", "npm is slow today.", "npm is slow today."),
        ("next we check metrics.", "next we check metrics.", "next we check metrics."),
    ])
    func aLaterChunkKeepsItsOwnCapitalAndTheRewritesOtherCasing(
        _ original: String, _ rewrite: String, _ expected: String
    ) {
        let chunks = [
            DictationPolishChunker.Chunk(text: "We are done.", separatorAfter: " ", endsSentence: true),
            DictationPolishChunker.Chunk(text: original, separatorAfter: "", endsSentence: true)
        ]
        let stitched = DictationPolishChunker.stitch(chunks, texts: ["We are done.", rewrite])
        #expect(stitched == "We are done. \(expected)")
    }

    @Test(arguments: [" ", ". "])
    func aPhraseAcrossTheLimitMovesTheCutBeforeIt(_ gap: String) {
        let phrase = "call the support line\(gap)Ask for Ana Ruiz"
        for offset in [1_790, 1_795, 1_799] {
            let lead = String(repeating: "and we go on ", count: 150).prefix(offset - 10) + "then "
            let text = lead + phrase + " " + String(repeating: "so we keep at it ", count: 90) + "today."
            let chunks = DictationPolishChunker.chunk(text, keepingWhole: [phrase])
            #expect(chunks.allSatisfy { $0.text.count <= DictationPolishChunker.defaultMaximumCharacters })
            #expect(chunks.contains { $0.text.contains(phrase) })
            #expect(DictationPolishChunker.stitch(chunks, texts: chunks.map(\.text)) == text)
        }
    }

    @Test(arguments: [
        "I mean, Tuesday.", "Sorry, Tuesday.", "No, Tuesday.", "Oh no, Tuesday.", "No wait, Tuesday.", "Wait, Tuesday.",
        "Well, actually Tuesday.", "Make that Tuesday.", "Scratch that. On Tuesday.",
        "Digo, el martes.", "Perd\u{F3}n, el martes.", "No, el martes.", "No, perd\u{F3}n, el martes.", "Mejor el martes.",
        "Ay, espera, el martes.", "O sea, el martes.", "Mejor dicho, el martes.", "Quise decir el martes."
    ])
    func aCorrectionStaysWithTheSentenceBeforeIt(_ correction: String) {
        let review = "The review with the client is on Monday."
        let chunks = DictationPolishChunker.chunk("\(review) \(correction) We are ready for it.", minCharacters: 20)
        #expect(chunks.first?.text.hasPrefix("\(review) \(correction.prefix(12))") == true)
    }

    @Test(arguments: ["No one is late today.", "No quiero ir hoy.", "I know what you mean.", "We leave at noon today."])
    func ordinaryProseStillStartsAChunk(_ sentence: String) {
        let chunks = DictationPolishChunker.chunk("The review with the client is on Monday. \(sentence)", minCharacters: 20)
        #expect(chunks.count == 2)
    }

    @Test
    func aLongListIsCutBetweenItsItems() {
        let text = (1...60).map { "- Item \($0), with its owner and the day we agreed on" }.joined(separator: "\n")
        let chunks = DictationPolishChunker.chunk(text)
        #expect(chunks.count >= 2)
        #expect(chunks.allSatisfy { $0.text.hasPrefix("- ") })
        #expect(DictationPolishChunker.stitch(chunks, texts: chunks.map(\.text)) == text)
    }

    @Test
    func handlesMultiParagraphInputOverTwoThousandCharacters() {
        let paragraph = String(repeating: "The deployment succeeded cleanly across all regions. ", count: 12)
        let input = [paragraph, paragraph, paragraph, paragraph].joined(separator: "\n\n")
        #expect(input.count > 2_000)
        let chunks = DictationPolishChunker.chunk(input)
        #expect(chunks.count >= 3)
        #expect(chunks.allSatisfy { $0.text.count <= DictationPolishChunker.defaultMaximumCharacters })
        let stitched = DictationPolishChunker.stitch(chunks, texts: chunks.map(\.text))
        #expect(stitched.contains("\n\n"))
    }

    @Test
    func scalesLinearlyOnNewlineHeavyAndRepeatedListMarkerInputs() {
        let newlineHeavy = String(repeating: "a\n", count: 4_000)
        let newlineElapsed = ContinuousClock.now.duration(to: {
            _ = DictationPolishChunker.chunk(newlineHeavy)
            return ContinuousClock.now
        }())
        #expect(newlineElapsed < .milliseconds(500))

        let repeatedMarkers = String(repeating: "1. ", count: 2_000)
        let markerElapsed = ContinuousClock.now.duration(to: {
            _ = DictationPolishChunker.chunk(repeatedMarkers)
            return ContinuousClock.now
        }())
        #expect(markerElapsed < .milliseconds(500))
    }
}
