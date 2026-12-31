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

#if DEBUG
final class MicrophoneSourcePinnedDeviceTests: XCTestCase {
    private struct EventLog: Equatable {
        var events: [String] = []
        var applyCalls: [(identifier: String, required: Bool)] = []
        var isRunning = false
        var hasUsableFormat = true

        static func == (lhs: EventLog, rhs: EventLog) -> Bool {
            lhs.events == rhs.events && lhs.isRunning == rhs.isRunning && lhs.hasUsableFormat == rhs.hasUsableFormat
        }
    }

    private func makeSource(
        deviceIdentifier: String?,
        state: OSAllocatedUnfairLock<EventLog>,
        restartPolicy: MicrophoneSource.RestartPolicy = .production,
        applyBehavior: @escaping @Sendable (_ identifier: String, _ required: Bool) throws -> Void
    ) -> MicrophoneSource {
        let control = MicrophoneSource.DeviceControl(
            applyPinnedDevice: { identifier, required in
                state.withLock {
                    $0.events.append("apply(\(required))")
                    $0.applyCalls.append((identifier, required))
                }
                try applyBehavior(identifier, required)
            },
            isEngineRunning: { state.withLock { $0.isRunning } },
            hasUsableFormat: { state.withLock { $0.hasUsableFormat } },
            prepareEngine: { state.withLock { $0.events.append("prepare") } },
            startEngine: {
                state.withLock {
                    $0.events.append("start")
                    $0.isRunning = true
                }
            },
            stopEngine: {
                state.withLock {
                    $0.events.append("stop")
                    $0.isRunning = false
                }
            },
            installTap: { state.withLock { $0.events.append("installTap") } },
            installObserver: { state.withLock { $0.events.append("installObserver") } }
        )
        return MicrophoneSource(
            deviceIdentifier: deviceIdentifier,
            restartPolicy: restartPolicy,
            deviceControl: control
        )
    }

