import Foundation
import DictationKit
import LiveSpeech
import SpeechCore
import Synchronization
import XCTest

@testable import DictationSession
@testable import LiveSpeech

@MainActor
final class DictationBatchFinalizeTests: XCTestCase {
    func testFinalAudioBufferResamplesCapsAtFortyFiveSecondsAndClearsOnceTaken() {
        let buffer = DictationFinalAudioBuffer(maximumSeconds: 2)
        buffer.offer(AudioChunk(
            channel: .microphone,
            samples: [Float](repeating: 0.25, count: 48_000),
            sampleRate: 48_000,
            timestamp: 0))
        let taken = buffer.takeSamples()
        XCTAssertEqual(taken?.count, 16_000)
        XCTAssertNil(buffer.takeSamples(), "taking samples wipes the session buffer immediately")

        let cleared = DictationFinalAudioBuffer(maximumSeconds: 2)
        cleared.offer(AudioChunk(
            channel: .microphone, samples: [Float](repeating: 0.2, count: 1_600),
            sampleRate: 16_000, timestamp: 0))
        let analysis = DictationSessionAnalysis(finalAudio: cleared)
        analysis.cancel()
        XCTAssertNil(cleared.takeSamples(), "analysis.cancel() wipes buffered PCM immediately")

        let overflow = DictationFinalAudioBuffer(maximumSeconds: 1)
        overflow.offer(AudioChunk(
            channel: .microphone,
            samples: [Float](repeating: 0.2, count: 16_001),
            sampleRate: 16_000,
            timestamp: 0))
        XCTAssertNil(overflow.takeSamples(), "exceeding the cap disables batch finalize and releases buffered PCM")
    }

    func testFinalAudioBufferCapsEachMutedSpanAtQuarterSecondBridgeWithoutOverflowingCap() {
        let buffer = DictationFinalAudioBuffer(maximumSeconds: 45)
        // Three 2 s spoken stretches separated by two 30 s muted holds (66 s wall-clock total).
        for span in 0..<3 {
            buffer.offer(AudioChunk(
                channel: .microphone,
                samples: [Float](repeating: 0.25, count: 96_000),
                sampleRate: 48_000,
                timestamp: Double(span * 32)))
            if span < 2 {
                for second in 0..<30 {
                    buffer.offer(AudioChunk(
                        channel: .microphone,
                        samples: [Float](repeating: 0, count: 48_000),
                        sampleRate: 48_000,
                        timestamp: Double(span * 32 + 2 + second),
                        isMuted: true))
                }
            }
        }
        let samples = buffer.takeSamples()
        // 3 * 32,000 spoken samples + 2 * 4,000 (250 ms) zero bridges = 104,000 samples (6.5 s <= 45 s).
        XCTAssertEqual(samples?.count, 104_000)
        if let samples, samples.count == 104_000 {
            XCTAssertTrue(samples[32_000..<36_000].allSatisfy { $0 == 0 })
            XCTAssertEqual(samples[36_000], 0.25, accuracy: 0.0001, "resampler resets cleanly across muted discard")
            XCTAssertTrue(samples[68_000..<72_000].allSatisfy { $0 == 0 })
        }
    }

    func testBatchFinalizationReplacesLivePreviewOnStopAndFallsBackOnErrorOrEmptyBatch() async throws {
        let recordedSamples = Mutex<Int?>(nil)
        let success = BatchFinalizeFixture(batchResult: .success("Revisemos el pull request ahora.")) { samples in
            recordedSamples.withLock { $0 = samples.count }
        }
        defer { success.cancel() }
        success.start()
        try await success.waitForEngine()
        // ControlledDictationMicrophone.start() yields 1 initial sample; 7,999 more reaches 8,000.
        await success.harness.microphone.send(AudioChunk(
            channel: .microphone, samples: [Float](repeating: 0.15, count: 7_999),
            sampleRate: 16_000, timestamp: 0.01))
        success.emit("revisemos el pool request", at: 0, isFinal: false)
        try await success.expect(confirmed: "", partial: "revisemos el pool request")
        try await success.finish()
        XCTAssertEqual(success.harness.insertions, ["Revisemos el pull request ahora."])
        XCTAssertEqual(recordedSamples.withLock { $0 }, 8_000)

        struct BatchFailure: Error {}
        for result: Result<String?, Error> in [.failure(BatchFailure()), .success(nil), .success("   ")] {
            let fallback = BatchFinalizeFixture(batchResult: result) { _ in }
            defer { fallback.cancel() }
            fallback.start()
            try await fallback.waitForEngine()
            await fallback.harness.microphone.send(AudioChunk(
                channel: .microphone, samples: [Float](repeating: 0.15, count: 7_999),
                sampleRate: 16_000, timestamp: 0.01))
            fallback.emit("Keep live transcript", at: 0, isFinal: true)
            try await fallback.expect(confirmed: "", partial: "Keep live transcript")
            try await fallback.finish()
            XCTAssertEqual(fallback.harness.insertions, ["Keep live transcript"])
        }
    }

