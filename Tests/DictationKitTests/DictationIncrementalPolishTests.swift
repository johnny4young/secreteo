import DictationKit
import Foundation
import Testing

@Suite(.timeLimit(.minutes(1)))
struct DictationIncrementalPolishTests {
    private actor CallProbe {
        var calls: [(text: String, context: String?, literals: [String], writesAmounts: Bool)] = []
        var active = 0
        var maxActive = 0
        var cancelledCount = 0

        func enter(text: String, options: DictationPolishOptions) {
            calls.append((text, options.previousContext, options.literalPhrases, PolishDictation.writesAmounts))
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
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40)
        let policy = DictationPolishPolicyKey(mode: .polish, writesAmounts: false)
        runner.configure(polisher: { text, options in
            await probe.enter(text: text, options: options)
            try? await Task.sleep(for: .milliseconds(30))
            await probe.exit(cancelled: Task.isCancelled)
            return .polished(text.uppercased())
        })

        let c1 = "First complete sentence with enough words to flush."
        let c2 = "Second complete sentence with enough words to flush."
        let c3 = "Third trailing fragment"
        runner.update(cleanText: "\(c1) \(c2) \(c3)", literalPhrases: ["enough words"], policy: policy)

        _ = await waitUntil {
            let count = await probe.calls.count
            let active = await probe.active
            return count == 2 && active == 0
        }
        #expect(await probe.maxActive == 1)
        let recorded = await probe.calls
        #expect(recorded[0].literals == ["enough words"])
        #expect(recorded[0].writesAmounts == false)
        #expect(recorded[1].context == c1.uppercased())
        #expect(recorded[1].writesAmounts == false)

        let result = await runner.finish(
            cleanText: "\(c1) \(c2) \(c3)", literalPhrases: ["enough words"], policy: policy)
        #expect(result.chunkCount == 3)
        #expect(result.polishedChunkCount == 3)
        #expect(result.reusedChunkCount == 2)
        #expect(result.fallbackReasons.isEmpty)
        #expect(result.text == "\(c1.uppercased()) \(c2.uppercased()) \(c3.uppercased())")
    }

