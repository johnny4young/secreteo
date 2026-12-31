import DictationKit
import Foundation
import Testing

/// `text` with one more sentence, since the last chunk waits for what comes after it.
private func followed(_ text: String) -> String { text + " Next." }

@Suite(.timeLimit(.minutes(1)))
struct DictationIncrementalPolishTests {
    private actor CallProbe {
        var calls: [(text: String, literals: [String], writesAmounts: Bool, mayStartList: Bool)] = []
        var active = 0
        var maxActive = 0
        var cancelledCount = 0
        var finishedCount: Int { calls.count - active }

        func enter(text: String, literals: [String]) {
            calls.append((text, literals, PolishDictation.writesAmounts, PolishDictation.mayStartList))
            active += 1
            maxActive = max(maxActive, active)
        }

        func exit(cancelled: Bool) {
            active -= 1
            if cancelled { cancelledCount += 1 }
        }
    }

    @Test @MainActor
    func dispatchesSequentiallyWithMaxOneConcurrencyAndReusesCacheAtFinish() async {
        let probe = CallProbe()
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40, wholeUpTo: 0)
        let policy = DictationPolishPolicyKey(mode: .polish, writesAmounts: false)
        runner.configure(polisher: { text, _, literals in
            await probe.enter(text: text, literals: literals)
            try? await Task.sleep(for: .milliseconds(30))
            await probe.exit(cancelled: Task.isCancelled)
            return .polished(text.uppercased())
        })

        let c1 = "First complete sentence with enough words to flush."
        let c2 = "Second complete sentence with enough words to flush."
        let c3 = "Third trailing fragment"
        runner.update(cleanText: followed("\(c1) \(c2) \(c3)"), literalPhrases: ["enough words"], policy: policy)

        _ = await waitUntil {
            let count = await probe.calls.count
            let active = await probe.active
            return count == 2 && active == 0
        }
        #expect(await probe.maxActive == 1)
        let recorded = await probe.calls
        #expect(recorded[0].literals == ["enough words"])
        #expect(recorded.allSatisfy { !$0.writesAmounts && !$0.mayStartList })