    func testEmptyLiveTextRequiresSpeechGateVerdictAndNeverEntersEmptyRecovery() async throws {
        let noGateCalls = Mutex(0)
        let noGate = BatchFinalizeFixture(batchResult: .success("Should never run")) { _ in
            noGateCalls.withLock { $0 += 1 }
        }
        defer { noGate.cancel() }
        noGate.start(speechDetected: nil)
        try await noGate.waitForEngine()
        try await noGate.finish()
        XCTAssertEqual(noGateCalls.withLock { $0 }, 0, "without Silero gate, empty live text closes quietly")
        XCTAssertEqual(noGate.harness.controller.phase, .idle)
        XCTAssertTrue(noGate.harness.insertions.isEmpty)

        let noSpeechCalls = Mutex(0)
        let noSpeech = BatchFinalizeFixture(batchResult: .success("Hallucinated words")) { _ in
            noSpeechCalls.withLock { $0 += 1 }
        }
        defer { noSpeech.cancel() }
        noSpeech.start(speechDetected: false)
        try await noSpeech.waitForEngine()
        noSpeech.emit("ruido", at: 0, isFinal: true)
        try await noSpeech.expect(confirmed: "", partial: "ruido")
        try await noSpeech.finish()
        XCTAssertEqual(noSpeechCalls.withLock { $0 }, 0, "noSpeech must skip the final batch pass")
        XCTAssertTrue(noSpeech.harness.insertions.isEmpty)

        // Short spoken utterance missed by sliding window is recovered when Silero heard speech.
        let recovered = BatchFinalizeFixture(batchResult: .success("Sí.")) { _ in }
        defer { recovered.cancel() }
        recovered.start(speechDetected: true)
        try await recovered.waitForEngine()
        try await recovered.finish()
        XCTAssertEqual(recovered.harness.insertions, ["Sí."])

        // Ownership loss on empty live text must close to .idle rather than opening empty .recovery.
        let leaseLost = BatchFinalizeFixture(batchResult: .success("Sí.")) { _ in }
        defer { leaseLost.cancel() }
        leaseLost.start(speechDetected: true, revalidateLease: false)
        try await leaseLost.waitForEngine()
        try await leaseLost.finish()
        XCTAssertEqual(leaseLost.harness.controller.phase, .idle)
        XCTAssertTrue(leaseLost.harness.insertions.isEmpty)
    }

    func testUndeterminedSpeechVerdictNeverSettlesSilenceIntoWords() async throws {
        let calls = Mutex(0)
        let silent = BatchFinalizeFixture(batchResult: .success("Thank you.")) { _ in
            calls.withLock { $0 += 1 }
        }
        defer { silent.cancel() }
        silent.start(gateUnavailable: true)
        try await silent.waitForEngine()
        try await silent.finish()
        XCTAssertEqual(calls.withLock { $0 }, 0, "no evidence of speech must skip the final batch pass")
        XCTAssertEqual(silent.harness.controller.phase, .idle)
        XCTAssertTrue(silent.harness.insertions.isEmpty)
    }

