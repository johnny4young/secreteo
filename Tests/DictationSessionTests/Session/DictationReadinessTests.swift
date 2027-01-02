import MicCapture
import Foundation
import DictationKit
import LiveSpeech
import SpeechCore
import Synchronization
import XCTest

@testable import DictationSession

@MainActor
final class DictationReadinessTests: XCTestCase {
    // Harness preferences live in the argument domain every suite reads first; this restores it.
    override func setUp() async throws { _ = scratchSuite("dictation-readiness-domain") }

    func testDelayedFirstBufferDoesNotCountPreparationTowardMinimumCapture() async {
        for text in ["No borres estas notas", "Don’t delete these notes"] {
            for elapsed in [0.0, 0.74, 0.75] {
                let harness = ReadinessHarness(text: text)
                harness.controller.toggle(using: harness.dependencies)
                let opened = await eventually { harness.engineStarted }
                XCTAssertTrue(opened)

                // Opening the stream is not evidence that its device supplied audio.
                // Empty callbacks before the first PCM must not start that clock either.
                harness.now += 10
                await harness.microphone.emit(samples: [])
                let emptyConsumed = await eventuallyAsync { await harness.microphone.pulls >= 2 }
                XCTAssertTrue(emptyConsumed)
                harness.now += 10
                await harness.microphone.emit(samples: [0.1, -0.1])
                let partial = await eventually { harness.controller.partialText == text }
                XCTAssertTrue(partial)
                harness.now += elapsed
                harness.controller.toggle(using: harness.dependencies)
                let finished = await eventually { harness.finishes == 1 }
                XCTAssertTrue(finished)
                XCTAssertEqual(
                    harness.insertions, elapsed < 0.75 ? [] : [text],
                    "Only time after the first real PCM may admit delivery (\(elapsed)s)")
                harness.controller.cancel()
            }
        }
    }

    func testHeldTriggersDeliverShortUtterancesAndEliminateHotkeyDeadZone() async {
        let start = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(
            DictationCapturePolicy.finishDecision(
                captureStartedAt: start, now: start.addingTimeInterval(0.24), isHeld: true),
            .cancel)
        XCTAssertEqual(
            DictationCapturePolicy.finishDecision(
                captureStartedAt: start, now: start.addingTimeInterval(0.25), isHeld: true),
            .stopAfterTail)
        XCTAssertEqual(
            DictationCapturePolicy.finishDecision(
                captureStartedAt: start, now: start.addingTimeInterval(0.74), isHeld: false),
            .cancel)

        // Held push-to-talk (0.35 s) and held hotkey past holdThreshold (0.55 s) both deliver.
        for elapsed in [0.05, 0.35, 0.55] {
            let harness = ReadinessHarness(text: "Sí")
            let pressTime = Date(timeIntervalSince1970: 2_000)
            harness.now = pressTime.timeIntervalSince1970
            if elapsed == 0.55 {
                harness.controller.handleHotkeyPress(using: harness.dependencies, at: pressTime)
            } else {
                harness.controller.toggle(using: harness.dependencies)
            }
            let opened = await eventually { harness.engineStarted }
            XCTAssertTrue(opened)
            await harness.microphone.emit(samples: [0.1, -0.1])
            let partial = await eventually { harness.controller.partialText == "Sí" }
            XCTAssertTrue(partial)
            harness.now += elapsed
            if elapsed == 0.55 {
                harness.controller.handleHotkeyRelease(at: pressTime.addingTimeInterval(elapsed))
            } else {
                harness.controller.finishAndInsert(isHeld: true)
            }
            let finished = await eventually { harness.finishes == 1 }
            XCTAssertTrue(finished)
            XCTAssertEqual(
                harness.insertions, elapsed < DictationCapturePolicy.minimumHoldCapture ? [] : ["Sí"],
                "Held trigger at \(elapsed)s")
            harness.controller.cancel()
        }
    }

    func testAMousePressThatEndsATapStartedDictationKeepsTheTapMinimum() async {
        for owned in [false, true] {
            let harness = ReadinessHarness(text: "Sí")
            let start = { harness.controller.toggle(using: harness.dependencies) }
            if owned { harness.controller.handleMouse(.press, start: start) } else { start() }
            let opened = await eventually { harness.engineStarted }
            XCTAssertTrue(opened)
            await harness.microphone.emit(samples: [0.1, -0.1])
            let partial = await eventually { harness.controller.partialText == "Sí" }
            XCTAssertTrue(partial)
            harness.now += 0.4
            harness.controller.handleMouse(owned ? .release : .press, start: start)
            let finished = await eventually { harness.finishes == 1 }
            XCTAssertTrue(finished)
            XCTAssertEqual(harness.insertions, owned ? ["Sí"] : [], owned ? "held button" : "press during a tap")
            harness.controller.cancel()
        }
    }

