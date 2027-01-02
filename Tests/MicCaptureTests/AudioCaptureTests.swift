import AVFAudio
import Foundation
import os
import SpeechCore
import XCTest
@testable import MicCapture

final class AudioInputFormatPolicyTests: XCTestCase {
    func testAcceptsOnlyFinitePositiveRateWithAtLeastOneChannel() {
        XCTAssertTrue(AudioInputFormatPolicy.isUsable(
            sampleRate: 48_000,
            channelCount: 1))
        XCTAssertFalse(AudioInputFormatPolicy.isUsable(
            sampleRate: 0,
            channelCount: 1))
        XCTAssertFalse(AudioInputFormatPolicy.isUsable(
            sampleRate: 48_000,
            channelCount: 0))
        XCTAssertFalse(AudioInputFormatPolicy.isUsable(
            sampleRate: -.infinity,
            channelCount: 1))
        XCTAssertFalse(AudioInputFormatPolicy.isUsable(
            sampleRate: .nan,
            channelCount: 1))
    }

    func testInputTapObservesEachDeliveredHardwareFormatWithoutRequestingOne() throws {
        let builtInFormat = try XCTUnwrap(AVAudioFormat(
            standardFormatWithSampleRate: 48_000,
            channels: 1))
        let bluetoothFormat = try XCTUnwrap(AVAudioFormat(
            standardFormatWithSampleRate: 24_000,
            channels: 1))

        XCTAssertNil(AudioInputTapPolicy.requestedFormat)
        XCTAssertEqual(
            AudioInputTapPolicy.sourceSampleRate(for: builtInFormat),
            48_000)
        XCTAssertEqual(
            AudioInputTapPolicy.sourceSampleRate(for: bluetoothFormat),
            24_000)
    }
}

final class AudioRouteTransitionGateTests: XCTestCase {
    func testOnlyNewestRequestMayMutateTheActiveGraph() throws {
        var gate = AudioRouteTransitionGate()
        gate.activate()

        let stale = try XCTUnwrap(gate.request())
        let newest = try XCTUnwrap(gate.request())

        XCTAssertFalse(gate.admits(stale))
        XCTAssertTrue(gate.admits(newest))
    }

    func testStopInvalidatesDelayedRouteWork() throws {
        var gate = AudioRouteTransitionGate()
        gate.activate()
        let ticket = try XCTUnwrap(gate.request())

        gate.deactivate()

        XCTAssertFalse(gate.admits(ticket))
        XCTAssertNil(gate.request())
    }

    func testNewCaptureGenerationRejectsPriorTickets() throws {
        var gate = AudioRouteTransitionGate()
        gate.activate()
        let priorCapture = try XCTUnwrap(gate.request())

        gate.deactivate()
        gate.activate()
        let currentCapture = try XCTUnwrap(gate.request())

        XCTAssertFalse(gate.admits(priorCapture))
        XCTAssertTrue(gate.admits(currentCapture))
    }

    func testMarkFailedBlocksSubsequentRequestsUntilReactivated() throws {
        var gate = AudioRouteTransitionGate()
        gate.activate()
        let ticket = try XCTUnwrap(gate.request())

        gate.markFailed()

        XCTAssertTrue(gate.hasFailed)
        XCTAssertFalse(gate.admits(ticket))
        XCTAssertNil(gate.request())

        gate.activate()
        XCTAssertFalse(gate.hasFailed)
        XCTAssertNotNil(gate.request())
    }

    #if DEBUG
    func testRouteRestartExhaustingMaxRetriesFailsOnceAndIgnoresLaterRoutes() async {
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let failures = OSAllocatedUnfairLock(initialState: 0)
        let failedExpectation = expectation(description: "route failure reported once")
        let policy = MicrophoneSource.RestartPolicy(
            settleDelay: 0.002,
            retryDelay: 0.002,
            maximumRetries: 3,
            maximumRecoveryWindow: .seconds(5))
        let source = MicrophoneSource(
            restartPolicy: policy,
            rebuildEngine: {
                attempts.withLock { $0 += 1 }
                return false
            })
        source.setCaptureFailureHandler {
            let count = failures.withLock { value -> Int in
                value += 1
                return value
            }
            if count == 1 { failedExpectation.fulfill() }
        }
        source.beginSyntheticRouteRecoveryForTesting()
        source.triggerRouteChangeForTesting()

        await fulfillment(of: [failedExpectation], timeout: 2)
        // A later route change on the failed session must not schedule new retries.
        source.triggerRouteChangeForTesting()
        try? await Task.sleep(for: .milliseconds(30))

        XCTAssertEqual(attempts.withLock { $0 }, 4)
        XCTAssertEqual(failures.withLock { $0 }, 1)
        XCTAssertEqual(source.captureReport.failure, .routeUnavailable)
        XCTAssertEqual(source.captureReport.restartRetries, 3)
        await source.stop()
    }