    func testBatchPassTimeNeverCountsAsSpokenTime() async throws {
        let releaseBatch = PreparationGate()
        let samples = Mutex<[DictationStatsSample]>([])
        let fixture = BatchFinalizeFixture(
            batchResult: .success("Settled words"),
            onBatch: { _ in },
            waitBeforeBatch: { await releaseBatch.wait() })
        defer { fixture.cancel() }
        fixture.start(speechDetected: true, recordStats: { sample in samples.withLock { $0.append(sample) } })
        try await fixture.waitForEngine()
        try await fixture.waitUntil { fixture.harness.controller.phase == .listening }
        await fixture.harness.microphone.holdStop { [weak fixture] in
            try? await fixture?.waitUntil { fixture?.inputEnded == true }
            fixture?.continuation.finish()
        }
        fixture.harness.now = fixture.harness.now.addingTimeInterval(1)
        fixture.harness.controller.toggle(using: fixture.harness.dependencies)
        try await fixture.waitUntil { releaseBatch.started }
        fixture.harness.now = fixture.harness.now.addingTimeInterval(30)
        releaseBatch.release()
        try await fixture.waitUntil { samples.withLock { !$0.isEmpty } }
        let spoken = try XCTUnwrap(samples.withLock { $0.first }).spokenDuration
        XCTAssertEqual(spoken, 1, accuracy: 0.001)
    }

    func testCancelledSessionCleanupKeepsReplacementFinalAudio() async throws {
        let controller = DictationController(presentsPanel: false)
        let releaseLoad = PreparationGate()
        let first = DictationControllerHarness(text: "unused", controller: controller)
        var slowLoad = first.dependencies
        slowLoad.acquireRuntime = {
            await releaseLoad.wait()
            throw CancellationError()
        }
        controller.toggle(using: slowLoad)
        let loading = await TestPolling.untilAsync { releaseLoad.started }
        XCTAssertTrue(loading)
        controller.cancel()

        let batches = Mutex(0)
        let second = BatchFinalizeFixture(batchResult: .success("Settled words"), controller: controller) { _ in
            batches.withLock { $0 += 1 }
        }
        defer { second.cancel() }
        second.start(speechDetected: true)
        try await second.waitForEngine()
        releaseLoad.release()
        // Cancel, the first session's failure path and its teardown each stop its microphone.
        let retired = await TestPolling.untilAsync { await first.microphone.stops >= 3 }
        XCTAssertTrue(retired)
        try await second.finish()
        XCTAssertEqual(batches.withLock { $0 }, 1)
        XCTAssertEqual(second.harness.insertions, ["Settled words"])
    }

    func testCancellingDuringBatchFinalizationNeverClobbersReplacementSession() async throws {
        let batchStarted = Mutex(false)
        let releaseBatch = PreparationGate()
        let first = BatchFinalizeFixture(
            batchResult: .success(nil),
            onBatch: { _ in batchStarted.withLock { $0 = true } },
            waitBeforeBatch: { await releaseBatch.wait() })
        first.start(speechDetected: true)
        try await first.waitForEngine()
        await first.harness.microphone.holdStop { [weak first] in
            try? await first?.waitUntil { first?.inputEnded == true }
            first?.continuation.finish()
        }
        first.harness.now = first.harness.now.addingTimeInterval(1)
        first.harness.controller.toggle(using: first.harness.dependencies)
        try await first.waitUntil { batchStarted.withLock { $0 } }

        first.harness.controller.cancel()
        let secondHarness = DictationControllerHarness(
            text: "New session stays alive", controller: first.harness.controller)
        defer { secondHarness.controller.cancel() }
        secondHarness.controller.toggle(using: secondHarness.dependencies)
        try await first.waitUntil { secondHarness.controller.partialText == "New session stays alive" }
        releaseBatch.release()
        try await first.waitUntil { first.harness.finishes == 1 }
        XCTAssertEqual(secondHarness.controller.phase, .listening)
        XCTAssertEqual(secondHarness.controller.partialText, "New session stays alive")
    }