    func testFinishWithoutFirstBufferCancelsImmediatelyInsteadOfAddingTail() async {
        let harness = ReadinessHarness(text: "No audio, no delivery")
        harness.controller.toggle(using: harness.dependencies)
        let opened = await eventually { harness.engineStarted }
        XCTAssertTrue(opened)
        harness.now += 10
        harness.controller.toggle(using: harness.dependencies)
        XCTAssertEqual(harness.controller.phase, .idle)
        let finished = await eventually { harness.finishes == 1 }
        XCTAssertTrue(finished)
        XCTAssertTrue(harness.insertions.isEmpty)
        XCTAssertEqual(harness.stopTails, 0)
        harness.controller.cancel()
    }

    func testTheLiveStopTailIsARealSleepThatStopsOnCancel() async throws {
        let feature = try DictationFeature(
            usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: scratchDefaults())
        let wait = DictationSessionDependencies.live(services: feature, beginCapture: { {} }).waitForStopTail
        let start = ContinuousClock.now
        try await wait(.milliseconds(30))
        XCTAssertGreaterThanOrEqual(ContinuousClock.now - start, .milliseconds(30))
        let pending = Task { @MainActor in try await wait(.seconds(30)) }
        pending.cancel()
        do {
            try await pending.value
            XCTFail("A cancelled tail must not run to its end")
        } catch is CancellationError {}
    }

    func testFixtureSessionsSkipTheStopTailAndRoutingKeepsTheSessionsTail() async throws {
        let feature = try DictationFeature(
            usesTemporaryStore: true, arguments: ["-use-temp-store", "-seed-dictation"], defaults: scratchDefaults())
        let start = ContinuousClock.now
        try await feature.makeDictationSessionDependencies().waitForStopTail(.seconds(30))
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(5))

