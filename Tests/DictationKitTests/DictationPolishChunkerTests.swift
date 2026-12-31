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
        let domainChunks = DictationPolishChunker.chunk(withBareDomain)
        #expect(domainChunks.count == 2)
        #expect(domainChunks[0].text == "Please visit example.com and talk to Sra. Lopez vs. Mr. Green today.")
        #expect(domainChunks[1].text == "Then confirm.")
    }

    @Test
    func ignoresNumberedListPrefixesAndPromotesListToProseSeparator() {
        let text = "1. First item to ship today for testing\nHere is prose following the list right after."
        let chunks = DictationPolishChunker.chunk(text)
        #expect(chunks.count == 2)
        #expect(chunks[0].text == "1. First item to ship today for testing")
        #expect(chunks[0].endsWithListItem)
        #expect(!chunks[1].startsWithListItem)

        let stitched = DictationPolishChunker.stitch(
            chunks, texts: chunks.map(\.text))
        #expect(stitched == "1. First item to ship today for testing\n\nHere is prose following the list right after.")
    }

    @Test
    func keepsShortSentencesBufferedUntilThresholdAndPreservesSeparators() {
        let text = "Hi. Ok. We shipped the new build today.\n\nNext paragraph starts cleanly here."
        let chunks = DictationPolishChunker.chunk(text)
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

    @Test
    func capitalizesSentenceStartAcrossChunkJoinsUnlessProtectedOrIdentifier() {
        let chunks = [
            DictationPolishChunker.Chunk(text: "We finished the first release yesterday.", separatorAfter: " ", endsSentence: true),
            DictationPolishChunker.Chunk(text: "next we should check metrics.", separatorAfter: " ", endsSentence: true),
            DictationPolishChunker.Chunk(text: "fooBar stays lowercase here.", separatorAfter: " ", endsSentence: true),
            DictationPolishChunker.Chunk(text: "https://example.com stays exact.", separatorAfter: "", endsSentence: true),
        ]
        let stitched = DictationPolishChunker.stitch(
            chunks, texts: chunks.map(\.text), protectedTerms: ["fooBar"])
        #expect(stitched == "We finished the first release yesterday. Next we should check metrics. fooBar stays lowercase here. https://example.com stays exact.")
    }

    @Test
    func contextTailReturnsLastSentenceCappedAtTwoHundredCharacters() {
        let multi = "First earlier sentence. Second final sentence stays here."
        #expect(DictationPolishChunker.contextTail(from: multi) == "Second final sentence stays here.")
        let long = String(repeating: "sentence word ", count: 30)
        let tail = DictationPolishChunker.contextTail(from: long)
        #expect(tail != nil)
        #expect((tail?.count ?? .max) <= DictationPolishChunker.maximumContextCharacters)
        #expect(DictationPolishChunker.contextTail(from: "   \n ") == nil)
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