    func testRouteRestartRecoversOnThirdAttemptWithoutReportingFailure() async {
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let failures = OSAllocatedUnfairLock(initialState: 0)
        let recoveredExpectation = expectation(description: "route recovered on attempt 3")
        let policy = MicrophoneSource.RestartPolicy(
            settleDelay: 0.002,
            retryDelay: 0.002,
            maximumRetries: 5,
            maximumRecoveryWindow: .seconds(5))
        let source = MicrophoneSource(
            restartPolicy: policy,
            rebuildEngine: {
                let count = attempts.withLock { value -> Int in
                    value += 1
                    return value
                }
                if count == 3 {
                    recoveredExpectation.fulfill()
                    return true
                }
                return false
            })
        source.setCaptureFailureHandler { failures.withLock { $0 += 1 } }
        source.beginSyntheticRouteRecoveryForTesting()
        source.triggerRouteChangeForTesting()

        await fulfillment(of: [recoveredExpectation], timeout: 2)
        try? await Task.sleep(for: .milliseconds(30))

        XCTAssertEqual(attempts.withLock { $0 }, 3)
        XCTAssertEqual(failures.withLock { $0 }, 0)
        XCTAssertNil(source.captureReport.failure)
        XCTAssertEqual(source.captureReport.restartRetries, 2)
        await source.stop()
    }

    func testRouteRestartStopsWhenRecoveryWindowExpires() async {
        let baseInstant = ContinuousClock.now
        let nowState = OSAllocatedUnfairLock(initialState: baseInstant)
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let failures = OSAllocatedUnfairLock(initialState: 0)
        let failedExpectation = expectation(description: "window expiry fails capture")
        let policy = MicrophoneSource.RestartPolicy(
            settleDelay: 0.002,
            retryDelay: 0.002,
            maximumRetries: 8,
            maximumRecoveryWindow: .seconds(5))
        let source = MicrophoneSource(
            restartPolicy: policy,
            now: { nowState.withLock { $0 } },
            rebuildEngine: {
                let count = attempts.withLock { value -> Int in
                    value += 1
                    return value
                }
                if count >= 2 {
                    nowState.withLock { $0 = baseInstant + .seconds(5) }
                }
                return false
            })
        source.setCaptureFailureHandler {
            let count = failures.withLock { value -> Int in
                value += 1
                return value
            }
            if count == 1 { failedExpectation.fulfill() }
        }
        source.beginSyntheticRouteRecoveryForTesting()
        source.triggerRouteChangeForTesting()

        await fulfillment(of: [failedExpectation], timeout: 2)
        try? await Task.sleep(for: .milliseconds(30))

        XCTAssertEqual(attempts.withLock { $0 }, 2)
        XCTAssertEqual(failures.withLock { $0 }, 1)
        XCTAssertEqual(source.captureReport.failure, .routeUnavailable)
        XCTAssertEqual(source.captureReport.restartRetries, 1)
        await source.stop()
    }

    func testRapidOscillatingRouteNotificationsStillFailWhenRecoveryWindowExpires() async {
        let baseInstant = ContinuousClock.now
        let nowState = OSAllocatedUnfairLock(initialState: baseInstant)
        let failures = OSAllocatedUnfairLock(initialState: 0)
        let failedExpectation = expectation(description: "oscillating notifications fail at window expiry")
        let policy = MicrophoneSource.RestartPolicy(
            settleDelay: 0.5,
            retryDelay: 0.5,
            maximumRetries: 8,
            maximumRecoveryWindow: .seconds(5))
        let source = MicrophoneSource(
            restartPolicy: policy,
            now: { nowState.withLock { $0 } },
            rebuildEngine: { false })
        source.setCaptureFailureHandler {
            let count = failures.withLock { value -> Int in
                value += 1
                return value
            }
            if count == 1 { failedExpectation.fulfill() }
        }
        source.beginSyntheticRouteRecoveryForTesting()
        source.triggerRouteChangeForTesting()
        // Advance clock past the window while sending another notification before settleDelay fires.
        nowState.withLock { $0 = baseInstant + .seconds(5) }
        source.triggerRouteChangeForTesting()

        await fulfillment(of: [failedExpectation], timeout: 2)
        XCTAssertEqual(failures.withLock { $0 }, 1)
        XCTAssertEqual(source.captureReport.failure, .routeUnavailable)
        await source.stop()
    }