        var base = feature.makeDictationSessionDependencies()
        let requested = Mutex<[Duration]>([])
        base.waitForStopTail = { tail in requested.withLock { $0.append(tail) } }
        let holder = UUID()
        feature.practice.show(holder, isKey: true)
        defer { feature.practice.hide(holder) }
        try await feature.practice.route(base, appIsActive: true).waitForStopTail(.milliseconds(1))
        try await feature.selectionRewrite.instructionDependencies(base).waitForStopTail(.milliseconds(2))
        XCTAssertEqual(requested.withLock { $0 }, [.milliseconds(1), .milliseconds(2)])
    }

    func testCancelledCaptureKeepsRuntimeUntilNativeStopCompletes() async {
        let harness = ReadinessHarness(text: "Cleanup is still active")
        await harness.microphone.holdStop()
        harness.controller.toggle(using: harness.dependencies)
        let opened = await eventually { harness.engineStarted }
        XCTAssertTrue(opened)
        await harness.microphone.emit(samples: [0.1])
        let partial = await eventually { harness.controller.partialText == harness.text }
        XCTAssertTrue(partial)
        harness.controller.cancel()
        let stopping = await eventuallyAsync { await harness.microphone.stopCalls > 0 }
        XCTAssertTrue(stopping)
        // Drain the actor/consumer turns without releasing the native operation.
        // This is an ownership assertion, not a performance deadline.
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(harness.finishes, 0, "Native cleanup still owns the model lease")
        XCTAssertTrue(harness.insertions.isEmpty)
        await harness.microphone.releaseStop()
        let finished = await eventually { harness.finishes == 1 }
        XCTAssertTrue(finished)
        XCTAssertEqual(harness.controller.phase, .idle)
    }

    func testFixtureRecoverySurvivesFreshDependenciesForEachMenuInvocation() async throws {
        for scenario in ["-seed-dictation-microphone-denied", "-seed-dictation-microphone-no-audio"] {
            let feature = try DictationFeature(
                usesTemporaryStore: true, arguments: ["-use-temp-store", "-seed-dictation", scenario],
                defaults: scratchDefaults())
            let controller = feature.controller
            var first = admittedDependencies(feature)
            first.waitForFirstBufferDeadline = {}
            controller.toggle(using: first)
            let failed = await eventually {
                if case .failed = controller.phase { return true }
                return false
            }
            XCTAssertTrue(failed)
            controller.cancel()
            // The feature builds new dependencies on every menu or shortcut call.
            // Recovery state belongs to its one fixture, not that short-lived value.
            controller.toggle(using: admittedDependencies(feature))
            let recovered = await eventually { controller.partialText == "No borres estas notas." }
            XCTAssertTrue(recovered, scenario)
            XCTAssertEqual(controller.phase, .listening)
            controller.cancel()
        }
    }

    func testMicrophoneDenialDoesNotConstructSourceOrLoadRuntime() async {
        let harness = ReadinessHarness(text: "No permission, no capture")
        var dependencies = harness.dependencies
        dependencies.authorizeMicrophone = { false }
        harness.controller.toggle(using: dependencies)
        let rejected = await eventually {
            if case .failed = harness.controller.phase { return true }
            return false
        }
        XCTAssertTrue(rejected)
        XCTAssertEqual(harness.sourceCreations, 0)
        XCTAssertEqual(harness.runtimeLoads, 0)
        XCTAssertFalse(harness.controller.isActive)
        XCTAssertTrue(harness.insertions.isEmpty)
        harness.controller.cancel()
    }

    func testMissingDeviceFailsBeforeTranscriptionAndReleasesItsRuntime() async {
        let harness = ReadinessHarness(text: "The selected microphone disappeared")
        await harness.microphone.failOpening()
        harness.controller.toggle(using: harness.dependencies)
        let rejected = await eventually {
            if case .failed = harness.controller.phase { return true }
            return false
        }
        XCTAssertTrue(rejected)
        let cleaned = await eventually { harness.finishes == 1 }
        XCTAssertTrue(cleaned)
        XCTAssertFalse(harness.engineStarted)
        XCTAssertTrue(harness.insertions.isEmpty)
        XCTAssertEqual(harness.controller.phase, .failed(
            L10n.text("No microphone is available. Choose an input in Dictation settings and try again.")))
        harness.controller.cancel()
    }

    func testRejectedDeviceAsksToCheckTheMicrophone() async {
        let harness = ReadinessHarness(text: "macOS refused the selected microphone")
        await harness.microphone.failOpening(with: .coreAudioError(operation: "select input device", status: -50))
        harness.controller.toggle(using: harness.dependencies)
        let rejected = await eventually {
            if case .failed = harness.controller.phase { return true }
            return false
        }
        XCTAssertTrue(rejected)
        XCTAssertEqual(harness.controller.phase, .failed(
            L10n.text("No microphone audio arrived. Check the microphone in Dictation settings and try again.")))
        harness.controller.cancel()
    }

    func testLatePermissionAfterCancellationNeverConstructsMicrophone() async {
        let harness = ReadinessHarness(text: "No delayed side effects")
        let permission = ReadinessSignal()
        var dependencies = harness.dependencies
        dependencies.authorizeMicrophone = { await permission.wait(); return true }
        harness.controller.toggle(using: dependencies)
        let requested = await eventuallyAsync { await permission.started }
        XCTAssertTrue(requested)
        XCTAssertEqual(harness.controller.phase, .preparing)
        XCTAssertTrue(harness.controller.isActive)
        harness.controller.cancel()
        await permission.release()
        let returned = await eventuallyAsync { await permission.returned }
        XCTAssertTrue(returned)
        XCTAssertEqual(harness.sourceCreations, 0)
        XCTAssertEqual(harness.runtimeLoads, 0)
        XCTAssertTrue(harness.insertions.isEmpty)
    }

    func testFirstBufferDeadlineCoversWarmUpAndStreamOpeningWithoutEarlyLeaseRelease() async {
        for holdWarmUp in [true, false] {
            let harness = ReadinessHarness(text: "Native preparation did not finish")
            let nativePreparation = ReadinessSignal()
            let deadline = ReadinessSignal()
            var dependencies = harness.dependencies
            if holdWarmUp {
                dependencies.makeMicrophone = { [microphone = harness.microphone] in
                    .init(source: microphone, warmUp: { await nativePreparation.wait() })
                }
            } else {
                await harness.microphone.holdStart(until: nativePreparation)
            }
            dependencies.waitForFirstBufferDeadline = { await deadline.wait() }
            harness.controller.toggle(using: dependencies)
            let preparing = await eventuallyAsync {
                let inputStarted = await nativePreparation.started
                let deadlineStarted = await deadline.started
                return inputStarted && deadlineStarted
            }
            XCTAssertTrue(preparing)
            await deadline.release()
            let rejected = await eventually {
                if case .failed = harness.controller.phase { return true }
                return false
            }
            XCTAssertTrue(rejected)
            XCTAssertEqual(harness.finishes, 0, "The underlying native operation is still owned")
            await nativePreparation.release()
            let cleaned = await eventually { harness.finishes == 1 }
            XCTAssertTrue(cleaned)
            XCTAssertFalse(harness.engineStarted)
            XCTAssertTrue(harness.insertions.isEmpty)
            harness.controller.cancel()
        }
    }

    func testEmptyBuffersDoNotCancelDeadlineButSilentPCMDoes() async {
        for samples: [Float] in [[], [0, 0, 0]] {
            let harness = ReadinessHarness(text: "Silence is valid PCM")
            let deadline = ReadinessSignal()
            var dependencies = harness.dependencies
            dependencies.waitForFirstBufferDeadline = { await deadline.wait() }
            harness.controller.toggle(using: dependencies)
            let opened = await eventually { harness.engineStarted }
            XCTAssertTrue(opened)
            await harness.microphone.emit(samples: samples)
            let drained = await eventuallyAsync { await harness.microphone.pulls >= 2 }
            XCTAssertTrue(drained)
            await deadline.release()
            if samples.isEmpty {
                let rejected = await eventually {
                    if case .failed = harness.controller.phase { return true }
                    return false
                }
                XCTAssertTrue(rejected)
                XCTAssertEqual(harness.observedChunks, 0)
            } else {
                let consumed = await eventually { harness.observedChunks == 1 }
                XCTAssertTrue(consumed)
                XCTAssertEqual(harness.controller.phase, .preparing, "Silence disarms the deadline but is not listening yet")
                XCTAssertEqual(harness.observedChunks, 1)
            }
            harness.controller.cancel()
            let cleaned = await eventually { harness.finishes == 1 }
            XCTAssertTrue(cleaned)
            XCTAssertTrue(harness.insertions.isEmpty)
        }
    }

    func testAReleaseWhilePreparingStopsAndASecondPressKeepsTheWords() async {
        let harness = ReadinessHarness(text: "Said in the stop tail")
        harness.controller.toggle(using: harness.dependencies)
        let opened = await eventually { harness.engineStarted }
        XCTAssertTrue(opened)
        await harness.microphone.emit(samples: [0, 0, 0])
        let consumed = await eventually { harness.observedChunks == 1 }
        XCTAssertTrue(consumed)
        XCTAssertEqual(harness.controller.phase, .preparing)
        await harness.microphone.holdStop()
        harness.now += 1
        harness.controller.finishAndInsert()
        XCTAssertEqual(harness.controller.phase, .listening, "A stopping session is no longer preparing")
        let stopping = await eventuallyAsync { await harness.microphone.stopCalls == 1 }
        XCTAssertTrue(stopping)
        harness.controller.toggle(using: harness.dependencies)
        XCTAssertEqual(harness.controller.phase, .listening, "A second press during the stop must not cancel")
        await harness.microphone.releaseStop()
        let delivered = await eventually { harness.insertions == ["Said in the stop tail"] }
        XCTAssertTrue(delivered)
        harness.controller.cancel()
    }

    func testEarlyStreamTerminationBeforeFirstPCMFailsAtTheController() async {
        for text in ["No borres estas notas", "Don’t delete these notes"] {
            for throwsError in [false, true] {
                for hasEmptyCallback in [false, true] {
                    let harness = ReadinessHarness(text: text)
                    harness.controller.toggle(using: harness.dependencies)
                    let opened = await eventually { harness.engineStarted }
                    XCTAssertTrue(opened)
                    if hasEmptyCallback {
                        await harness.microphone.emit(samples: [])
                        let emptyConsumed = await eventuallyAsync { await harness.microphone.pulls >= 2 }
                        XCTAssertTrue(emptyConsumed)
                    }
                    if throwsError {
                        await harness.microphone.failStream()
                    } else {
                        await harness.microphone.endStream()
                    }
                    let rejected = await eventually {
                        harness.controller.phase == .failed(L10n.text(
                            "No microphone audio arrived. Check the microphone in Dictation settings and try again."))
                    }
                    XCTAssertTrue(rejected, "Early stream termination must not complete an empty dictation")
                    let cleaned = await eventually { harness.finishes == 1 }
                    XCTAssertTrue(cleaned)
                    XCTAssertEqual(harness.observedChunks, 0)
                    XCTAssertTrue(harness.insertions.isEmpty)
                    harness.controller.cancel()
                }
            }
        }
    }

    func testInvalidPCMBeforeOrAfterPartialNeverReachesEngineOrInsertion() async {
        let invalid: [([Float], Double, AudioChannel)] = [
            ([.nan], 16_000, .microphone), ([.infinity], 16_000, .microphone),
            ([0.1], 0, .microphone), ([0.1], .nan, .microphone), ([0.1], 16_000, .system)
        ]
        for withPartial in [false, true] {
            for (samples, rate, channel) in invalid {
                let harness = ReadinessHarness(text: "No borres — Don’t delete")
                harness.controller.toggle(using: harness.dependencies)
                let opened = await eventually { harness.engineStarted }
                XCTAssertTrue(opened)
                if withPartial {
                    await harness.microphone.emit(samples: [0.1])
                    let partial = await eventually { harness.controller.partialText == harness.text }
                    XCTAssertTrue(partial)
                }
                await harness.microphone.emit(samples: samples, sampleRate: rate, channel: channel)
                let rejected = await eventually {
                    if case .failed = harness.controller.phase { return true }
                    return false
                }
                XCTAssertTrue(rejected)
                let cleaned = await eventually { harness.finishes == 1 }
                XCTAssertTrue(cleaned)
                XCTAssertEqual(harness.observedChunks, withPartial ? 1 : 0)
                XCTAssertTrue(harness.insertions.isEmpty)
                harness.controller.cancel()
            }
        }
    }

    func testLiveMicrophoneAdapterUsesSelectedUIDOrVisibleNonDestructiveFallback() async {
        let defaults = scratchDefaults("microphone-selection")
        addTeardownBlock { Self.forgetInputPreference() }
        for (stored, expected, fallback) in [
            (nil, nil, false), ("", nil, false), ("default", nil, false),
            ("USB-Café", "USB-Café", false), ("missing", nil, true)
        ] as [(String?, String?, Bool)] {
            defaults.setVolatileDomain(stored.map { ["preferredInputUID": $0] } ?? [:],
                                       forName: UserDefaults.argumentDomain)
            var selected: [String?] = []
            let input = DictationSessionDependencies.liveMicrophone(
                defaults: defaults, isAvailable: { $0 == "USB-Café" }, systemInput: { SystemInput() }, makeSource: {
                    selected.append($0)
                    return .init(source: ReadinessMicrophone(), warmUp: {})
                })
            XCTAssertEqual(selected, [expected])
            XCTAssertEqual(input.usesSystemFallback, fallback)
            XCTAssertEqual(defaults.object(forKey: "preferredInputUID") as? String, stored)
        }
    }

    func testABluetoothDefaultGivesWayToTheMacsOwnMicrophone() async {
        let defaults = scratchDefaults("microphone-bluetooth")
        addTeardownBlock { Self.forgetInputPreference() }
        let headset = SystemInput(defaultTransport: .bluetooth, builtInIdentifier: "BuiltIn", transport: { _ in .builtIn })
        let cases: [(String, String?, SystemInput, String?, Bool, Bool)] = [
            ("headset default", nil, headset, "BuiltIn", true, false),
            ("chosen headset stays", "AirPods", headset, "AirPods", false, false),
            ("missing choice falls back", "missing", headset, "BuiltIn", true, true),
            ("no built-in microphone", nil, SystemInput(defaultTransport: .bluetooth), nil, false, false),
            ("wired default", nil, SystemInput(defaultTransport: .usb, builtInIdentifier: "BuiltIn"), nil, false, false)
        ]
        for (name, stored, system, expected, replaced, fallback) in cases {
            defaults.setVolatileDomain(stored.map { ["preferredInputUID": $0] } ?? [:],
                                       forName: UserDefaults.argumentDomain)
            var selected: [String?] = []
            let input = DictationSessionDependencies.liveMicrophone(
                defaults: defaults, isAvailable: { $0 == "AirPods" }, systemInput: { system }, makeSource: {
                    selected.append($0)
                    return .init(source: ReadinessMicrophone(), warmUp: {})
                })
            XCTAssertEqual(selected, [expected], name)
            XCTAssertEqual(input.replacesBluetooth, replaced, name)
            XCTAssertEqual(input.usesSystemFallback, fallback, name)
            XCTAssertEqual(input.notice?.contains("Mac's microphone"), fallback ? replaced : nil, name)
        }
    }

    func testOnlyAnOpenLaptopLidLendsTheBuiltInMicrophone() {
        XCTAssertTrue(SystemInput.laptopLidIsOpen(false))
        XCTAssertFalse(SystemInput.laptopLidIsOpen(true), "closed lid")
        XCTAssertFalse(SystemInput.laptopLidIsOpen(nil), "desktop line-in")
    }

    func testCorruptInputDefaultsDoNotBecomeDeviceIdentifiers() async {
        let defaults = scratchDefaults("microphone-malformed")
        // The argument domain is process-wide, so a later composition would read the corrupt value.
        addTeardownBlock { Self.forgetInputPreference() }
        for malformed: Any in [true, -1, 1.5, ["USB-Café"], ["uid": "USB-Café"]] {
            defaults.setVolatileDomain(["preferredInputUID": malformed], forName: UserDefaults.argumentDomain)
            var lookups = 0
            var creations = 0
            let input = DictationSessionDependencies.liveMicrophone(
                defaults: defaults, isAvailable: { _ in lookups += 1; return false }, systemInput: { SystemInput() },
                makeSource: { identifier in
                    creations += 1
                    XCTAssertNil(identifier)
                    return .init(source: ReadinessMicrophone(), warmUp: {})
                })
            XCTAssertEqual(lookups, 0)
            XCTAssertEqual(creations, 1)
            XCTAssertFalse(input.usesSystemFallback)
            XCTAssertNotNil(defaults.object(forKey: "preferredInputUID"))
        }
    }

    func testLiveCompositionReadsTheInjectedAudioPreference() async throws {
        let defaults = scratchDefaults()
        defaults.set("secreteo-missing-input-\(UUID().uuidString)", forKey: MicrophoneInputSelection.preferenceKey)
        let feature = try DictationFeature(usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: defaults)
        let input = DictationSessionDependencies.live(services: feature, beginCapture: { {} }).makeMicrophone()
        XCTAssertTrue(input.usesSystemFallback, "dictation must resolve the composition's own Audio preference")
    }

    private func scratchDefaults() -> UserDefaults { scratchDefaults("dictation-readiness-composition") }

    private func admittedDependencies(_ feature: DictationFeature) -> DictationSessionDependencies {
        var dependencies = feature.makeDictationSessionDependencies()
        dependencies.admission = .open
        return dependencies
    }

    private nonisolated static func forgetInputPreference() {
        let defaults = UserDefaults.standard
        var domain = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        domain.removeValue(forKey: MicrophoneInputSelection.preferenceKey)
        defaults.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
    }

    private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
        return await TestPolling.until(condition)
    }

    private func eventuallyAsync(_ condition: () async -> Bool) async -> Bool {
        return await TestPolling.untilAsync(condition)
    }
}

