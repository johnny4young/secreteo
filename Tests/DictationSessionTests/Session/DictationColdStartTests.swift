import MicCapture
import Foundation
import DictationKit
import LiveSpeech
import SpeechCore
import XCTest

@testable import DictationSession

@MainActor
final class DictationColdStartTests: XCTestCase {
    func testSpeechDuringColdLoadIsDeliveredOnceTheRuntimeArrives() async {
        for text in ["No borres estas notas", "Don’t delete these notes"] {
            let cold = ColdHarness(text: text)
            cold.harness.controller.toggle(using: cold.dependencies)
            let listening = await eventually { cold.harness.controller.phase == .listening }
            XCTAssertTrue(listening, "First PCM opens listening before the model is ready")
            XCTAssertTrue(cold.harness.controller.isLoadingModel)
            XCTAssertEqual(cold.harness.loads, 0)
            await cold.harness.microphone.send(chunk(seconds: 1))
            cold.harness.now = cold.harness.now.addingTimeInterval(1)
            cold.harness.controller.toggle(using: cold.dependencies)
            let stopped = await eventuallyAsync { await cold.harness.microphone.stops > 0 }
            XCTAssertTrue(stopped, "Stop after the tail does not wait for the model")
            XCTAssertTrue(cold.harness.insertions.isEmpty)

            cold.gate.release()
            let delivered = await eventually { cold.harness.insertions == [text] }
            XCTAssertTrue(delivered)
            let finished = await eventually { cold.harness.finishes == 1 }
            XCTAssertTrue(finished)
            XCTAssertFalse(cold.harness.controller.isLoadingModel)
        }
    }

    func testAPauseWhileTheModelLoadsNeverEndsATapStartedDictation() async {
        for text in ["No borres estas notas", "Don’t delete these notes"] {
            let cold = ColdHarness(text: text)
            var reportPause: (@Sendable () -> Void)?
            var dependencies = cold.dependencies
            dependencies.makePauseDetector = { onPause in
                reportPause = onPause
                return nil
            }
            cold.harness.controller.toggle(using: dependencies)
            let listening = await eventually { cold.harness.controller.phase == .listening }
            XCTAssertTrue(listening)
            XCTAssertTrue(cold.harness.controller.isLoadingModel)
            cold.harness.now = cold.harness.now.addingTimeInterval(3)
            reportPause?()
            // Longer than a wrongful finish takes with the harness's immediate tail.
            try? await Task.sleep(for: .milliseconds(100))
            XCTAssertTrue(cold.harness.controller.isActive, "the load is not a pause")
            let stops = await cold.harness.microphone.stops
            XCTAssertEqual(stops, 0)

            cold.gate.release()
            let ready = await eventually { !cold.harness.controller.isLoadingModel }
            XCTAssertTrue(ready)
            reportPause?()
            let delivered = await eventually { cold.harness.insertions == [text] }
            XCTAssertTrue(delivered, "once the model is ready a pause ends the dictation")
        }
    }

    func testThePauseClockStartsWhenTheModelIsReady() async {
        let cold = ColdHarness(text: "Send the report.")
        var detector: DictationPauseDetector?
        var dependencies = cold.dependencies
        dependencies.makePauseDetector = { onPause in
            let made = DictationPauseDetector(pause: 1.5, load: { { _ in nil } }, onPause: onPause)
            detector = made
            return made
        }
        defer { cold.harness.controller.cancel() }
        cold.harness.controller.toggle(using: dependencies)
        let listening = await eventually { cold.harness.controller.phase == .listening }
        XCTAssertTrue(listening)
        XCTAssertEqual(detector?.isArmed, false, "no pause clock while the model loads")
        cold.gate.release()
        let armed = await eventually { detector?.isArmed == true }
        XCTAssertTrue(armed, "the pause clock starts once the model is ready")
    }