    func testWarmUpWithMissingPinnedDeviceDoesNotStartDefaultAndStartThrowsNoInputDevice() async {
        let state = OSAllocatedUnfairLock(initialState: EventLog())
        let source = makeSource(deviceIdentifier: "missing-mic", state: state) { _, _ in
            throw AudioCaptureError.noInputDevice
        }

        await source.warmUp()
        let afterWarmUp = state.withLock { $0 }
        XCTAssertEqual(afterWarmUp.events, ["apply(true)"])
        XCTAssertEqual(afterWarmUp.applyCalls.first?.identifier, "missing-mic")
        XCTAssertFalse(afterWarmUp.isRunning)

        do {
            _ = try await source.start()
            XCTFail("Expected AudioCaptureError.noInputDevice")
        } catch AudioCaptureError.noInputDevice {
            // Expected.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let afterStart = state.withLock { $0 }
        XCTAssertEqual(afterStart.events, ["apply(true)", "apply(true)"])
        XCTAssertFalse(afterStart.isRunning)
        await source.stop()
    }

    func testWarmUpWithCoreAudioSelectionFailureDoesNotStartDefaultAndStartThrowsCoreAudioError() async {
        let state = OSAllocatedUnfairLock(initialState: EventLog())
        let source = makeSource(deviceIdentifier: "usb-mic", state: state) { _, _ in
            throw AudioCaptureError.coreAudioError(operation: "select input device 'USB Mic'", status: -50)
        }

        await source.warmUp()
        let afterWarmUp = state.withLock { $0 }
        XCTAssertEqual(afterWarmUp.events, ["apply(true)"])
        XCTAssertFalse(afterWarmUp.isRunning)

        do {
            _ = try await source.start()
            XCTFail("Expected AudioCaptureError.coreAudioError")
        } catch AudioCaptureError.coreAudioError(_, let status) {
            XCTAssertEqual(status, -50)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let afterStart = state.withLock { $0 }
        XCTAssertEqual(afterStart.events, ["apply(true)", "apply(true)"])
        XCTAssertFalse(afterStart.isRunning)
        await source.stop()
    }

    func testStartRejectsAlreadyRunningEngineWhenPinnedDeviceWasNeverApplied() async throws {
        // Subcase A: pinned device is missing when engine is already running.
        let failingState = OSAllocatedUnfairLock(initialState: EventLog(isRunning: true))
        let failingSource = makeSource(deviceIdentifier: "usb-mic", state: failingState) { _, _ in
            throw AudioCaptureError.noInputDevice
        }
        do {
            _ = try await failingSource.start()
            XCTFail("Expected AudioCaptureError.noInputDevice")
        } catch AudioCaptureError.noInputDevice {
            // Expected.
        }
        let afterFail = failingState.withLock { $0 }
        XCTAssertEqual(afterFail.events, ["stop", "apply(true)"])
        XCTAssertFalse(afterFail.isRunning)
        await failingSource.stop()

        // Subcase B: pinned device is available when engine is already running.
        let recoveringState = OSAllocatedUnfairLock(initialState: EventLog(isRunning: true))
        let recoveringSource = makeSource(deviceIdentifier: "usb-mic", state: recoveringState) { _, _ in }
        let recoveringStream = try await recoveringSource.start()
        let afterRecover = recoveringState.withLock { $0 }
        XCTAssertEqual(
            afterRecover.events,
            ["stop", "apply(true)", "installTap", "prepare", "start", "installObserver"]
        )
        XCTAssertTrue(afterRecover.isRunning)
        await recoveringSource.stop()
        withExtendedLifetime(recoveringStream) {}
    }

    func testWarmUpRecoversIfPinnedDeviceAppearsBeforeStart() async throws {
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let state = OSAllocatedUnfairLock(initialState: EventLog())
        let source = makeSource(deviceIdentifier: "usb-mic", state: state) { _, _ in
            let count = attempts.withLock { value -> Int in
                value += 1
                return value
            }
            if count == 1 { throw AudioCaptureError.noInputDevice }
        }

        await source.warmUp()
        XCTAssertFalse(state.withLock { $0.isRunning })
        XCTAssertEqual(state.withLock { $0.events }, ["apply(true)"])

        let stream = try await source.start()
        let afterStart = state.withLock { $0 }
        XCTAssertEqual(
            afterStart.events,
            ["apply(true)", "apply(true)", "installTap", "prepare", "start", "installObserver"]
        )
        XCTAssertTrue(afterStart.isRunning)
        await source.stop()
        withExtendedLifetime(stream) {}
    }

    func testWarmUpSuccessUsesWarmEngineWithoutReapplyingOrRestarting() async throws {
        let state = OSAllocatedUnfairLock(initialState: EventLog())
        let source = makeSource(deviceIdentifier: "usb-mic", state: state) { _, _ in }

        await source.warmUp()
        let stream = try await source.start()
        let log = state.withLock { $0 }
        XCTAssertEqual(log.events, ["apply(true)", "prepare", "start", "installTap", "installObserver"])
        XCTAssertEqual(log.applyCalls.count, 1)
        XCTAssertTrue(log.isRunning)
        await source.stop()
        withExtendedLifetime(stream) {}
    }

    func testWarmUpSuccessFollowedByStoppedEngineReappliesPinnedDevice() async throws {
        let state = OSAllocatedUnfairLock(initialState: EventLog())
        let source = makeSource(deviceIdentifier: "usb-mic", state: state) { _, _ in }

        await source.warmUp()
        // Simulate hardware disconnect stopping the engine between warmUp and start.
        state.withLock { $0.isRunning = false }

        let stream = try await source.start()
        let log = state.withLock { $0 }
        XCTAssertEqual(
            log.events,
            ["apply(true)", "prepare", "start", "apply(true)", "installTap", "prepare", "start", "installObserver"]
        )
        XCTAssertEqual(log.applyCalls.count, 2)
        XCTAssertTrue(log.isRunning)
        await source.stop()
        withExtendedLifetime(stream) {}
    }

    func testSystemDefaultWarmUpNeverCallsApplyPinnedDevice() async throws {
        let state = OSAllocatedUnfairLock(initialState: EventLog())
        let source = makeSource(deviceIdentifier: nil, state: state) { _, _ in
            XCTFail("applyPinnedDevice must not be called for system default input")
        }

        await source.warmUp()
        let stream = try await source.start()
        let log = state.withLock { $0 }
        XCTAssertEqual(log.events, ["prepare", "start", "installTap", "installObserver"])
        XCTAssertTrue(log.applyCalls.isEmpty)
        XCTAssertTrue(log.isRunning)
        await source.stop()
        withExtendedLifetime(stream) {}
    }

    func testMidRecordingRouteRestartKeepsNonRequiredFallback() async throws {
        let state = OSAllocatedUnfairLock(initialState: EventLog())
        let rebuilt = expectation(description: "route restart observer installed")
        let policy = MicrophoneSource.RestartPolicy(
            settleDelay: 0.002,
            retryDelay: 0.002,
            maximumRetries: 2,
            maximumRecoveryWindow: .seconds(5)
        )
        let observerCount = OSAllocatedUnfairLock(initialState: 0)
        let control = MicrophoneSource.DeviceControl(
            applyPinnedDevice: { identifier, required in
                state.withLock {
                    $0.events.append("apply(\(required))")
                    $0.applyCalls.append((identifier, required))
                }
                if required {
                    let count = state.withLock { $0.applyCalls.count }
                    if count > 1 { throw AudioCaptureError.noInputDevice }
                }
            },
            isEngineRunning: { state.withLock { $0.isRunning } },
            hasUsableFormat: { state.withLock { $0.hasUsableFormat } },
            prepareEngine: { state.withLock { $0.events.append("prepare") } },
            startEngine: {
                state.withLock {
                    $0.events.append("start")
                    $0.isRunning = true
                }
            },
            stopEngine: {
                state.withLock {
                    $0.events.append("stop")
                    $0.isRunning = false
                }
            },
            installTap: { state.withLock { $0.events.append("installTap") } },
            installObserver: {
                state.withLock { $0.events.append("installObserver") }
                let count = observerCount.withLock { value -> Int in
                    value += 1
                    return value
                }
                if count == 2 { rebuilt.fulfill() }
            }
        )
        let source = MicrophoneSource(
            deviceIdentifier: "usb-mic",
            restartPolicy: policy,
            deviceControl: control
        )

        await source.warmUp()
        let stream = try await source.start()
        source.triggerRouteChangeForTesting()
        await fulfillment(of: [rebuilt], timeout: 2)

        let log = state.withLock { $0 }
        XCTAssertEqual(log.applyCalls.map(\.required), [true, false])
        XCTAssertNil(source.captureReport.failure)
        await source.stop()
        withExtendedLifetime(stream) {}
    }
}
#endif