@MainActor
private final class ReadinessHarness {
    let controller = DictationController(presentsPanel: false)
    let microphone = ReadinessMicrophone()
    private let suite = ScratchDefaults("dictation-readiness")
    var defaults: UserDefaults { suite.defaults }
    let text: String
    var now: TimeInterval = 1_000
    var engineStarted = false
    var sourceCreations = 0
    var runtimeLoads = 0
    var observedChunks = 0
    var finishes = 0
    var insertions: [String] = []
    var stopTails = 0

    init(text: String) {
        self.text = text
        defaults.setVolatileDomain([
            DictationController.fillerFilterKey: false
        ], forName: UserDefaults.argumentDomain)
    }

    deinit { suite.remove() }

    var dependencies: DictationSessionDependencies {
        DictationSessionDependencies(
            authorizeMicrophone: { true },
            makeMicrophone: { [weak self, microphone] in
                self?.sourceCreations += 1
                return .init(source: microphone, warmUp: {})
            },
            acquireRuntime: { [weak self] in
                guard let self else { throw CancellationError() }
                runtimeLoads += 1
                return LiveTranscriptionRuntime(engine: ReadinessEngine(
                    text: self.text,
                    onStart: { [weak self] in self?.engineStarted = true },
                    onChunk: { [weak self] in self?.observedChunks += 1 }
                )) { [weak self] in self?.finishes += 1 }
            },
            canInsert: { true },
            captureDestination: { [weak self] in
                CapturedDictationDestination(name: "Disposable receiver", canRetry: true) { [weak self] text in
                    self?.insertions.append(text)
                    return .dispatched
                }
            },
            copyText: { _ in false },
            defaults: defaults, now: { [weak self] in
                Date(timeIntervalSince1970: self?.now ?? 0)
            }, frameLag: { _ in .zero },
            waitForStopTail: { [weak self] tail in
                self?.stopTails += 1
                try await DictationUITestFixture.immediateStopTail(tail)
            },
            admission: DictationAdmission.open,
            beginCapture: { {} })
    }
}

