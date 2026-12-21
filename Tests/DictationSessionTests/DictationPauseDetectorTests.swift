import Foundation
import os
import DictationKit
@testable import LiveSpeech
import SpeechCore
import XCTest

@testable import DictationSession

final class DictationPauseDetectorTests: XCTestCase {
    private func chunk(_ index: Int) -> AudioChunk {
        AudioChunk(channel: .microphone, samples: [Float](repeating: 0.1, count: 4_096),
                   sampleRate: 16_000, timestamp: Double(index) * 0.256)
    }

    private func run(speech: Set<Int>, chunks: Int, failsAt: Int? = nil) async -> Int {
        struct Failure: Error {}
        let pauses = OSAllocatedUnfairLock(initialState: 0)
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let detector = DictationPauseDetector(pause: 1.5, load: {
            { _ in
                let index = calls.withLock { $0 += 1; return $0 - 1 }
                if index == failsAt { throw Failure() }
                return .init(speech: speech.contains(index))
            }
        }, onPause: { pauses.withLock { $0 += 1 } })
        detector.arm()
        for index in 0..<chunks { detector.offer(chunk(index)) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while calls.withLock({ $0 }) < chunks, pauses.withLock({ $0 }) == 0, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        try? await Task.sleep(for: .milliseconds(20))
        detector.cancel()
        return pauses.withLock { $0 }
    }

    func testAPauseAfterSpeechReportsOnceAndNeverBeforeSpeech() async {
        let afterSpeech = await run(speech: [0, 1, 2], chunks: 20)
        XCTAssertEqual(afterSpeech, 1, "1.5 s of silence after speech ends the dictation once")
        let shortPause = await run(speech: [0, 1, 2, 7, 8], chunks: 9)
        XCTAssertEqual(shortPause, 0, "a pause shorter than the setting keeps listening")
        let silenceOnly = await run(speech: [], chunks: 20)
        XCTAssertEqual(silenceOnly, 0, "silence before any speech never stops a dictation")
        let failing = await run(speech: [0, 1], chunks: 20, failsAt: 3)
        XCTAssertEqual(failing, 0, "a detector failure turns auto-stop off, never cuts early")
    }

    func testUnevaluatedAudioAndOverflowNeverStopEarly() async {
        let pauses = OSAllocatedUnfairLock(initialState: 0)
        let unevaluated = DictationPauseDetector(pause: 1.5, load: {
            { chunk in chunk.timestamp < 0.5 ? .speech : nil }
        }, onPause: { pauses.withLock { $0 += 1 } })
        unevaluated.arm()
        for index in 0..<40 { unevaluated.offer(chunk(index)) }
        try? await Task.sleep(for: .milliseconds(200))
        unevaluated.cancel()
        XCTAssertEqual(pauses.withLock { $0 }, 0, "chunks with no detector frame are not silence")

        let overflowing = DictationPauseDetector(pause: 1.5, load: {
            try await Task.sleep(for: .milliseconds(100))
            // Speech sits among the newest chunks the bounded queue keeps.
            return { chunk in .init(speech: (25.6..<26.4).contains(chunk.timestamp)) }
        }, onPause: { pauses.withLock { $0 += 1 } })
        overflowing.arm()
        for index in 0..<(DictationPauseDetector.capacity + 40) { overflowing.offer(chunk(index)) }
        try? await Task.sleep(for: .milliseconds(400))
        overflowing.cancel()
        XCTAssertEqual(pauses.withLock { $0 }, 0, "a dropped chunk turns auto-stop off for the session")
    }

    func testSilenceCountsOnlyFromTheMomentTheModelIsReady() async {
        let pauses = OSAllocatedUnfairLock(initialState: 0)
        let processed = OSAllocatedUnfairLock(initialState: 0)
        // Speech for the first second, then silence: 1.5 s past 1 s would end it at 2.5 s.
        let detector = DictationPauseDetector(pause: 1.5, load: {
            { chunk in
                processed.withLock { $0 += 1 }
                return .init(speech: chunk.timestamp < 1)
            }
        }, onPause: { pauses.withLock { $0 += 1 } })
        func processedAll(_ count: Int) async -> Bool {
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while processed.withLock({ $0 }) < count, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(5))
            }
            return processed.withLock { $0 } >= count
        }
        for index in 0..<16 { detector.offer(chunk(index)) }
        let loaded = await processedAll(16)
        XCTAssertTrue(loaded)
        XCTAssertEqual(pauses.withLock { $0 }, 0, "silence while the model loads never ends a dictation")