    func testBatchTimeoutDeliversLiveTextWithoutWaitingForUninterruptibleInference() async throws {
        struct BatchMetrics: Sendable {
            var calls = 0
            var active = 0
            var maxConcurrent = 0
            var sawCancellation = false
            var finished = false
        }
        let metrics = Mutex(BatchMetrics())
        let releaseBatch = PreparationGate()
        defer { releaseBatch.release() }
        let fixture = BatchFinalizeFixture(
            batchResult: .success("Late batch result"),
            onBatch: { _ in
                metrics.withLock {
                    $0.calls += 1
                    $0.active += 1
                    $0.maxConcurrent = max($0.maxConcurrent, $0.active)
                }
            },
            waitBeforeBatch: {
                await releaseBatch.wait()
                let cancelled = Task.isCancelled
                metrics.withLock {
                    $0.sawCancellation = cancelled
                    $0.active -= 1
                    $0.finished = true
                }
            })
        defer { fixture.cancel() }

        fixture.start(speechDetected: true)
        try await fixture.waitForEngine()
        await fixture.harness.microphone.send(AudioChunk(
            channel: .microphone, samples: [Float](repeating: 0.15, count: 7_999),
            sampleRate: 16_000, timestamp: 0.01))
        fixture.emit("Live fallback text", at: 0, isFinal: true)
        try await fixture.expect(confirmed: "", partial: "Live fallback text")

        let started = ContinuousClock.now
        try await fixture.finish()
        let elapsed = started.duration(to: .now)
        XCTAssertEqual(metrics.withLock { $0.calls }, 1)
        XCTAssertLessThan(elapsed, .seconds(4))
        XCTAssertEqual(fixture.harness.insertions, ["Live fallback text"])

        // While the abandoned batch pass is still stuck, a second session skips batch instead of overlapping it.
        let second = BatchFinalizeFixture(
            batchResult: .success("Overlapping batch result"),
            controller: fixture.harness.controller,
            onBatch: { _ in
                metrics.withLock {
                    $0.calls += 1
                    $0.active += 1
                    $0.maxConcurrent = max($0.maxConcurrent, $0.active)
                }
            })
        defer { second.cancel() }
        second.start(speechDetected: true)
        try await second.waitForEngine()
        await second.harness.microphone.send(AudioChunk(
            channel: .microphone, samples: [Float](repeating: 0.15, count: 7_999),
            sampleRate: 16_000, timestamp: 0.01))
        second.emit("Second session live text", at: 0, isFinal: true)
        try await second.expect(confirmed: "", partial: "Second session live text")
        try await second.finish()
        XCTAssertEqual(second.harness.insertions, ["Second session live text"])
        XCTAssertEqual(metrics.withLock { $0.calls }, 1)
        XCTAssertEqual(metrics.withLock { $0.maxConcurrent }, 1)

        // Release the stuck batch pass and wait deterministically for it to finish.
        releaseBatch.release()
        try await fixture.waitUntil { metrics.withLock { $0.finished } }
        XCTAssertTrue(metrics.withLock { $0.sawCancellation })
        XCTAssertEqual(fixture.harness.insertions, ["Live fallback text"])
        XCTAssertEqual(second.harness.insertions, ["Second session live text"])
    }

    func testAStuckPassHoldsBackOnlyLiveSessionsAndOnlyUntilItEndsOrStalls() async throws {
        let calls = Mutex(0)
        let stuckFinished = Mutex(false)
        let releaseBatch = PreparationGate()
        defer { releaseBatch.release() }
        let stuck = BatchFinalizeFixture(
            batchResult: .success("Late batch result"),
            onBatch: { _ in calls.withLock { $0 += 1 } },
            waitBeforeBatch: {
                await releaseBatch.wait()
                stuckFinished.withLock { $0 = true }
            })
        defer { stuck.cancel() }
        let controller = stuck.harness.controller
        try await deliverLive("Live fallback text", with: stuck)
        XCTAssertEqual(stuck.harness.insertions, ["Live fallback text"])

        // Batch-only speech still runs its own pass while the first one is stuck.
        let batchOnly = BatchFinalizeFixture(batchResult: .success("Sí."), controller: controller) { _ in
            calls.withLock { $0 += 1 }
        }
        defer { batchOnly.cancel() }
        batchOnly.start(speechDetected: true)
        try await batchOnly.waitForEngine()
        try await batchOnly.finish()
        XCTAssertEqual(batchOnly.harness.insertions, ["Sí."])
        XCTAssertEqual(calls.withLock { $0 }, 2)

        // Once the stuck pass ends, a live session gets its batch pass again.
        releaseBatch.release()
        try await stuck.waitUntil { stuckFinished.withLock { $0 } && controller.batchFinalizationInFlight == nil }
        let afterRelease = BatchFinalizeFixture(batchResult: .success("Settled words"), controller: controller) { _ in
            calls.withLock { $0 += 1 }
        }
        defer { afterRelease.cancel() }
        try await deliverLive("Live words", with: afterRelease)
        XCTAssertEqual(afterRelease.harness.insertions, ["Settled words"])

        // A pass older than the ceiling no longer holds anything back.
        controller.batchFinalizationInFlight = (UUID(), .now - DictationController.batchFinalizationStallCeiling)
        let afterStall = BatchFinalizeFixture(batchResult: .success("Settled again"), controller: controller) { _ in
            calls.withLock { $0 += 1 }
        }
        defer { afterStall.cancel() }
        try await deliverLive("More live words", with: afterStall)
        XCTAssertEqual(afterStall.harness.insertions, ["Settled again"])
        XCTAssertEqual(calls.withLock { $0 }, 4)
    }