    func testFlappingDeviceReturningSuccessWithoutAudioStillHitsRetryCap() async {
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let failures = OSAllocatedUnfairLock(initialState: 0)
        let failedExpectation = expectation(description: "flapping silent rebuilds eventually fail")
        let policy = MicrophoneSource.RestartPolicy(
            settleDelay: 0.002,
            retryDelay: 0.002,
            maximumRetries: 2,
            maximumRecoveryWindow: .seconds(5))
        let rebuilt = (0..<3).map { expectation(description: "rebuild \($0 + 1)") }
        let source = MicrophoneSource(
            restartPolicy: policy,
            rebuildEngine: {
                let count = attempts.withLock { value -> Int in
                    value += 1
                    return value
                }
                if count <= rebuilt.count { rebuilt[count - 1].fulfill() }
                return true
            })
        source.setCaptureFailureHandler {
            let count = failures.withLock { value -> Int in
                value += 1
                return value
            }
            if count == 1 { failedExpectation.fulfill() }
        }
        source.beginSyntheticRouteRecoveryForTesting()
        // Each trigger waits for its rebuild, so the next one always sees a started engine.
        for expected in rebuilt {
            source.triggerRouteChangeForTesting()
            await fulfillment(of: [expected], timeout: 2)
        }
        source.triggerRouteChangeForTesting()

        await fulfillment(of: [failedExpectation], timeout: 2)
        XCTAssertEqual(attempts.withLock { $0 }, 3)
        XCTAssertEqual(failures.withLock { $0 }, 1)
        XCTAssertEqual(source.captureReport.failure, .routeUnavailable)
        XCTAssertEqual(source.captureReport.restartRetries, 2)
        await source.stop()
    }

    func testRebuildThatStartsButNeverDeliversAudioFailsAfterTheWindow() async {
        let failedExpectation = expectation(description: "a silent rebuild fails")
        let policy = MicrophoneSource.RestartPolicy(
            settleDelay: 0.002,
            retryDelay: 0.002,
            maximumRetries: 8,
            maximumRecoveryWindow: .milliseconds(50))
        let source = MicrophoneSource(restartPolicy: policy, rebuildEngine: { true })
        source.setCaptureFailureHandler { failedExpectation.fulfill() }
        source.beginSyntheticRouteRecoveryForTesting()
        source.triggerRouteChangeForTesting()

        await fulfillment(of: [failedExpectation], timeout: 2)
        XCTAssertEqual(source.captureReport.failure, .routeUnavailable)
        XCTAssertNil(source.captureReport.restartRetries)
        await source.stop()
    }

    func testARouteChangeAfterTheWindowStillRebuildsWhenTheLastRebuildStarted() async {
        let baseInstant = ContinuousClock.now
        let nowState = OSAllocatedUnfairLock(initialState: baseInstant)
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let failures = OSAllocatedUnfairLock(initialState: 0)
        let started = expectation(description: "second rebuild starts the engine")
        let rebuiltAgain = expectation(description: "a later route change rebuilds again")
        let policy = MicrophoneSource.RestartPolicy(
            settleDelay: 0.002,
            retryDelay: 0.002,
            maximumRetries: 8,
            maximumRecoveryWindow: .seconds(5))
        let source = MicrophoneSource(
            restartPolicy: policy,
            now: { nowState.withLock { $0 } },
            rebuildEngine: {
                let count = attempts.withLock { value -> Int in
                    value += 1
                    return value
                }
                if count == 2 { started.fulfill() }
                if count == 3 { rebuiltAgain.fulfill() }
                return count >= 2
            })
        source.setCaptureFailureHandler { failures.withLock { $0 += 1 } }
        source.beginSyntheticRouteRecoveryForTesting()
        source.triggerRouteChangeForTesting()
        await fulfillment(of: [started], timeout: 2)

        // The device opens, then switches profile once more after the window has passed.
        nowState.withLock { $0 = baseInstant + .seconds(5) }
        source.triggerRouteChangeForTesting()
        await fulfillment(of: [rebuiltAgain], timeout: 2)

        XCTAssertEqual(failures.withLock { $0 }, 0)
        XCTAssertNil(source.captureReport.failure)
        await source.stop()
    }
    #endif
}


final class DownmixTests: XCTestCase {
    func testStereoBufferAveragesToMono() throws {
        let format = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: 2,
            interleaved: false
        ))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4))
        buffer.frameLength = 4
        let channels = try XCTUnwrap(buffer.floatChannelData)
        for frame in 0..<4 {
            channels[0][frame] = 1.0
            channels[1][frame] = 0.0
        }

        let mono = try Downmix.mono(from: buffer)
        XCTAssertEqual(mono.count, 4)
        for value in mono {
            XCTAssertEqual(value, 0.5, accuracy: 0.0001)
        }
    }
}

final class MicrophoneSourcePinnedDeviceTests: XCTestCase {
    func testWarmUpWithMissingPinnedDeviceDoesNotRecordFromTheDefaultInput() async throws {
        // Without a default input there is nothing to fall back to, so the test would prove nothing.
        try XCTSkipIf(AudioDeviceCatalog.defaultInputDeviceID() == nil, "Needs a default input device")
        let source = MicrophoneSource(deviceIdentifier: "secreteo-tests-missing-\(UUID().uuidString)")

        await source.warmUp()
        do {
            _ = try await source.start()
            XCTFail("Capture started on the default input instead of the pinned device")
        } catch AudioCaptureError.noInputDevice {
            // Expected.
        }
        await source.stop()
    }
}