        detector.arm()
        for index in 16..<20 { detector.offer(chunk(index)) }
        let early = await processedAll(20)
        XCTAssertTrue(early)
        XCTAssertEqual(pauses.withLock { $0 }, 0, "the pause starts at readiness, not at the last word")
        for index in 20..<24 { detector.offer(chunk(index)) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while pauses.withLock({ $0 }) == 0, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        detector.cancel()
        XCTAssertEqual(pauses.withLock { $0 }, 1, "a full pause after readiness ends it once")
    }

    func testADetectorResetRestartsThePauseInsteadOfCountingTheGap() async {
        let pauses = OSAllocatedUnfairLock(initialState: 0)
        let processed = OSAllocatedUnfairLock(initialState: 0)
        // Speech, then the route changes: audio resumes 4 s later and the detector starts over.
        let resumesAt = chunk(20).timestamp
        let detector = DictationPauseDetector(pause: 1.5, load: {
            { chunk in
                defer { processed.withLock { $0 += 1 } }
                if chunk.timestamp < 0.7 { return .speech }
                return chunk.timestamp == resumesAt ? .reset : .silence
            }
        }, onPause: { pauses.withLock { $0 += 1 } })
        func processedAll(_ count: Int) async -> Bool {
            await TestPolling.until { processed.withLock { $0 } >= count || pauses.withLock { $0 } > 0 }
        }
        detector.arm()
        for index in [0, 1, 2, 20, 21, 22, 23, 24] { detector.offer(chunk(index)) }
        let heard = await processedAll(8)
        XCTAssertTrue(heard)
        XCTAssertEqual(pauses.withLock { $0 }, 0, "one second of silence after the reset is not a pause yet")

        for index in 25...27 { detector.offer(chunk(index)) }
        let ended = await TestPolling.until { pauses.withLock { $0 } == 1 }
        detector.cancel()
        XCTAssertTrue(ended, "a full pause after the reset ends it once")
    }

    func testSilenceThatFillsADeviceChangeIsNotAPause() async {
        let pauses = OSAllocatedUnfairLock(initialState: 0)
        let heard = OSAllocatedUnfairLock(initialState: 0)
        let detector = DictationPauseDetector(pause: 1.5, load: {
            { chunk in
                heard.withLock { $0 += 1 }
                return .init(speech: chunk.samples.contains { $0 > 0 })
            }
        }, onPause: { pauses.withLock { $0 += 1 } })
        detector.arm()
        // Speech, 2.3 s of padding on a continuous clock, then speech again.
        for index in 0..<3 { detector.offer(chunk(index)) }
        for index in 3..<12 {
            detector.offer(AudioChunk(
                channel: .microphone, samples: [Float](repeating: 0, count: 4_096),
                sampleRate: 16_000, timestamp: Double(index) * 0.256, isPadding: true))
        }
        for index in 12..<15 { detector.offer(chunk(index)) }
        let finished = await TestPolling.until { heard.withLock { $0 } == 6 || pauses.withLock { $0 } > 0 }
        detector.cancel()
        XCTAssertTrue(finished)
        XCTAssertEqual(pauses.withLock { $0 }, 0, "the person was still talking across the device change")
    }