    private func deliverLive(_ text: String, with fixture: BatchFinalizeFixture) async throws {
        fixture.start(speechDetected: true)
        try await fixture.waitForEngine()
        await fixture.harness.microphone.send(AudioChunk(
            channel: .microphone, samples: [Float](repeating: 0.15, count: 7_999),
            sampleRate: 16_000, timestamp: 0.01))
        fixture.emit(text, at: 0, isFinal: true)
        try await fixture.expect(confirmed: "", partial: text)
        try await fixture.finish()
    }

    func testBoundedRaceEnforcesBudgetAndPropagatesCancellation() async {
        let fast = Task<String, Error> {
            try await Task.sleep(for: .milliseconds(10))
            return "fast"
        }
        let fastResult = await DictationBoundedRace.awaitValue(fast, budget: .milliseconds(500))
        XCTAssertEqual(fastResult, "fast")

        // Throwing task returns nil promptly without waiting for the full budget.
        struct Boom: Error {}
        let failing = Task<String, Error> { throw Boom() }
        let failStarted = ContinuousClock.now
        let failResult = await DictationBoundedRace.awaitValue(failing, budget: .seconds(5))
        XCTAssertNil(failResult)
        XCTAssertLessThan(failStarted.duration(to: .now), .seconds(1))

        let releaseSlow = PreparationGate()
        defer { releaseSlow.release() }
        let slow = Task<String, Error> {
            await releaseSlow.wait()
            return "slow"
        }
        let started = ContinuousClock.now
        let timedOut = await DictationBoundedRace.awaitValue(slow, budget: .milliseconds(60))
        let elapsed = started.duration(to: .now)
        XCTAssertNil(timedOut)
        XCTAssertTrue(slow.isCancelled)
        XCTAssertLessThan(elapsed, .seconds(1))

        // Mid-flight cancellation returns promptly well before the 5 s budget and cancels the inner task.
        let outerGate = PreparationGate()
        defer { outerGate.release() }
        let inner = Task<String, Never> {
            await outerGate.wait()
            return "never"
        }
        let outer = Task { @MainActor in
            await DictationBoundedRace.awaitValue(inner, budget: .seconds(5))
        }
        try? await Task.sleep(for: .milliseconds(30))
        let cancelStarted = ContinuousClock.now
        outer.cancel()
        let cancelledResult = await outer.value
        XCTAssertNil(cancelledResult)
        XCTAssertTrue(inner.isCancelled)
        XCTAssertLessThan(cancelStarted.duration(to: .now), .seconds(1))
    }
}

@MainActor
private final class BatchFinalizeFixture {
    let harness: DictationControllerHarness
    private let stream: AsyncThrowingStream<TranscriptSegment, Error>
    fileprivate let continuation: AsyncThrowingStream<TranscriptSegment, Error>.Continuation
    private let batchResult: Result<String?, Error>
    private let onBatch: @Sendable ([Float]) -> Void
    private let waitBeforeBatch: (@Sendable () async -> Void)?
    private var ready = false
    fileprivate var inputEnded = false