        let result = await runner.finish(
            cleanText: "\(c1) \(c2) \(c3)", literalPhrases: ["enough words"], policy: policy)
        #expect(result.chunkCount == 3)
        #expect(result.polishedChunkCount == 3)
        #expect(result.reusedChunkCount == 2)
        #expect(result.skips.isEmpty)
        #expect(result.text == "\(c1.uppercased()) \(c2.uppercased()) \(c3.uppercased())")
    }

    @Test @MainActor
    func prefixInvalidationCancelsInFlightAndDropsStaleCache() async {
        let probe = CallProbe()
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40, wholeUpTo: 0)
        let policy = DictationPolishPolicyKey(mode: .polish)
        runner.configure(polisher: { text, _, literals in
            await probe.enter(text: text, literals: literals)
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))
            }
            await probe.exit(cancelled: true)
            return .kept(.failed)
        })

        let original = "Original first sentence with enough words to flush."
        runner.update(cleanText: followed(original), literalPhrases: [], policy: policy)
        #expect(await waitUntil { await probe.calls.count == 1 })

        let revised = "Revised first sentence with enough words to flush."
        runner.update(cleanText: followed(revised), literalPhrases: [], policy: policy)
        #expect(await waitUntil { await probe.cancelledCount == 1 })
        runner.cancel()
    }

    @Test @MainActor
    func batchRevisionMissesOnlyRevisedChunkAndReusesUnchangedChunks() async {
        let probe = CallProbe()
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40, wholeUpTo: 0)
        let policy = DictationPolishPolicyKey(mode: .polish)
        runner.configure(polisher: { text, _, literals in
            await probe.enter(text: text, literals: literals)
            await probe.exit(cancelled: false)
            return .polished(text)
        })

        let c1 = "First complete sentence with enough words to flush."
        let c2 = "Second complete sentence with enough words to flush."
        runner.update(cleanText: followed("\(c1) \(c2)"), literalPhrases: [], policy: policy)
        #expect(await waitUntil { await probe.calls.count == 2 })

        let revised1 = "Updated first sentence with enough words to flush."
        let result = await runner.finish(
            cleanText: "\(revised1) \(c2)", literalPhrases: [], policy: policy)
        #expect(result.chunkCount == 2)
        #expect(result.reusedChunkCount == 1)
        #expect(await probe.calls.count == 3)
        #expect(await probe.calls.last?.text == revised1)
    }

    @Test @MainActor
    func deadlineFallbackKeepsEarlierPolishedChunks() async {
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40, wholeUpTo: 0)
        let policy = DictationPolishPolicyKey(mode: .polish)
        let c1 = "First complete sentence with enough words to flush."
        let c2 = "Second slow sentence with enough words to timeout."
        runner.configure(
            polisher: { text, _, _ in
                if text == c2 {
                    try? await Task.sleep(for: .seconds(5))
                }
                return .polished(text.uppercased())
            },
            perChunkTimeout: .milliseconds(80))

        runner.update(cleanText: followed(c1), literalPhrases: [], policy: policy)
        let start = ContinuousClock.now
        let result = await runner.finish(
            cleanText: "\(c1) \(c2)",
            literalPhrases: [],
            policy: policy,
            releaseDeadline: .milliseconds(150))
        #expect(start.duration(to: .now) < .seconds(3))
        #expect(result.polishedChunkCount == 1)
        #expect(result.skips == [.timedOut])
        #expect(result.text == "\(c1.uppercased()) \(c2)")
    }

    @Test @MainActor
    func textNotYetPolishedAtReleaseGoesOutInOneRequest() async {
        let probe = CallProbe()
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40, wholeUpTo: 0)
        let policy = DictationPolishPolicyKey(mode: .polish)
        runner.configure(polisher: { text, _, literals in
            await probe.enter(text: text, literals: literals)
            await probe.exit(cancelled: false)
            return .polished(text)
        })
        let ready = "First complete sentence with enough words to flush."
        runner.update(cleanText: followed(ready), literalPhrases: [], policy: policy)
        #expect(await waitUntil { await probe.calls.count == 1 })

        let rest = "Second complete sentence with enough words to flush.\n\n"
            + "Third complete sentence with enough words to flush."
        let result = await runner.finish(cleanText: "\(ready) \(rest)", literalPhrases: [], policy: policy)
        #expect(await probe.calls.map(\.text) == [ready, rest])
        #expect(result.text == "\(ready) \(rest)")
        #expect(result.reusedChunkCount == 1)
    }

    @Test @MainActor
    func shortTextWaitsForReleaseAndGoesOutWhole() async {
        let probe = CallProbe()
        let runner = DictationIncrementalPolish()
        let policy = DictationPolishPolicyKey(mode: .polish)
        runner.configure(polisher: { text, _, literals in
            await probe.enter(text: text, literals: literals)
            await probe.exit(cancelled: false)
            return .polished(text)
        })
        let text = "The meeting is on Monday with the whole team. No, I mean Tuesday with the whole team."
        runner.update(cleanText: followed(text), literalPhrases: [], policy: policy)
        let result = await runner.finish(cleanText: text, literalPhrases: [], policy: policy)
        #expect(await probe.calls.map(\.text) == [text])
        #expect(result.reusedChunkCount == 0)
    }

    @Test(arguments: [true, false]) @MainActor
    func aTailTooShortToPolishNeverCostsAReadyRewrite(_ isReady: Bool) async {
        let probe = CallProbe()
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40, wholeUpTo: 0)
        let policy = DictationPolishPolicyKey(mode: .polish)
        let polish = PolishDictation(polisher: ClosingPolisher())
        runner.configure(polisher: { text, _, literals in
            await probe.enter(text: text, literals: literals)
            await probe.exit(cancelled: false)
            return await polish(text)
        })
        let first = "We should send the final report to the client today."
        if isReady {
            runner.update(cleanText: followed(first), literalPhrases: [], policy: policy)
            #expect(await waitUntil { await probe.finishedCount == 1 })
        }
        let result = await runner.finish(cleanText: "\(first) Ok thanks.", literalPhrases: [], policy: policy)
        let closed = first.dropLast() + "!"
        #expect(result.text == (isReady ? "\(closed) Ok thanks." : "\(first) Ok thanks!"))
        #expect(result.reusedChunkCount == (isReady ? 1 : 0))
        #expect(await probe.calls.first?.text == (isReady ? first : "\(first) Ok thanks."))
    }

    private struct ClosingPolisher: DictationTextPolishing {
        func polish(_ text: String, recipe: String?, vocabulary: [String]) async throws -> String {
            text.dropLast() + "!"
        }
    }

    /// `ready` paragraphs of 500 characters are polished before Stop.
    @Test(arguments: [(3, 0, [1_504]), (3, 1, [500, 1_504]), (3, 2, [500, 500, 500]), (4, 0, [500, 500, 500, 500])])
    @MainActor
    func textMainPolishedWholeGoesOutWholeUnlessHalfIsReady(
        _ paragraphs: Int, _ ready: Int, _ requests: [Int]
    ) async {
        let probe = CallProbe()
        let runner = DictationIncrementalPolish(streamsFrom: 0)
        let policy = DictationPolishPolicyKey(mode: .polish)
        runner.configure(polisher: { text, _, literals in
            await probe.enter(text: text, literals: literals)
            await probe.exit(cancelled: false)
            return .polished(text)
        })
        let texts = (0..<paragraphs).map { String(repeating: "word\($0) ", count: 83) + "\($0)." }
        #expect(texts.allSatisfy { $0.count == 500 })
        if ready > 0 {
            let live = texts.prefix(ready).joined(separator: "\n\n")
            runner.update(cleanText: followed(live), literalPhrases: [], policy: policy)
            #expect(await waitUntil { await probe.finishedCount == ready })
        }
        let text = texts.joined(separator: "\n\n")
        let result = await runner.finish(cleanText: text, literalPhrases: [], policy: policy)
        #expect(await probe.calls.map(\.text.count) == requests)
        #expect(result.text == text)
        #expect(result.skips.isEmpty)
    }

    @Test(arguments: [DictationPolishSkip.timedOut, .failed, .unavailable("cold")]) @MainActor
    func aChunkThatFailedWhileListeningIsTriedAgainAtRelease(_ skip: DictationPolishSkip) async {
        let probe = CallProbe()
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40, wholeUpTo: 0)
        let policy = DictationPolishPolicyKey(mode: .polish)
        runner.configure(polisher: { text, _, literals in
            await probe.enter(text: text, literals: literals)
            await probe.exit(cancelled: false)
            return await probe.calls.count == 1 ? .kept(skip) : .polished(text.uppercased())
        })
        let text = "First complete sentence with enough words to flush."
        runner.update(cleanText: followed(text), literalPhrases: [], policy: policy)
        #expect(await waitUntil { await probe.calls.count == 1 })
        let result = await runner.finish(cleanText: text, literalPhrases: [], policy: policy)
        #expect(result.text == text.uppercased())
        #expect(result.reusedChunkCount == 0)
    }

    @Test @MainActor
    func releaseWaitsForALaterChunkAlreadyRunning() async {
        let probe = CallProbe()
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40, failurePause: .zero, wholeUpTo: 0)
        let policy = DictationPolishPolicyKey(mode: .polish)
        let first = "First complete sentence with enough words to flush."
        let second = "Second complete sentence with enough words to flush."
        runner.configure(polisher: { text, _, literals in
            await probe.enter(text: text, literals: literals)
            if text == second { try? await Task.sleep(for: .milliseconds(200)) }
            await probe.exit(cancelled: Task.isCancelled)
            return await probe.calls.count == 1 ? .kept(.failed) : .polished(text)
        })
        runner.update(cleanText: followed("\(first) \(second)"), literalPhrases: [], policy: policy)
        #expect(await waitUntil { await probe.calls.count == 2 })
        let result = await runner.finish(cleanText: "\(first) \(second)", literalPhrases: [], policy: policy)
        #expect(await probe.calls.map(\.text) == [first, second, first])
        #expect(await probe.cancelledCount == 0)
        #expect(result.polishedChunkCount == 2)
    }

    @Test @MainActor
    func aNewSessionEndsAReleaseStillWaitingForTheRunningChunk() async {
        let old = CallProbe()
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40, wholeUpTo: 0)
        let policy = DictationPolishPolicyKey(mode: .polish)
        runner.configure(polisher: { text, _, literals in
            await old.enter(text: text, literals: literals)
            if await old.calls.count == 1 { try? await Task.sleep(for: .seconds(30)) }
            await old.exit(cancelled: Task.isCancelled)
            return .polished(text.uppercased())
        })
        let text = "First slow sentence with enough words to flush."
        runner.update(cleanText: followed(text), literalPhrases: [], policy: policy)
        #expect(await waitUntil { await old.calls.count == 1 })
        let release = Task { @MainActor in
            await runner.finish(cleanText: text, literalPhrases: [], policy: policy)
        }
        try? await Task.sleep(for: .milliseconds(50))
        runner.configure(polisher: { text, _, _ in .polished(text) })
        #expect(await release.value.text == text)
        #expect(await old.calls.count == 1)
        runner.cancel()
    }

    @Test @MainActor
    func afterStopOnlyTheRunningChunkGoesOn() async {
        let probe = CallProbe()
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40, wholeUpTo: 0)
        let policy = DictationPolishPolicyKey(mode: .polish)
        runner.configure(polisher: { text, _, literals in
            await probe.enter(text: text, literals: literals)
            try? await Task.sleep(for: .milliseconds(50))
            await probe.exit(cancelled: Task.isCancelled)
            return .polished(text)
        })
        let first = "First complete sentence with enough words to flush."
        let second = "Second complete sentence with enough words to flush."
        runner.update(cleanText: followed("\(first) \(second)"), literalPhrases: [], policy: policy)
        #expect(await waitUntil { await probe.calls.count == 1 })
        runner.stopDispatching()
        runner.update(cleanText: followed("\(first) \(second)"), literalPhrases: [], policy: policy)
        runner.schedule(policy: policy) { (followed("\(first) \(second)"), []) }
        try? await Task.sleep(for: .milliseconds(200))
        #expect(await probe.calls.map(\.text) == [first])
        let result = await runner.finish(cleanText: "\(first) \(second)", literalPhrases: [], policy: policy)
        #expect(await probe.calls.map(\.text) == [first, second])
        #expect(result.reusedChunkCount == 1)
        #expect(await probe.cancelledCount == 0)
    }

    @Test(arguments: [true, false]) @MainActor
    func aCorrectionInTheNextSentenceIsPolishedWithWhatItCorrects(_ streams: Bool) async {
        let probe = CallProbe()
        let runner = DictationIncrementalPolish()
        let policy = DictationPolishPolicyKey(mode: .polish)
        runner.configure(polisher: { text, _, literals in
            await probe.enter(text: text, literals: literals)
            await probe.exit(cancelled: false)
            return .polished(text)
        })
        let lead = String(repeating: "We keep going over the plan for the week with the team. ", count: 39)
        let review = "The client review is on Monday at 3."
        let correction = "I mean, Tuesday at 4 in the main office."
        // Counting only characters, a chunk would end right after the review.
        let text = "\(lead)\(review) \(correction) Then we send the notes to everyone."
        if streams {
            var heard = ""
            for sentence in text.split(separator: ". ").map({ "\($0)." }) {
                heard += (heard.isEmpty ? "" : " ") + sentence
                runner.update(cleanText: heard, literalPhrases: [], policy: policy)
            }
            #expect(await waitUntil { await probe.finishedCount > 0 })
        }
        _ = await runner.finish(cleanText: text, literalPhrases: [], policy: policy)
        #expect(await probe.calls.contains { $0.text.contains("\(review) \(correction)") })
        #expect(await !probe.calls.contains { $0.text.contains(review) && !$0.text.contains(correction) })
    }

    @Test @MainActor
    func theLastChunkWaitsForTheNextSentence() async {
        let probe = CallProbe()
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40, wholeUpTo: 0)
        let policy = DictationPolishPolicyKey(mode: .polish)
        runner.configure(polisher: { text, _, literals in
            await probe.enter(text: text, literals: literals)
            await probe.exit(cancelled: false)
            return .polished(text)
        })
        let review = "The client review is on Monday at 3 in the afternoon."
        runner.update(cleanText: review, literalPhrases: [], policy: policy)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await probe.calls.isEmpty)
        let corrected = "\(review) I mean, Tuesday at 4 in the main office."
        runner.update(cleanText: followed(corrected), literalPhrases: [], policy: policy)
        #expect(await waitUntil { await probe.finishedCount == 1 })
        #expect(await probe.calls.map(\.text) == [corrected])
        runner.cancel()
    }

    @Test @MainActor
    func aRunningChunkGivesWayAndGoesOutAgainAtRelease() async {
        let probe = CallProbe()
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40, wholeUpTo: 0)
        let policy = DictationPolishPolicyKey(mode: .polish)
        runner.configure(polisher: { text, _, literals in
            await probe.enter(text: text, literals: literals)
            if await probe.calls.count == 1 { try? await Task.sleep(for: .seconds(30)) }
            await probe.exit(cancelled: Task.isCancelled)
            return .polished(text.uppercased())
        })
        let text = "First complete sentence with enough words to flush."
        runner.update(cleanText: followed(text), literalPhrases: [], policy: policy)
        #expect(await waitUntil { await probe.calls.count == 1 })
        runner.stopDispatching()
        runner.cancelRunning()
        #expect(await waitUntil { await probe.cancelledCount == 1 })
        let result = await runner.finish(cleanText: text, literalPhrases: [], policy: policy)
        #expect(result.text == text.uppercased())
    }

    @Test @MainActor
    func aFailurePausesBackgroundWork() async {
        let probe = CallProbe()
        let runner = DictationIncrementalPolish(
            streamsFrom: 0, minCharacters: 40, failurePause: .milliseconds(300), wholeUpTo: 0)
        let policy = DictationPolishPolicyKey(mode: .polish)
        runner.configure(polisher: { text, _, literals in
            await probe.enter(text: text, literals: literals)
            await probe.exit(cancelled: false)
            return await probe.calls.count == 1 ? .kept(.failed) : .polished(text)
        })
        let first = "First complete sentence with enough words to flush."
        let text = "\(first) Second complete sentence with enough words to flush."
        runner.update(cleanText: followed(text), literalPhrases: [], policy: policy)
        #expect(await waitUntil { await probe.calls.count == 1 })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await probe.calls.count == 1)
        try? await Task.sleep(for: .milliseconds(400))
        runner.update(cleanText: followed(text), literalPhrases: [], policy: policy)
        #expect(await waitUntil { await probe.calls.count == 2 })
        #expect(await probe.calls.last?.text != first)
        runner.cancel()
    }

    @Test @MainActor
    func aReplacementOfSeveralSentencesIsCheckedWhole() async {
        let signature = "We always reply within two business days to everyone. Please contact support for anything urgent."
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40, wholeUpTo: 0)
        let policy = DictationPolishPolicyKey(
            mode: .polish, replacements: [DictationReplacement(trigger: "firma", replacement: signature)])
        let polisher = RewordingPolisher()
        runner.configure(polisher: { text, policy, literals in
            await PolishDictation(polisher: polisher)(
                text, protectedTerms: policy.replacements.map(\.replacement), literalPhrases: literals)
        })
        let text = "The first part of this text is long enough. \(signature) The last part is also long enough."
        runner.update(cleanText: followed(text), literalPhrases: [], policy: policy)
        try? await Task.sleep(for: .milliseconds(200))
        let result = await runner.finish(cleanText: text, literalPhrases: [], policy: policy)
        #expect(result.text.contains(signature))
    }

    private struct RewordingPolisher: DictationTextPolishing {
        func polish(_ text: String, recipe: String?, vocabulary: [String]) async throws -> String {
            text.replacingOccurrences(of: "within two", with: "in two")
        }
    }

    @Test @MainActor
    func aDeadlineAlreadyPastStillCancelsTheRunningChunk() async {
        let probe = CallProbe()
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40, wholeUpTo: 0)
        let policy = DictationPolishPolicyKey(mode: .polish)
        runner.configure(polisher: { text, _, literals in
            await probe.enter(text: text, literals: literals)
            try? await Task.sleep(for: .seconds(30))
            await probe.exit(cancelled: Task.isCancelled)
            return .polished(text)
        })
        let text = "First slow sentence with enough words to flush."
        runner.update(cleanText: followed(text), literalPhrases: [], policy: policy)
        #expect(await waitUntil { await probe.calls.count == 1 })
        let result = await runner.finish(
            cleanText: text, literalPhrases: [], policy: policy, releaseDeadline: .zero)
        #expect(result.skips == [.timedOut])
        #expect(await waitUntil { await probe.cancelledCount == 1 })
    }

    @Test @MainActor
    func textIsCleanedOffTheMainActorAndOnlyTheLatestIsUsed() async {
        let probe = CallProbe()
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40, wholeUpTo: 0)
        let policy = DictationPolishPolicyKey(mode: .polish)
        runner.configure(polisher: { text, _, literals in
            await probe.enter(text: text, literals: literals)
            await probe.exit(cancelled: false)
            return .polished(text)
        })
        let texts = ["First", "Second", "Third"].map { "\($0) complete sentence with enough words to flush." }
        for text in texts {
            runner.schedule(policy: policy) {
                (Thread.isMainThread ? "Cleaned on the main actor instead of off it." : followed(text), [])
            }
        }
        #expect(await waitUntil { await probe.calls.last?.text == texts[2] })
        #expect(await !probe.calls.contains { $0.text == texts[1] })
        runner.cancel()
    }

    @Test
    func diagnosticTagsNeverLeakUnavailableReasonStrings() {
        #expect(DictationPolishSkip.tooShort.diagnosticTag == "tooShort")
        #expect(DictationPolishSkip.tooLong.diagnosticTag == "tooLong")
        #expect(DictationPolishSkip.timedOut.diagnosticTag == "timedOut")
        #expect(DictationPolishSkip.failed.diagnosticTag == "failed")
        #expect(DictationPolishSkip.unavailable("Private model detail").diagnosticTag == "unavailable")
        #expect(DictationPolishSkip.changedMeaning(.negation).diagnosticTag == "changedMeaning.negation")
    }

    @Test @MainActor
    func aRevisedChunkLeavesTheRewriteOfTheNextOne() async {
        let probe = CallProbe()
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40, wholeUpTo: 0)
        let policy = DictationPolishPolicyKey(mode: .polish)
        runner.configure(polisher: { text, _, literals in
            await probe.enter(text: text, literals: literals)
            await probe.exit(cancelled: false)
            return .polished(text)
        })
        let first = "First complete sentence with enough words to flush."
        let second = "Second complete sentence with enough words to flush."
        runner.update(cleanText: followed("\(first) \(second)"), literalPhrases: [], policy: policy)
        #expect(await waitUntil { await probe.finishedCount == 2 })
        let revised = "Revised first sentence with enough words to flush."
        runner.update(cleanText: followed("\(revised) \(second)"), literalPhrases: [], policy: policy)
        #expect(await waitUntil { await probe.calls.count == 3 })
        let result = await runner.finish(cleanText: "\(revised) \(second)", literalPhrases: [], policy: policy)
        #expect(await probe.calls.map(\.text) == [first, second, revised])
        #expect(result.polishedChunkCount == 2)
        runner.cancel()
        #expect(runner.isIdle)
    }

    @Test @MainActor
    func timedOutInFlightChunkDoesNotCountAsReused() async {
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40, wholeUpTo: 0)
        let policy = DictationPolishPolicyKey(mode: .polish)
        let c1 = "First slow sentence with enough words to timeout."
        runner.configure(
            polisher: { text, _, _ in
                try? await Task.sleep(for: .seconds(5))
                return .polished(text)
            },
            perChunkTimeout: .seconds(5))

        runner.update(cleanText: followed(c1), literalPhrases: [], policy: policy)
        let start = ContinuousClock.now
        let result = await runner.finish(
            cleanText: c1, literalPhrases: [], policy: policy, releaseDeadline: .milliseconds(80))
        #expect(start.duration(to: .now) < .seconds(3))
        #expect(result.reusedChunkCount == 0)
        #expect(result.skips == [.timedOut])
    }

    @Test @MainActor
    func cancelledFinishDoesNotReadOrCancelSupersededSession() async {
        let probe = CallProbe()
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40, wholeUpTo: 0)
        let policy = DictationPolishPolicyKey(mode: .polish)
        runner.configure(polisher: { text, _, literals in
            await probe.enter(text: text, literals: literals)
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))
            }
            await probe.exit(cancelled: true)
            return .kept(.failed)
        })

        let staleText = "Stale first sentence with enough words to flush."
        let finishTask = Task { @MainActor in
            await runner.finish(cleanText: staleText, literalPhrases: [], policy: policy)
        }
        #expect(await waitUntil { await probe.calls.count == 1 })

        // Supersede the runner with a new session before the cancelled finish unwinds.
        let newText = "New session sentence with enough words to flush."
        runner.configure(polisher: { text, _, literals in
            await probe.enter(text: text, literals: literals)
            try? await Task.sleep(for: .seconds(5))
            await probe.exit(cancelled: Task.isCancelled)
            return .polished(text)
        })
        runner.update(cleanText: followed(newText), literalPhrases: [], policy: policy)
        finishTask.cancel()
        _ = await finishTask.value

        #expect(await waitUntil { await probe.calls.count == 2 })
        #expect(await probe.cancelledCount == 1)
        runner.cancel()
    }

    private func waitUntil(_ condition: @escaping @Sendable () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return await condition()
    }
}