    func testMutedChunksResetPauseCountdownWithoutAsyncQueueRace() async {
        let pauses = OSAllocatedUnfairLock(initialState: 0)
        let evaluated = OSAllocatedUnfairLock(initialState: 0)
        let resumedChunks = OSAllocatedUnfairLock(initialState: 0)
        let detector = DictationPauseDetector(pause: 1.5, load: {
            { chunk in
                // Simulate async inference backlog so pre-mute speech chunks are still draining
                // while muted chunks are already queued behind them.
                try await Task.sleep(for: .milliseconds(15))
                evaluated.withLock { $0 += 1 }
                if chunk.timestamp >= 15 * 0.256, chunk.samples.contains(where: { $0 > 0 }) {
                    resumedChunks.withLock { $0 += 1 }
                }
                return .init(speech: chunk.samples.contains { $0 > 0 })
            }
        }, onPause: { pauses.withLock { $0 += 1 } })
        detector.arm()

        // 3 spoken chunks (~0.77 s), 12 muted chunks (~3.07 s > 1.5 s pause), then 2 spoken chunks.
        for index in 0..<3 { detector.offer(chunk(index)) }
        for index in 3..<15 {
            detector.offer(AudioChunk(
                channel: .microphone,
                samples: [Float](repeating: 0, count: 4_096),
                sampleRate: 16_000,
                timestamp: Double(index) * 0.256,
                isMuted: true))
        }
        for index in 15..<17 { detector.offer(chunk(index)) }

        let drained = await TestPolling.until { resumedChunks.withLock { $0 } == 2 || pauses.withLock { $0 } > 0 }
        XCTAssertTrue(drained)
        XCTAssertEqual(pauses.withLock { $0 }, 0, "muted thinking time must never trigger auto-stop")
        XCTAssertEqual(evaluated.withLock { $0 }, 5, "muted chunks bypass the detector just like padding")

        // Real unmuted silence >= 1.5 s after resuming speech still ends the dictation once.
        for index in 17..<25 {
            detector.offer(AudioChunk(
                channel: .microphone,
                samples: [Float](repeating: 0, count: 4_096),
                sampleRate: 16_000,
                timestamp: Double(index) * 0.256))
        }
        let stopped = await TestPolling.until { pauses.withLock { $0 } == 1 }
        detector.cancel()
        XCTAssertTrue(stopped)
    }

    func testABatchSaysSpeechSilenceResetOrNothing() {
        func batch(reset: Bool, probabilities: [Float]) -> VoiceActivityBatch {
            VoiceActivityBatch(didResetForDiscontinuity: reset, observations: probabilities.map {
                VoiceActivityObservation(
                    frameStart: 0, frameEnd: 0.032, speechProbability: $0, isSpeechActive: false, event: nil)
            })
        }
        XCTAssertNil(DictationAutoStop.heard(in: batch(reset: false, probabilities: [])), "no frame, no evidence")
        XCTAssertEqual(DictationAutoStop.heard(in: batch(reset: false, probabilities: [0.01])), .silence)
        XCTAssertEqual(DictationAutoStop.heard(in: batch(reset: false, probabilities: [0.99])), .speech)
        XCTAssertEqual(DictationAutoStop.heard(in: batch(reset: true, probabilities: [])), .reset)
        XCTAssertEqual(DictationAutoStop.heard(in: batch(reset: true, probabilities: [0.01])), .reset)
        XCTAssertEqual(DictationAutoStop.heard(in: batch(reset: true, probabilities: [0.99])), .speech)
    }

    func testPauseSettingFallsBackToTheDefaultAndStaysOptIn() async throws {
        let suite = ScratchDefaults("auto-stop")
        defer { suite.remove() }
        let defaults = suite.defaults
        XCTAssertFalse(DictationAutoStop.isEnabled(in: defaults))
        XCTAssertEqual(DictationAutoStop.pause(in: defaults), 2)
        defaults.set(7.5, forKey: DictationAutoStop.pauseKey)
        XCTAssertEqual(DictationAutoStop.pause(in: defaults), 2)
        defaults.set(3.0, forKey: DictationAutoStop.pauseKey)
        XCTAssertEqual(DictationAutoStop.pause(in: defaults), 3)
    }

    func testRearmAfterSuppressedPauseRequiresFreshSilenceWindowAndFiresOnce() async {
        let pauses = OSAllocatedUnfairLock(initialState: 0)
        let detector = DictationPauseDetector(pause: 1.5, load: {
            { chunk in .init(speech: chunk.timestamp < 0.7) }
        }, onPause: { pauses.withLock { $0 += 1 } })
        detector.arm()

        for index in 0..<12 { detector.offer(chunk(index)) }
        let firstFired = await TestPolling.until { pauses.withLock { $0 } == 1 }
        XCTAssertTrue(firstFired)
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(pauses.withLock { $0 }, 1, "without rearm(), detector reports at most once")

        // Suppressed by Space mute at offered=3.072 s: rearm() restarts the pause clock at 3.072 s.
        detector.rearm()
        for index in 12..<16 { detector.offer(chunk(index)) }  // 1.024 s < 1.5 s
        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(pauses.withLock { $0 }, 1, "silence shorter than pause after rearm() never cuts early")

        for index in 16..<20 { detector.offer(chunk(index)) }  // reaches >= 1.5 s past 3.072 s
        let secondFired = await TestPolling.until { pauses.withLock { $0 } == 2 }
        detector.cancel()
        XCTAssertTrue(secondFired, "rearm() keeps Stop After a Pause alive for the rest of the session")
    }
}