    func testHeldHotkeyReleasedDuringColdLoadDeliversInsteadOfCancelling() async {
        let cold = ColdHarness(text: "Hold to talk survives a cold model")
        let pressed = cold.harness.now
        cold.harness.controller.handleHotkeyPress(using: cold.dependencies, at: pressed)
        let listening = await eventually { cold.harness.controller.phase == .listening }
        XCTAssertTrue(listening)
        cold.harness.now = cold.harness.now.addingTimeInterval(DictationCapturePolicy.minimumCapture)
        cold.harness.controller.handleHotkeyRelease(at: pressed.addingTimeInterval(1))
        XCTAssertTrue(cold.harness.controller.isActive, "Release during the load is a finish, not a cancel")
        cold.gate.release()
        let delivered = await eventually { cold.harness.insertions == [cold.harness.text] }
        XCTAssertTrue(delivered)
    }

    func testAMicrophoneLostDuringTheLoadIsNotBlamedOnTheModel() async {
        let cold = ColdHarness(text: "Never inserted")
        defer { cold.harness.controller.cancel() }
        cold.harness.controller.toggle(using: cold.dependencies)
        let listening = await eventually { cold.harness.controller.phase == .listening }
        XCTAssertTrue(listening)
        XCTAssertTrue(cold.harness.controller.isLoadingModel)
        await cold.harness.microphone.signalFailure(.routeUnavailable)
        let failed = await eventually {
            cold.harness.controller.phase == .failed(DictationMicrophoneReadiness.Failure.interrupted.message)
        }
        XCTAssertTrue(failed)
        cold.gate.release()
    }

    func testBacklogLimitBoundsAudioHeldForTheModel() async {
        let limit = Int(DictationRelayPolicy.backlogLimit)
        for (pendingSeconds, delivers) in [(limit - 2, true), (limit + 1, false)] {
            let cold = ColdHarness(text: "Bounded pre-roll")
            cold.harness.controller.toggle(using: cold.dependencies)
            let listening = await eventually { cold.harness.controller.phase == .listening }
            XCTAssertTrue(listening)
            for _ in 0..<pendingSeconds {
                await cold.harness.microphone.send(chunk(seconds: 1))
            }
            if delivers {
                let handled = await eventually { cold.harness.controller.micLevel > 0.2 }
                XCTAssertTrue(handled)
                cold.harness.now = cold.harness.now.addingTimeInterval(1)
                cold.harness.controller.toggle(using: cold.dependencies)
                cold.gate.release()
                let delivered = await eventually { cold.harness.insertions == ["Bounded pre-roll"] }
                XCTAssertTrue(delivered, "\(pendingSeconds) s stays within the limit")
            } else {
                let failed = await eventually {
                    cold.harness.controller.phase == .failed(L10n.text(
                        "The speech model took too long to load. Nothing was inserted. Try again in a moment."))
                }
                XCTAssertTrue(failed, "\(pendingSeconds) s exceeds the limit")
                cold.gate.release()
                let finished = await eventually { cold.harness.finishes == 1 }
                XCTAssertTrue(finished, "The late lease is still finished")
                XCTAssertTrue(cold.harness.insertions.isEmpty)
            }
            cold.harness.controller.cancel()
        }
    }

    func testRuntimeFailureAfterMicrophoneOpenedStopsCapture() async {
        let harness = DictationControllerHarness(text: "Never typed")
        let gate = PreparationGate()
        var dependencies = harness.dependencies
        dependencies.acquireRuntime = {
            await gate.wait()
            throw ColdStartFailure.modelUnavailable
        }
        harness.controller.toggle(using: dependencies)
        let listening = await eventually { harness.controller.phase == .listening }
        XCTAssertTrue(listening)
        gate.release()
        let failed = await eventually {
            harness.controller.phase == .failed(LiveSpeechFailureMessage.dictation(ColdStartFailure.modelUnavailable))
        }
        XCTAssertTrue(failed)
        let stops = await harness.microphone.stops
        XCTAssertGreaterThan(stops, 0)
        XCTAssertTrue(harness.insertions.isEmpty)
        XCTAssertEqual(harness.finishes, 0)
    }