private actor ReadinessMicrophone: AudioCaptureSource {
    nonisolated let channel = AudioChannel.microphone
    private var queued: [AudioChunk] = []
    private var waiting: CheckedContinuation<AudioChunk?, Error>?
    private var ended = false
    private var streamFailure = false
    private(set) var pulls = 0
    private var stopHeld = false
    private var stopWaiters: [CheckedContinuation<Void, Never>] = []
    private(set) var stopCalls = 0
    private var startGate: ReadinessSignal?
    private var openingError: AudioCaptureError?

    func failOpening(with error: AudioCaptureError = .noInputDevice) { openingError = error }

    nonisolated func setMuted(_ value: Bool) {}

    func holdStart(until signal: ReadinessSignal) { startGate = signal }

    func start() async throws -> AsyncThrowingStream<AudioChunk, Error> {
        if let startGate { await startGate.wait() }
        if let openingError { throw openingError }
        return AsyncThrowingStream(unfolding: { try await self.next() })
    }

    private func next() async throws -> AudioChunk? {
        pulls += 1
        if !queued.isEmpty { return queued.removeFirst() }
        if streamFailure { throw AudioCaptureError.noInputDevice }
        if ended { return nil }
        return try await withCheckedThrowingContinuation { waiting = $0 }
    }

    func endStream() {
        ended = true
        waiting?.resume(returning: nil)
        waiting = nil
    }

    func failStream() {
        streamFailure = true
        waiting?.resume(throwing: AudioCaptureError.noInputDevice)
        waiting = nil
    }

    func emit(samples: [Float], sampleRate: Double = 16_000, channel: AudioChannel = .microphone) {
        guard !ended else { return }
        let chunk = AudioChunk(channel: channel, samples: samples, sampleRate: sampleRate, timestamp: 0)
        if let waiting {
            self.waiting = nil
            waiting.resume(returning: chunk)
        } else {
            queued.append(chunk)
        }
    }

    func holdStop() { stopHeld = true }

    func releaseStop() {
        stopHeld = false
        let waiters = stopWaiters
        stopWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    func stop() async {
        stopCalls += 1
        ended = true
        waiting?.resume(returning: nil)
        waiting = nil
        if stopHeld { await withCheckedContinuation { stopWaiters.append($0) } }
    }
}

private struct ReadinessEngine: TranscriptionEngine {
    let text: String
    let onStart: @MainActor @Sendable () -> Void
    let onChunk: @MainActor @Sendable () -> Void
    let descriptor = EngineDescriptor(
        id: "readiness", displayName: "Readiness fixture", realTimeFactor: 0,
        runsOnDevice: true, approximateMemoryMB: 0)

    func transcribe(
        _ audio: AsyncStream<AudioChunk>, hints: TranscriptionHints
    ) -> AsyncThrowingStream<TranscriptSegment, Error> {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: TranscriptSegment.self)
        let task = Task {
            await onStart()
            for await chunk in audio {
                await onChunk()
                guard !chunk.samples.isEmpty else { continue }
                continuation.yield(TranscriptSegment(
                    meetingID: hints.meetingID!, channel: .microphone,
                    text: text, startTime: 0, endTime: 1))
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }
}

private actor ReadinessSignal {
    private(set) var started = false
    private(set) var returned = false
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false

    func wait() async {
        started = true
        if !released { await withCheckedContinuation { continuation = $0 } }
        returned = true
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}