    init(
        batchResult: Result<String?, Error>,
        controller: DictationController = .init(presentsPanel: false),
        onBatch: @escaping @Sendable ([Float]) -> Void,
        waitBeforeBatch: (@Sendable () async -> Void)? = nil
    ) {
        harness = DictationControllerHarness(text: "unused", controller: controller)
        self.batchResult = batchResult
        self.onBatch = onBatch
        self.waitBeforeBatch = waitBeforeBatch
        (stream, continuation) = AsyncThrowingStream.makeStream(of: TranscriptSegment.self)
    }

    func start(
        speechDetected: Bool? = nil, gateUnavailable: Bool = false, revalidateLease: Bool = true,
        recordStats: ((DictationStatsSample) -> Void)? = nil
    ) {
        var dependencies = harness.dependencies
        if let recordStats { dependencies.recordStats = recordStats }
        if gateUnavailable {
            dependencies.makeSpeechGate = { DictationSpeechGate { throw CancellationError() } }
        }
        if let speechDetected {
            dependencies.makeSpeechGate = {
                DictationSpeechGate { { _ in speechDetected } }
            }
        }
        if !revalidateLease {
            dependencies.admission = DictationAdmission(
                acquire: { _ in .success(DictationLease(revalidate: { false }, end: {})) },
                isEligible: { true })
        }
        let stream = stream
        let batchResult = batchResult
        let onBatch = onBatch
        let waitBeforeBatch = waitBeforeBatch
        dependencies.acquireRuntime = { [weak self] in
            guard let self else { throw CancellationError() }
            harness.loads += 1
            let markInputEnded: @MainActor @Sendable () -> Void = { [weak self] in self?.inputEnded = true }
            let engine = MockBatchFinalizingEngine(
                stream: stream,
                onStart: { [weak self] in self?.ready = true },
                onInputEnded: markInputEnded,
                batchResult: batchResult,
                onBatch: onBatch,
                waitBeforeBatch: waitBeforeBatch)
            return LiveTranscriptionRuntime(engine: engine) { [weak self] in
                self?.harness.finishes += 1
            }
        }
        harness.controller.toggle(using: dependencies)
    }

    func emit(_ text: String, at time: TimeInterval, isFinal: Bool) {
        _ = continuation.yield(TranscriptSegment(
            meetingID: MeetingID(), channel: .microphone, text: text,
            startTime: time, endTime: time + 0.4, isFinal: isFinal))
    }

    func waitForEngine() async throws { try await waitUntil { self.ready } }

    func expect(confirmed: String, partial: String) async throws {
        try await waitUntil {
            self.harness.controller.confirmedText == confirmed && self.harness.controller.partialText == partial
        }
    }

    func finish() async throws {
        try await waitUntil { self.harness.controller.phase == .listening }
        await harness.microphone.holdStop { [weak self] in
            try? await self?.waitUntil { self?.inputEnded == true }
            self?.continuation.finish()
        }
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: harness.dependencies)
        try await waitUntil { self.harness.finishes == 1 }
    }

    func cancel() {
        harness.controller.cancel()
        continuation.finish()
    }

    fileprivate func waitUntil(
        _ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        _ = try XCTUnwrap(condition() ? true : nil, file: file, line: line)
    }
}

private struct MockBatchFinalizingEngine: TranscriptionEngine {
    let stream: AsyncThrowingStream<TranscriptSegment, Error>
    let onStart: @MainActor @Sendable () -> Void
    let onInputEnded: @MainActor @Sendable () -> Void
    let batchResult: Result<String?, Error>
    let onBatch: @Sendable ([Float]) -> Void
    let waitBeforeBatch: (@Sendable () async -> Void)?
    let descriptor = EngineDescriptor(
        id: "mock-batch-finalize", displayName: "Mock Batch Finalize",
        realTimeFactor: 0, runsOnDevice: true, approximateMemoryMB: 0)
    let supportsBatchFinalization = true

    func transcribe(
        _ audio: AsyncStream<AudioChunk>, hints: TranscriptionHints
    ) -> AsyncThrowingStream<TranscriptSegment, Error> {
        Task {
            await onStart()
            for await _ in audio {}
            await onInputEnded()
        }
        return stream
    }

    func transcribeFinalSamples(
        _ samples16kHz: [Float], hints: TranscriptionHints
    ) async throws -> String? {
        onBatch(samples16kHz)
        await waitBeforeBatch?()
        return try batchResult.get()
    }
}