    @Test @MainActor
    func prefixInvalidationCancelsInFlightAndDropsStaleCache() async {
        let probe = CallProbe()
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40)
        let policy = DictationPolishPolicyKey(mode: .polish)
        runner.configure(polisher: { text, options in
            await probe.enter(text: text, options: options)
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))
            }
            await probe.exit(cancelled: true)
            return .kept(.failed)
        })

        let original = "Original first sentence with enough words to flush."
        runner.update(cleanText: original, literalPhrases: [], policy: policy)
        #expect(await waitUntil { await probe.calls.count == 1 })

        let revised = "Revised first sentence with enough words to flush."
        runner.update(cleanText: revised, literalPhrases: [], policy: policy)
        #expect(await waitUntil { await probe.cancelledCount == 1 })
        runner.cancel()
    }

    @Test @MainActor
    func batchRevisionMissesOnlyRevisedChunkAndReusesUnchangedChunks() async {
        let probe = CallProbe()
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40)
        let policy = DictationPolishPolicyKey(mode: .polish)
        runner.configure(polisher: { text, options in
            await probe.enter(text: text, options: options)
            await probe.exit(cancelled: false)
            return .polished(text)
        })

        let c1 = "First complete sentence with enough words to flush."
        let c2 = "Second complete sentence with enough words to flush."
        runner.update(cleanText: "\(c1) \(c2)", literalPhrases: [], policy: policy)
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
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40)
        let policy = DictationPolishPolicyKey(mode: .polish)
        let c1 = "First complete sentence with enough words to flush."
        let c2 = "Second slow sentence with enough words to timeout."
        runner.configure(
            polisher: { text, _ in
                if text == c2 {
                    try? await Task.sleep(for: .seconds(5))
                }
                return .polished(text.uppercased())
            },
            perChunkTimeout: .milliseconds(80))

        runner.update(cleanText: c1, literalPhrases: [], policy: policy)
        let start = ContinuousClock.now
        let result = await runner.finish(
            cleanText: "\(c1) \(c2)",
            literalPhrases: [],
            policy: policy,
            releaseDeadline: .milliseconds(150))
        #expect(start.duration(to: .now) < .seconds(3))
        #expect(result.polishedChunkCount == 1)
        #expect(result.fallbackReasons == ["timedOut"])
        #expect(result.text == "\(c1.uppercased()) \(c2)")
    }

    @Test @MainActor
    func textNotYetPolishedAtReleaseGoesOutInOneRequest() async {
        let probe = CallProbe()
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40)
        let policy = DictationPolishPolicyKey(mode: .polish)
        runner.configure(polisher: { text, options in
            await probe.enter(text: text, options: options)
            await probe.exit(cancelled: false)
            return .polished(text)
        })
        let ready = "First complete sentence with enough words to flush."
        runner.update(cleanText: ready, literalPhrases: [], policy: policy)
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
        runner.configure(polisher: { text, options in
            await probe.enter(text: text, options: options)
            await probe.exit(cancelled: false)
            return .polished(text)
        })
        let text = "The meeting is on Monday with the whole team. No, I mean Tuesday with the whole team."
        runner.update(cleanText: text, literalPhrases: [], policy: policy)
        let result = await runner.finish(cleanText: text, literalPhrases: [], policy: policy)
        #expect(await probe.calls.map(\.text) == [text])
        #expect(result.reusedChunkCount == 0)
    }

    @Test @MainActor
    func aTailTooShortToPolishJoinsTheChunkBeforeIt() async {
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40)
        let policy = DictationPolishPolicyKey(mode: .polish)
        let probe = CallProbe()
        runner.configure(polisher: { text, options in
            await probe.enter(text: text, options: options)
            await probe.exit(cancelled: false)
            return .polished(text)
        })
        let first = "We should send the final report to the client today."
        runner.update(cleanText: first, literalPhrases: [], policy: policy)
        #expect(await waitUntil { await probe.calls.count == 1 })
        let result = await runner.finish(cleanText: "\(first) Ok thanks.", literalPhrases: [], policy: policy)
        #expect(await probe.calls.last?.text == "\(first) Ok thanks.")
        #expect(result.fallbackReasons.isEmpty)
    }

    @Test(arguments: [DictationPolishSkip.timedOut, .failed, .unavailable("cold")]) @MainActor
    func aChunkThatFailedWhileListeningIsTriedAgainAtRelease(_ skip: DictationPolishSkip) async {
        let probe = CallProbe()
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40)
        let policy = DictationPolishPolicyKey(mode: .polish)
        runner.configure(polisher: { text, options in
            await probe.enter(text: text, options: options)
            await probe.exit(cancelled: false)
            return await probe.calls.count == 1 ? .kept(skip) : .polished(text.uppercased())
        })
        let text = "First complete sentence with enough words to flush."
        runner.update(cleanText: text, literalPhrases: [], policy: policy)
        #expect(await waitUntil { await probe.calls.count == 1 })
        let result = await runner.finish(cleanText: text, literalPhrases: [], policy: policy)
        #expect(result.text == text.uppercased())
        #expect(result.reusedChunkCount == 0)
    }

    @Test @MainActor
    func releaseWaitsForALaterChunkAlreadyRunning() async {
        let probe = CallProbe()
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40, failurePause: .zero)
        let policy = DictationPolishPolicyKey(mode: .polish)
        let first = "First complete sentence with enough words to flush."
        let second = "Second complete sentence with enough words to flush."
        runner.configure(polisher: { text, options in
            await probe.enter(text: text, options: options)
            if text == second { try? await Task.sleep(for: .milliseconds(200)) }
            await probe.exit(cancelled: Task.isCancelled)
            return await probe.calls.count == 1 ? .kept(.failed) : .polished(text)
        })
        runner.update(cleanText: "\(first) \(second)", literalPhrases: [], policy: policy)
        #expect(await waitUntil { await probe.calls.count == 2 })
        let result = await runner.finish(cleanText: "\(first) \(second)", literalPhrases: [], policy: policy)
        #expect(await probe.calls.map(\.text) == [first, second, first])
        #expect(await probe.cancelledCount == 0)
        #expect(result.polishedChunkCount == 2)
    }

    @Test @MainActor
    func aNewSessionEndsAReleaseStillWaitingForTheRunningChunk() async {
        let old = CallProbe()
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40)
        let policy = DictationPolishPolicyKey(mode: .polish)
        runner.configure(polisher: { text, options in
            await old.enter(text: text, options: options)
            if await old.calls.count == 1 { try? await Task.sleep(for: .seconds(30)) }
            await old.exit(cancelled: Task.isCancelled)
            return .polished(text.uppercased())
        })
        let text = "First slow sentence with enough words to flush."
        runner.update(cleanText: text, literalPhrases: [], policy: policy)
        #expect(await waitUntil { await old.calls.count == 1 })
        let release = Task { @MainActor in
            await runner.finish(cleanText: text, literalPhrases: [], policy: policy)
        }
        try? await Task.sleep(for: .milliseconds(50))
        runner.configure(polisher: { text, _ in .polished(text) })
        #expect(await release.value.text == text)
        #expect(await old.calls.count == 1)
        runner.cancel()
    }

    @Test @MainActor
    func afterStopOnlyTheRunningChunkGoesOn() async {
        let probe = CallProbe()
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40)
        let policy = DictationPolishPolicyKey(mode: .polish)
        runner.configure(polisher: { text, options in
            await probe.enter(text: text, options: options)
            try? await Task.sleep(for: .milliseconds(50))
            await probe.exit(cancelled: Task.isCancelled)
            return .polished(text)
        })
        let first = "First complete sentence with enough words to flush."
        let second = "Second complete sentence with enough words to flush."
        runner.update(cleanText: "\(first) \(second)", literalPhrases: [], policy: policy)
        #expect(await waitUntil { await probe.calls.count == 1 })
        runner.stopDispatching()
        runner.update(cleanText: "\(first) \(second)", literalPhrases: [], policy: policy)
        runner.schedule(policy: policy) { ("\(first) \(second)", []) }
        try? await Task.sleep(for: .milliseconds(200))
        #expect(await probe.calls.map(\.text) == [first])
        let result = await runner.finish(cleanText: "\(first) \(second)", literalPhrases: [], policy: policy)
        #expect(await probe.calls.map(\.text) == [first, second])
        #expect(result.reusedChunkCount == 1)
        #expect(await probe.cancelledCount == 0)
    }

    @Test @MainActor
    func aFailurePausesBackgroundWork() async {
        let probe = CallProbe()
        let runner = DictationIncrementalPolish(
            streamsFrom: 0, minCharacters: 40, failurePause: .milliseconds(300))
        let policy = DictationPolishPolicyKey(mode: .polish)
        runner.configure(polisher: { text, options in
            await probe.enter(text: text, options: options)
            await probe.exit(cancelled: false)
            return await probe.calls.count == 1 ? .kept(.failed) : .polished(text)
        })
        let first = "First complete sentence with enough words to flush."
        let text = "\(first) Second complete sentence with enough words to flush."
        runner.update(cleanText: text, literalPhrases: [], policy: policy)
        #expect(await waitUntil { await probe.calls.count == 1 })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await probe.calls.count == 1)
        try? await Task.sleep(for: .milliseconds(400))
        runner.update(cleanText: text, literalPhrases: [], policy: policy)
        #expect(await waitUntil { await probe.calls.count == 2 })
        #expect(await probe.calls.last?.text != first)
        runner.cancel()
    }

    @Test @MainActor
    func aReplacementOfSeveralSentencesIsCheckedWhole() async {
        let signature = "We always reply within two business days to everyone. Please contact support for anything urgent."
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40)
        let policy = DictationPolishPolicyKey(
            mode: .polish, replacements: [DictationReplacement(trigger: "firma", replacement: signature)])
        let polisher = RewordingPolisher()
        runner.configure(polisher: { text, options in await PolishDictation(polisher: polisher)(text, options: options) })
        let text = "The first part of this text is long enough. \(signature) The last part is also long enough."
        runner.update(cleanText: text, literalPhrases: [], policy: policy)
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
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40)
        let policy = DictationPolishPolicyKey(mode: .polish)
        runner.configure(polisher: { text, options in
            await probe.enter(text: text, options: options)
            try? await Task.sleep(for: .seconds(30))
            await probe.exit(cancelled: Task.isCancelled)
            return .polished(text)
        })
        let text = "First slow sentence with enough words to flush."
        runner.update(cleanText: text, literalPhrases: [], policy: policy)
        #expect(await waitUntil { await probe.calls.count == 1 })
        let result = await runner.finish(
            cleanText: text, literalPhrases: [], policy: policy, releaseDeadline: .zero)
        #expect(result.fallbackReasons == ["timedOut"])
        #expect(await waitUntil { await probe.cancelledCount == 1 })
    }

    @Test @MainActor
    func textIsCleanedOffTheMainActorAndOnlyTheLatestIsUsed() async {
        let probe = CallProbe()
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40)
        let policy = DictationPolishPolicyKey(mode: .polish)
        runner.configure(polisher: { text, options in
            await probe.enter(text: text, options: options)
            await probe.exit(cancelled: false)
            return .polished(text)
        })
        let texts = ["First", "Second", "Third"].map { "\($0) complete sentence with enough words to flush." }
        for text in texts {
            runner.schedule(policy: policy) {
                (Thread.isMainThread ? "Cleaned on the main actor instead of off it." : text, [])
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
        #expect(DictationPolishSkip.changedMeaning(.answeredQuestion).diagnosticTag == "changedMeaning.answeredQuestion")
        #expect(DictationPolishSkip.changedMeaning(.addedContent).diagnosticTag == "changedMeaning.addedContent")
        #expect(DictationPolishSkip.changedMeaning(.repeatedContext).diagnosticTag == "changedMeaning.repeatedContext")
    }

    @Test @MainActor
    func downstreamCacheAndInFlightAreInvalidatedWhenEarlierChunkChanges() async {
        let probe = CallProbe()
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40)
        let policy = DictationPolishPolicyKey(mode: .polish)
        runner.configure(polisher: { text, options in
            await probe.enter(text: text, options: options)
            await probe.exit(cancelled: false)
            return .polished(text)
        })

        let c1 = "First complete sentence with enough words to flush."
        let c2 = "Second complete sentence with enough words to flush."
        runner.update(cleanText: "\(c1) \(c2)", literalPhrases: [], policy: policy)
        #expect(await waitUntil { await probe.calls.count == 2 })

        let revised1 = "Revised first sentence with enough words to flush."
        runner.update(cleanText: "\(revised1) \(c2)", literalPhrases: [], policy: policy)
        #expect(await waitUntil { await probe.calls.count == 4 })
        let calls = await probe.calls
        #expect(calls[2].text == revised1)
        #expect(calls[3].text == c2)
        #expect(calls[3].context == revised1)
        runner.cancel()
        #expect(runner.isIdle)
    }

    @Test @MainActor
    func timedOutInFlightChunkDoesNotCountAsReused() async {
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40)
        let policy = DictationPolishPolicyKey(mode: .polish)
        let c1 = "First slow sentence with enough words to timeout."
        runner.configure(
            polisher: { text, _ in
                try? await Task.sleep(for: .seconds(5))
                return .polished(text)
            },
            perChunkTimeout: .seconds(5))

        runner.update(cleanText: c1, literalPhrases: [], policy: policy)
        let start = ContinuousClock.now
        let result = await runner.finish(
            cleanText: c1, literalPhrases: [], policy: policy, releaseDeadline: .milliseconds(80))
        #expect(start.duration(to: .now) < .seconds(3))
        #expect(result.reusedChunkCount == 0)
        #expect(result.fallbackReasons == ["timedOut"])
    }

    @Test @MainActor
    func cancelledFinishDoesNotReadOrCancelSupersededSession() async {
        let probe = CallProbe()
        let runner = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40)
        let policy = DictationPolishPolicyKey(mode: .polish)
        runner.configure(polisher: { text, options in
            await probe.enter(text: text, options: options)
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
        runner.configure(polisher: { text, options in
            await probe.enter(text: text, options: options)
            try? await Task.sleep(for: .seconds(5))
            await probe.exit(cancelled: Task.isCancelled)
            return .polished(text)
        })
        runner.update(cleanText: newText, literalPhrases: [], policy: policy)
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