    func testStartCuePlaysBeforeTheMicrophoneAndStopAtTheRealStop() async {
        let harness = DictationControllerHarness(text: "Cues")
        var cues: [DictationSoundCue] = []
        var dependencies = harness.dependencies
        dependencies.playCue = { cues.append($0) }
        harness.controller.toggle(using: dependencies)
        XCTAssertEqual(cues, [.start], "Start sounds on the accepted press, before the microphone opens")
        let starts = await harness.microphone.starts
        XCTAssertEqual(starts, 0, "The cue can never be captured")
        let listening = await eventually { harness.controller.phase == .listening }
        XCTAssertTrue(listening)
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: dependencies)
        let delivered = await eventually { harness.insertions == ["Cues"] }
        XCTAssertTrue(delivered)
        XCTAssertEqual(cues, [.start, .stop])

        cues = []
        harness.controller.toggle(using: dependencies)
        let relistening = await eventually { harness.controller.phase == .listening }
        XCTAssertTrue(relistening)
        harness.controller.cancel()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(cues, [.start], "Cancel closes silently")
    }

    func testShortcutRecoversImmediatelyAfterLoadTimeoutEvenWhileStalledLoadRuns() async {
        let stalledGate = PreparationGate()
        let harness = DictationControllerHarness(text: "Recovered")
        var working = false
        var attempt = 0
        var dependencies = harness.dependencies
        dependencies.admission = DictationAdmission(
            acquire: { _ in
                guard !working else { return .failure(.busy) }
                working = true
                return .success(DictationLease(finishWork: { working = false }))
            },
            isEligible: { true })
        let baseLoad = dependencies.acquireRuntime
        dependencies.acquireRuntime = {
            attempt += 1
            if attempt == 1 {
                await stalledGate.wait()
            }
            return try await baseLoad()
        }

        harness.controller.toggle(using: dependencies)
        let listening = await eventually { harness.controller.phase == .listening }
        XCTAssertTrue(listening)
        for _ in 0...Int(DictationRelayPolicy.backlogLimit) {
            await harness.microphone.send(chunk(seconds: 1))
        }
        let timedOut = await eventually {
            harness.controller.phase == .failed(L10n.text(
                "The speech model took too long to load. Nothing was inserted. Try again in a moment."))
        }
        XCTAssertTrue(timedOut)

        // The session lease must already be free BEFORE the stalled loader ever returns.
        let leaseFreed = await eventually { !working }
        XCTAssertTrue(leaseFreed, "A stalled loader must not hold the capture lease after timeout")

        harness.controller.toggle(using: dependencies)
        let restarted = await eventually { harness.controller.phase == .listening }
        XCTAssertTrue(restarted, "Pressing the shortcut again immediately starts a fresh dictation")
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: dependencies)
        let delivered = await eventually { harness.insertions == ["Recovered"] }
        XCTAssertTrue(delivered)

        // Releasing the original stalled loader still retires its late runtime cleanly.
        stalledGate.release()
        let bothFinished = await eventually { harness.finishes == 2 }
        XCTAssertTrue(bothFinished)
    }

    func testMixedHardwareBufferSizesGetTheFullBacklogWindow() async {
        // One 100 ms callback at 48 kHz arrives split into 4096 + 704 frames.
        let pair = [4_096, 704].map {
            AudioChunk(channel: .microphone, samples: [Float](repeating: 0.1, count: $0),
                       sampleRate: 48_000, timestamp: 0)
        }
        let chunks = (0..<300).flatMap { _ in pair }
        var backlog = DictationRelayPolicy.Backlog()
        for (index, chunk) in chunks.enumerated() {
            XCTAssertTrue(backlog.admits(queued(index + 1), chunk: chunk))
        }
        XCTAssertFalse(backlog.admits(queued(601), chunk: pair[0]), "30 s are already queued")
        // The model took everything but the newest chunk.
        XCTAssertTrue(backlog.admits(queued(2), chunk: pair[0]))
    }

    func testSoundsAreOffAndAlwaysReadyPrewarmsByDefault() async {
        let suite = ScratchDefaults("dictation-cues")
        defer { suite.remove() }
        let defaults = suite.defaults
        XCTAssertFalse(defaults.bool(forKey: DictationSoundCue.defaultsKey))
        XCTAssertEqual(DictationModelMemory.current(in: defaults), .alwaysReady)
        XCTAssertTrue(DictationPrewarmPolicy.shouldWarm(.init(
            dictationEnabled: true, profile: DictationModelMemory.current(in: defaults),
            engine: .parakeet, pressureLevel: .normal, lowPowerMode: false,
            temporaryStore: false)))
    }

    func testPrewarmRunsOnlyWhenEveryConditionAllowsIt() async {
        let allowed = DictationPrewarmPolicy.Conditions(
            dictationEnabled: true, profile: .alwaysReady, engine: .parakeet,
            pressureLevel: .normal, lowPowerMode: false, temporaryStore: false)
        XCTAssertTrue(DictationPrewarmPolicy.shouldWarm(allowed))
        XCTAssertTrue(DictationPrewarmPolicy.shouldWarmDetector(allowed))
        var ultra = allowed
        ultra.engine = .parakeetUltra
        XCTAssertTrue(DictationPrewarmPolicy.shouldWarm(ultra), "the selected Ultra checkpoint warms too")
        var appleSpeech = allowed
        appleSpeech.engine = .appleSpeech
        XCTAssertFalse(DictationPrewarmPolicy.shouldWarm(appleSpeech))
        XCTAssertTrue(DictationPrewarmPolicy.shouldWarmDetector(appleSpeech), "Apple Speech still warms Silero VAD")
        let blocked: [(String, (inout DictationPrewarmPolicy.Conditions) -> Void)] = [
            ("dictation off", { $0.dictationEnabled = false }),
            ("balanced", { $0.profile = .balanced }),
            ("lightweight", { $0.profile = .lightweight }),
            ("apple speech", { $0.engine = .appleSpeech }),
            ("warning pressure", { $0.pressureLevel = .warning }),
            ("critical pressure", { $0.pressureLevel = .critical }),
            ("low power", { $0.lowPowerMode = true }),
            ("temporary store", { $0.temporaryStore = true })
        ]
        for (name, change) in blocked {
            var conditions = allowed
            change(&conditions)
            XCTAssertFalse(DictationPrewarmPolicy.shouldWarm(conditions), name)
        }
    }

    func testPolishRunsWhileListeningOnlyOnAMacWithRoomForIt() async {
        let floor = DictationModelMemory.liveCapturePolishFloorBytes
        let allowed = DictationPrewarmPolicy.Conditions(
            dictationEnabled: true, profile: .balanced, engine: .appleSpeech,
            pressureLevel: .normal, lowPowerMode: false, temporaryStore: false)
        XCTAssertTrue(DictationPrewarmPolicy.mayPolishLive(allowed, physicalMemory: floor))
        XCTAssertFalse(DictationPrewarmPolicy.mayPolishLive(allowed, physicalMemory: floor - 1))
        let blocked: [(String, (inout DictationPrewarmPolicy.Conditions) -> Void)] = [
            ("dictation off", { $0.dictationEnabled = false }),
            ("lightweight", { $0.profile = .lightweight }),
            ("warning pressure", { $0.pressureLevel = .warning }),
            ("critical pressure", { $0.pressureLevel = .critical }),
            ("low power", { $0.lowPowerMode = true }),
            ("temporary store", { $0.temporaryStore = true })
        ]
        for (name, change) in blocked {
            var conditions = allowed
            change(&conditions)
            XCTAssertFalse(DictationPrewarmPolicy.mayPolishLive(conditions, physicalMemory: floor), name)
        }
    }

    func testCompilingAtLaunchIgnoresThePrewarmChoiceButNotTheMac() async {
        let allowed = DictationPrewarmPolicy.Conditions(
            dictationEnabled: true, profile: .lightweight, engine: .parakeetUltra,
            pressureLevel: .normal, lowPowerMode: false, temporaryStore: false)
        XCTAssertTrue(DictationPrewarmPolicy.shouldCompile(allowed))
        let blocked: [(String, (inout DictationPrewarmPolicy.Conditions) -> Void)] = [
            ("dictation off", { $0.dictationEnabled = false }),
            ("apple speech", { $0.engine = .appleSpeech }),
            ("pressure", { $0.pressureLevel = .warning }),
            ("low power", { $0.lowPowerMode = true }),
            ("temporary store", { $0.temporaryStore = true })
        ]
        for (name, change) in blocked {
            var conditions = allowed
            change(&conditions)
            XCTAssertFalse(DictationPrewarmPolicy.shouldCompile(conditions), name)
        }
    }

    func testRelayPolicyMeasuresQueuedAudioTime() async {
        let limit = DictationRelayPolicy.backlogLimit
        let second = chunk(seconds: 1)
        var backlog = DictationRelayPolicy.Backlog()
        for count in 1...Int(limit) {
            XCTAssertTrue(backlog.admits(queued(count), chunk: second))
        }
        XCTAssertFalse(backlog.admits(queued(Int(limit) + 1), chunk: second))
        XCTAssertTrue(backlog.admits(queued(0), chunk: second), "a waiting consumer leaves nothing queued")
        XCTAssertFalse(backlog.admits(.dropped(second), chunk: second))
        XCTAssertFalse(backlog.admits(.terminated, chunk: second))
        let evicted = chunk(seconds: 0.5)
        XCTAssertEqual(DictationRelayPolicy.lostFrames(.dropped(evicted), chunk: second), 8_000)
        XCTAssertEqual(DictationRelayPolicy.lostFrames(.enqueued(remaining: 0), chunk: second), second.samples.count)
        XCTAssertNil(DictationRelayPolicy.lostFrames(.terminated, chunk: second))
        // Small hardware buffers reach the 30 s time bound before the chunk backstop.
        XCTAssertLessThanOrEqual(Int(limit * 48_000 / 128), DictationRelayPolicy.capacity)
    }

    private func queued(_ count: Int) -> AsyncStream<AudioChunk>.Continuation.YieldResult {
        .enqueued(remaining: DictationRelayPolicy.capacity - count)
    }

    private func chunk(seconds: Double) -> AudioChunk {
        AudioChunk(
            channel: .microphone, samples: [Float](repeating: 0.25, count: Int(16_000 * seconds)),
            sampleRate: 16_000, timestamp: 0)
    }

    private func eventually(_ condition: @escaping @MainActor () -> Bool) async -> Bool {
        return await TestPolling.until(condition)
    }

    private func eventuallyAsync(_ condition: @escaping @MainActor () async -> Bool) async -> Bool {
        return await TestPolling.untilAsync(condition)
    }
}

/// A controller harness whose model stays cold until the test releases it.
@MainActor
private final class ColdHarness {
    let harness: DictationControllerHarness
    let gate = PreparationGate()
    let dependencies: DictationSessionDependencies

    init(text: String) {
        harness = DictationControllerHarness(text: text)
        var dependencies = harness.dependencies
        let load = dependencies.acquireRuntime
        let gate = gate
        dependencies.acquireRuntime = {
            await gate.wait()
            return try await load()
        }
        self.dependencies = dependencies
    }
}

private enum ColdStartFailure: LocalizedError {
    case modelUnavailable

    var errorDescription: String? { "Model unavailable" }
}
