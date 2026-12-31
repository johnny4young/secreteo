import DictationKit
import Foundation
import LiveSpeech
import SpeechCore
import XCTest

@testable import DictationSession

@MainActor
final class DictateTextIntentTests: XCTestCase {
    // Harness preferences live in the argument domain every suite reads first; this restores it.
    override func setUp() async throws { _ = scratchSuite("dictate-text") }

    func testItIsNotReplayedAfterASlowLaunch() async {
        let previous = SecreteoAppIntentBridge.textDictationHandler
        defer { SecreteoAppIntentBridge.textDictationHandler = previous }
        SecreteoAppIntentBridge.textDictationHandler = nil
        do {
            _ = try await DictateTextIntent().perform()
            XCTFail("nobody listening yet")
        } catch {
            XCTAssertEqual(error as? SecreteoDictationIntentError, .notReady)
        }
    }

    func testItRefusesWithoutTouchingWhatDictationHolds() {
        let harness = DictationControllerHarness(text: "Send the report.")
        let controller = harness.controller
        func preflight(_ refusal: DictationAdmissionRefusal? = nil) -> SecreteoAppIntentBridge.DictationRequestOutcome {
            var dependencies = harness.dependencies
            if let refusal {
                dependencies.admission = DictationAdmission(acquire: { _ in .failure(refusal) }, isEligible: { false })
            }
            return controller.preflightTextDictationIntent(using: dependencies)
        }
        XCTAssertEqual(preflight(), .accepted)
        XCTAssertEqual(preflight(.notOwner), .notOwner)
        XCTAssertEqual(preflight(.dictationOff), .dictationOff)

        controller.phase = .delivering
        XCTAssertEqual(preflight(), .busy)
        controller.phase = .recovery(.ownershipChanged)
        controller.recoveryText = "Saved recovery."
        XCTAssertEqual(preflight(), .busy)
        XCTAssertEqual(controller.recoveryText, "Saved recovery.")
        controller.phase = .idle
        controller.recoveryText = ""
        controller.isRetryingDelivery = true
        XCTAssertEqual(preflight(), .busy)
        controller.isRetryingDelivery = false
    }

    func testItRefusesWhileARewriteWaitsForItsInstruction() async throws {
        let defaults = scratchDefaults("DictateTextIntentTests-rewrite")
        defaults.set(true, forKey: DictationController.defaultsKey)
        let feature = try DictationFeature(usesTemporaryStore: true, arguments: [], defaults: defaults)
        feature.selectionRewrite.start(using: SelectionRewriteController.Dependencies(
            admission: .open,
            capture: {
                .success(CapturedSelection(
                    text: "Selected line.", applicationName: "Notes", revalidate: { nil },
                    destination: CapturedDictationDestination(name: "Notes", canRetry: false) { _ in .verified }))
            },
            polish: { _, _, _ in .kept(.failed) },
            recipes: { [] },
            protectedTerms: { [] },
            copyText: { _ in true }))
        defer { feature.selectionRewrite.cancel() }
        let choosing = await TestPolling.until { feature.selectionRewrite.capturesInstruction }
        XCTAssertTrue(choosing)
        await assertFails(Task { try await feature.performTextDictationIntent() }, with: .busy)
    }

    func testAPauseEndsItEvenWithAutoStopOff() throws {
        let defaults = scratchDefaults("DictateTextIntentTests-pause")
        defaults.set(false, forKey: DictationAutoStop.defaultsKey)
        let feature = try DictationFeature(usesTemporaryStore: true, arguments: [], defaults: defaults)
        XCTAssertNotNil(feature.textDictationDependencies().makePauseDetector({}))
    }

    /// Ownership or a permission can change between the preflight and the start.
    func testARefusedStartAnswersTheShortcutWithoutAPanel() async {
        let cases: [(DictationAdmissionRefusal, SecreteoDictationIntentError)] = [
            (.notOwner, .notOwner), (.unavailable(.notReady("accessibility")), .unavailable),
            (.unavailable(.notReady("microphone")), .unavailable)
        ]
        for (refusal, expected) in cases {
            let harness = DictationControllerHarness(text: "Ignored.")
            var dependencies = harness.dependencies
            dependencies.admission = DictationAdmission(acquire: { _ in .failure(refusal) }, isEligible: { true })
            await assertFails(dictate(harness, using: dependencies), with: expected)
            XCTAssertEqual(harness.loads, 0)
            XCTAssertEqual(harness.controller.phase, .idle)
        }
    }

    func testItReturnsCleanTextAndLeavesNothingBehind() async throws {
        let harness = DictationControllerHarness(text: "um send the report to sekretio via foo bar please")
        harness.set("Secreteo", forKey: DictationController.vocabularyKey)
        harness.set(
            DictationTextRules.encode([DictationReplacement(trigger: "foo bar", replacement: "BazQux")]),
            forKey: DictationController.replacementsKey)
        harness.set(true, forKey: DictationController.fillerFilterKey)
        harness.set(true, forKey: SpaceMuteSetting.defaultsKey)
        harness.controller.lastText.remember("Untouched.")

        var sideEffects: [String] = []
        var dependencies = harness.dependencies
        dependencies.canInsert = { sideEffects.append("accessibility"); return false }
        dependencies.beginHistory = { sideEffects.append("history"); return nil }
        dependencies.recordStats = { _ in sideEffects.append("stats") }
        dependencies.copyText = { _ in sideEffects.append("copy"); return true }
        dependencies.makeSpaceMuteMonitor = { _ in sideEffects.append("space"); return nil }

        let task = dictate(harness, using: dependencies)
        await heard(harness)
        XCTAssertFalse(harness.controller.canChangeTextMode)
        harness.controller.finishAndInsert()

        let result = try await task.value
        XCTAssertTrue(result.contains("Secreteo"), result)
        XCTAssertTrue(result.contains("BazQux"), result)
        XCTAssertFalse(result.lowercased().contains("um "), result)
        XCTAssertEqual(sideEffects, [])
        XCTAssertTrue(harness.insertions.isEmpty)
        XCTAssertFalse(harness.controller.spaceMute.unavailable)
        assertCleanIdle(harness)
    }

    func testEveryWayItEndsAnswersTheShortcut() async {
        typealias Case = (
            name: String, text: String, error: SecreteoDictationIntentError,
            prepare: (inout DictationSessionDependencies) -> Void, end: (DictationController) -> Void)
        let finish: (DictationController) -> Void = { $0.finishAndInsert() }
        let cases: [Case] = [
            ("empty", "", .noSpeech, { _ in }, finish),
            ("speech gate", "Ghost words.", .noSpeech, {
                $0.makeSpeechGate = { DictationSpeechGate { { _ in false } } }
            }, finish),
            ("cancel", "Draft.", .cancelled, { _ in }, { $0.cancel() }),
            ("sleep with no words", "", .cancelled, { _ in }, { $0.lastText.onSystemSleep?() }),
            ("failure with no words", "", .failed("boom"), { _ in }, {
                $0.failSession(id: $0.activeSessionID!, message: "boom", keepsWords: true)
            })
        ]
        for item in cases {
            let harness = DictationControllerHarness(text: item.text)
            harness.controller.lastText.remember("Untouched.")
            var dependencies = harness.dependencies
            item.prepare(&dependencies)
            let task = dictate(harness, using: dependencies)
            await heard(harness)
            item.end(harness.controller)
            await assertFails(task, with: item.error, item.name)
            assertCleanIdle(harness, item.name)
        }
    }

    func testLosingOwnershipKeepsTheWordsInRecovery() async {
        for checksBeforeLoss in [0, 1] {
            var checks = 0
            let harness = DictationControllerHarness(text: "Long talk.")
            defer { harness.controller.cancel() }
            var dependencies = harness.dependencies
            dependencies.admission = DictationAdmission(
                acquire: { _ in
                    .success(DictationLease(revalidate: { checks += 1; return checks <= checksBeforeLoss }))
                },
                isEligible: { true })
            let task = dictate(harness, using: dependencies)
            await heard(harness)
            harness.controller.finishAndInsert()
            await assertFails(task, with: .notOwner)
            XCTAssertEqual(harness.controller.phase, .recovery(.ownershipChanged))
            XCTAssertEqual(harness.controller.recoveryText, "Long talk.")
            XCTAssertTrue(harness.insertions.isEmpty)
        }
    }

    func testAHandoffKeepsTheWordsInRecovery() async {
        let harness = DictationControllerHarness(text: "Long talk.")
        defer { harness.controller.cancel() }
        var dependencies = harness.dependencies
        dependencies.handoffGrace = .milliseconds(20)
        let task = dictate(harness, using: dependencies)
        await heard(harness)
        harness.controller.ownershipIntentSeen()
        await assertFails(task, with: .notOwner)
        XCTAssertEqual(harness.controller.recoveryText, "Long talk.")
    }

    func testAMicrophoneFailureOrSleepKeepsTheWordsInRecovery() async {
        let interrupted = DictationMicrophoneReadiness.Failure.interrupted.message
        let cases: [(String, SecreteoDictationIntentError, @MainActor (DictationControllerHarness) async -> Void)] = [
            ("failure", .failed(interrupted), { await $0.microphone.signalFailure(.sourceFailed) }),
            ("sleep", .cancelled, { $0.controller.lastText.onSystemSleep?() })
        ]
        for (name, error, end) in cases {
            let harness = DictationControllerHarness(text: "Long talk.")
            defer { harness.controller.cancel() }
            let task = dictate(harness)
            await heard(harness)
            await end(harness)
            await assertFails(task, with: error, name)
            assertKeepsWords(harness, message: interrupted, name)
        }
    }

    func testAFailureSaysItsReason() {
        XCTAssertEqual(
            String(localized: SecreteoDictationIntentError.failed("The microphone stopped.").localizedStringResource),
            "The microphone stopped.")
    }

    func testCancellingTheShortcutCancelsOnlyItsOwnSession() async {
        let harness = DictationControllerHarness(text: "Long talk.")
        let task = dictate(harness)
        await heard(harness)
        task.cancel()
        await assertFails(task, with: .cancelled)
        XCTAssertEqual(harness.controller.phase, .idle)

        let replaced = DictationControllerHarness(text: "Replacement.")
        defer { replaced.controller.cancel() }
        let stale = dictate(replaced)
        await heard(replaced)
        let replacement = replace(replaced)
        stale.cancel()
        await assertFails(stale, with: .cancelled)
        XCTAssertEqual(replaced.controller.activeSessionID, replacement)
    }

    func testTheDictationShortcutFinishesItOrCancelsItWhilePreparing() async throws {
        let harness = DictationControllerHarness(text: "Hello world.")
        let task = dictate(harness)
        await heard(harness)
        XCTAssertEqual(harness.controller.performIntent(.toggle, using: harness.dependencies), .accepted)
        let text = try await task.value
        XCTAssertEqual(text, "Hello world.")

        let gate = PreparationGate()
        let preparing = DictationControllerHarness(text: "Never heard.")
        var dependencies = preparing.dependencies
        dependencies.authorizeMicrophone = { await gate.wait(); return true }
        let cancelled = dictate(preparing, using: dependencies)
        let started = await TestPolling.until { gate.started }
        XCTAssertTrue(started)
        XCTAssertEqual(preparing.controller.performIntent(.toggle, using: dependencies), .accepted)
        gate.release()
        await assertFails(cancelled, with: .cancelled)
    }

    func testTheNoSpeechDeadlineWaitsForTheModel() async {
        let model = PreparationGate()
        let deadline = PreparationGate()
        let harness = DictationControllerHarness(text: "")
        var dependencies = harness.dependencies
        let acquire = dependencies.acquireRuntime
        dependencies.acquireRuntime = { await model.wait(); return try await acquire() }
        let task = dictate(harness, using: dependencies, session: DictateTextIntentSession(
            waitForNoSpeech: { _ in await deadline.wait() }))
        let loading = await TestPolling.until { model.started && harness.controller.phase == .listening }
        XCTAssertTrue(loading)
        for _ in 0..<5 { await Task.yield() }
        XCTAssertFalse(deadline.started)
        model.release()
        let armed = await TestPolling.until { deadline.started }
        XCTAssertTrue(armed)
        harness.now += 1
        deadline.release()
        await assertFails(task, with: .noSpeech)
        XCTAssertEqual(harness.controller.phase, .idle)
    }

    func testTheNoSpeechDeadlineWaitsForAVoiceWithoutCaptionsYet() async throws {
        let deadline = DeadlineSteps()
        let harness = DictationControllerHarness(text: "")
        var dependencies = harness.dependencies
        dependencies.acquireRuntime = { LiveTranscriptionRuntime(engine: LateCaptionEngine(), lane: nil) {} }
        dependencies.makePauseDetector = { onPause in
            DictationPauseDetector(pause: 60, load: { { _ in .speech } }, onPause: onPause)
        }
        let task = dictate(harness, using: dependencies, session: DictateTextIntentSession(
            waitForNoSpeech: { _ in await deadline.wait() }))
        await heard(harness)
        let voice = await TestPolling.until { harness.controller.analysis.pause?.heardSpeech == true }
        XCTAssertTrue(voice)
        await deadline.expire()
        XCTAssertNil(harness.controller.stopTask)
        harness.controller.finishAndInsert()
        let text = try await task.value
        XCTAssertEqual(text, "All of it.")
        deadline.finish()
    }

    func testANoisePreviewDoesNotHoldTheNoSpeechDeadline() async {
        for noise in [".", "DDDDD"] {
            let deadline = DeadlineSteps()
            let harness = DictationControllerHarness(text: "")
            var dependencies = harness.dependencies
            dependencies.acquireRuntime = {
                LiveTranscriptionRuntime(engine: PreviewEngine(preview: noise), lane: nil) {}
            }
            let task = dictate(harness, using: dependencies, session: DictateTextIntentSession(
                waitForNoSpeech: { _ in await deadline.wait() }))
            let shown = await TestPolling.until { harness.controller.partialText == noise }
            XCTAssertTrue(shown, noise)
            harness.now += 1
            await deadline.expire(waitsAgain: false)
            await assertFails(task, with: .noSpeech, noise)
        }
    }

    func testPreparingDoesNotShortenTheCaptureLimit() async throws {
        let model = PreparationGate()
        let limit = DeadlineSteps()
        let harness = DictationControllerHarness(text: "Long talk.")
        var dependencies = harness.dependencies
        let acquire = dependencies.acquireRuntime
        dependencies.acquireRuntime = { await model.wait(); return try await acquire() }
        let task = dictate(harness, using: dependencies, session: DictateTextIntentSession(
            waitForMaxCapture: { _ in await limit.wait() }))
        let loading = await TestPolling.until { model.started && limit.waits == 1 }
        XCTAssertTrue(loading)
        model.release()
        await heard(harness)
        XCTAssertEqual(limit.waits, 2)
        await limit.expire(1)
        XCTAssertNil(harness.controller.stopTask, "the time spent preparing is not capture")
        harness.controller.finishAndInsert()
        let text = try await task.value
        XCTAssertEqual(text, "Long talk.")
        limit.finish()
    }

    func testTheCaptureLimitReturnsWhatWasHeard() async throws {
        let limit = DeadlineSteps()
        let harness = DictationControllerHarness(text: "Long talk.")
        let task = dictate(harness, session: DictateTextIntentSession(waitForMaxCapture: { _ in await limit.wait() }))
        await heard(harness)
        await limit.expireCapture()
        let text = try await task.value
        XCTAssertEqual(text, "Long talk.")
    }

    func testAStalledTranscriptionTimesOut() async {
        let (engine, limit, drain) = (PreparationGate(), DeadlineSteps(), PreparationGate())
        defer { engine.release() }
        let harness = DictationControllerHarness(text: "")
        var dependencies = harness.dependencies
        dependencies.acquireRuntime = {
            LiveTranscriptionRuntime(engine: StalledDrainEngine(release: engine), lane: nil) {}
        }
        let task = dictate(harness, using: dependencies, session: DictateTextIntentSession(
            waitForMaxCapture: { _ in await limit.wait() }, waitForDrain: { _ in await drain.wait() }))
        await heard(harness)
        await limit.expireCapture()
        let stalled = await TestPolling.until { engine.started && drain.started }
        XCTAssertTrue(stalled)
        drain.release()
        await assertFails(task, with: .timedOut)
        XCTAssertEqual(harness.controller.phase, .idle)
        XCTAssertNil(harness.controller.activeSessionID)
    }

    func testAStalledTranscriptionKeepsItsWordsHoweverItWasFinished() async {
        let finishes: [(String, @MainActor (DictationControllerHarness, @Sendable () -> Void) -> Void)] = [
            ("pause", { _, pause in pause() }),
            ("shortcut", { harness, _ in _ = harness.controller.performIntent(.toggle, using: harness.dependencies) }),
            ("strip", { harness, _ in harness.controller.finishAndInsert() })
        ]
        for (name, finish) in finishes {
            let (engine, drain) = (PreparationGate(), PreparationGate())
            defer { engine.release() }
            let harness = DictationControllerHarness(text: "Long talk.")
            defer { harness.controller.cancel() }
            var pause: (@Sendable () -> Void)?
            var dependencies = harness.dependencies
            dependencies.acquireRuntime = {
                LiveTranscriptionRuntime(engine: StalledDrainEngine(release: engine, text: "Long talk."), lane: nil) {}
            }
            dependencies.makePauseDetector = { onPause in
                pause = onPause
                return DictationPauseDetector(pause: 60, load: { { _ in .silence } }, onPause: onPause)
            }
            let task = dictate(harness, using: dependencies, session: DictateTextIntentSession(
                waitForDrain: { _ in await drain.wait() }))
            await heard(harness)
            XCTAssertFalse(drain.started, name)
            finish(harness, pause!)
            let stalled = await TestPolling.until { engine.started && drain.started }
            XCTAssertTrue(stalled, name)
            drain.release()
            await assertFails(task, with: .timedOut, name)
            assertKeepsWords(harness, message: L10n.text(
                "Dictation timed out before it could finish. Run the action again."), name)
        }
    }

    func testAFinishWhileTheModelLoadsDrainsOnlyOnceItIsReady() async throws {
        let (model, drain) = (PreparationGate(), PreparationGate())
        defer { drain.release() }
        let harness = DictationControllerHarness(text: "Long talk.", consumerGate: PreparationGate())
        var dependencies = harness.dependencies
        let acquire = dependencies.acquireRuntime
        dependencies.acquireRuntime = { await model.wait(); return try await acquire() }
        let task = dictate(harness, using: dependencies, session: DictateTextIntentSession(
            waitForDrain: { _ in await drain.wait() }))
        let loading = await TestPolling.until { model.started && harness.controller.phase == .listening }
        XCTAssertTrue(loading)
        harness.now += 1
        harness.controller.finishAndInsert()
        for _ in 0..<5 { await Task.yield() }
        XCTAssertFalse(drain.started, "a cold load is not a stalled transcription")
        model.release()
        let draining = await TestPolling.until { drain.started && harness.consumerGate?.started == true }
        XCTAssertTrue(draining)
        harness.consumerGate?.release()
        let text = try await task.value
        XCTAssertEqual(text, "Long talk.")
    }

    func testTheCaptureLimitAnswersEvenWhenItsSessionIsGone() async {
        let limit = DeadlineSteps()
        let harness = DictationControllerHarness(text: "Replacement.")
        defer { harness.controller.cancel() }
        let task = dictate(harness, session: DictateTextIntentSession(waitForMaxCapture: { _ in await limit.wait() }))
        await heard(harness)
        let replacement = replace(harness)
        await limit.expireCapture()
        await assertFails(task, with: .timedOut)
        XCTAssertEqual(harness.controller.activeSessionID, replacement)
    }

    // MARK: Helpers

    private func dictate(
        _ harness: DictationControllerHarness, using dependencies: DictationSessionDependencies? = nil,
        session: DictateTextIntentSession = DictateTextIntentSession()
    ) -> Task<String, Error> {
        let dependencies = dependencies ?? harness.dependencies
        return Task { try await session.run(on: harness.controller, using: dependencies) }
    }

    /// Listening with its words shown, and long enough that finishing delivers them.
    private func heard(_ harness: DictationControllerHarness, line: UInt = #line) async {
        let ready = await TestPolling.until {
            harness.controller.phase == .listening && (harness.text.isEmpty || !harness.controller.partialText.isEmpty)
        }
        XCTAssertTrue(ready, line: line)
        harness.now += 1
    }

    /// Ends the session without telling its owner, then starts an ordinary one.
    private func replace(_ harness: DictationControllerHarness) -> UUID? {
        harness.controller.completeSession(id: harness.controller.activeSessionID!)
        let replacement = harness.controller.start(using: harness.dependencies)
        XCTAssertNotNil(replacement)
        return replacement
    }

    private func assertFails(
        _ task: Task<String, Error>, with expected: SecreteoDictationIntentError, _ name: String = "",
        line: UInt = #line
    ) async {
        // A lost answer must fail here instead of hanging the suite.
        let watchdog = Task {
            try await Task.sleep(for: .seconds(20))
            XCTFail("never answered \(name)", line: line)
            task.cancel()
        }
        defer { watchdog.cancel() }
        do {
            _ = try await task.value
            XCTFail("must fail \(name)", line: line)
        } catch {
            XCTAssertEqual(error as? SecreteoDictationIntentError, expected, name, line: line)
        }
    }

    /// The recovery card offers the words, and nothing was sent.
    private func assertKeepsWords(
        _ harness: DictationControllerHarness, message: String, _ name: String, line: UInt = #line
    ) {
        XCTAssertEqual(harness.controller.phase, .failed(message), name, line: line)
        XCTAssertEqual(harness.controller.recoveryText, "Long talk.", name, line: line)
        XCTAssertNil(harness.controller.activeSessionID, name, line: line)
        XCTAssertTrue(harness.insertions.isEmpty, name, line: line)
    }

    private func assertCleanIdle(_ harness: DictationControllerHarness, _ name: String = "", line: UInt = #line) {
        let controller = harness.controller
        XCTAssertEqual(controller.phase, .idle, name, line: line)
        XCTAssertNil(controller.activeSessionID, name, line: line)
        XCTAssertEqual(controller.recoveryText + controller.confirmedText + controller.partialText, "", name, line: line)
        XCTAssertEqual(controller.lastText.current, "Untouched.", name, line: line)
    }
}

/// A deadline that can be waited for again, expired one wait at a time.
@MainActor
private final class DeadlineSteps {
    private(set) var waits = 0
    private var pending: [Int: CheckedContinuation<Void, Never>] = [:]

    func wait() async {
        waits += 1
        let index = waits
        await withCheckedContinuation { pending[index] = $0 }
    }

    /// Expires one wait, the latest by default, and lets its timer act on it.
    func expire(_ index: Int? = nil, waitsAgain: Bool = true) async {
        let ready = await TestPolling.until { !self.pending.isEmpty }
        XCTAssertTrue(ready)
        let before = waits
        pending.removeValue(forKey: index ?? waits)?.resume()
        if index == nil, waitsAgain {
            let again = await TestPolling.until { self.waits > before }
            XCTAssertTrue(again, "the deadline must be checked again")
        } else {
            for _ in 0..<5 { await Task.yield() }
        }
    }

    /// The first wait bounds preparing; the second is the capture's own.
    func expireCapture() async {
        let capturing = await TestPolling.until { self.waits == 2 }
        XCTAssertTrue(capturing)
        await expire(2)
        finish()
    }

    func finish() {
        pending.values.forEach { $0.resume() }
        pending = [:]
    }
}

/// Its only caption lands after the audio ends, as a last word does.
private struct LateCaptionEngine: TranscriptionEngine {
    let descriptor = EngineDescriptor(
        id: "late-caption", displayName: "Late", realTimeFactor: 0, runsOnDevice: true, approximateMemoryMB: 0)

    func transcribe(
        _ audio: AsyncStream<AudioChunk>, hints: TranscriptionHints
    ) -> AsyncThrowingStream<TranscriptSegment, Error> {
        AsyncThrowingStream { continuation in
            Task {
                for await _ in audio {}
                continuation.yield(TranscriptSegment(
                    meetingID: hints.meetingID!, channel: .microphone, text: "All of it.", startTime: 0, endTime: 1))
                continuation.finish()
            }
        }
    }
}

private struct PreviewEngine: TranscriptionEngine {
    let preview: String
    let descriptor = EngineDescriptor(
        id: "preview", displayName: "Preview", realTimeFactor: 0, runsOnDevice: true, approximateMemoryMB: 0)

    func transcribe(
        _ audio: AsyncStream<AudioChunk>, hints: TranscriptionHints
    ) -> AsyncThrowingStream<TranscriptSegment, Error> {
        AsyncThrowingStream { continuation in
            Task {
                continuation.yield(TranscriptSegment(
                    meetingID: hints.meetingID!, channel: .microphone, text: preview,
                    startTime: 0, endTime: 1, liveUpdateMode: .tokenPreview))
                for await _ in audio {}
                continuation.finish()
            }
        }
    }
}

private struct StalledDrainEngine: TranscriptionEngine {
    let release: PreparationGate
    var text = ""
    let descriptor = EngineDescriptor(
        id: "stalled-drain", displayName: "Stalled", realTimeFactor: 0,
        runsOnDevice: true, approximateMemoryMB: 0)

    func transcribe(
        _ audio: AsyncStream<AudioChunk>, hints: TranscriptionHints
    ) -> AsyncThrowingStream<TranscriptSegment, Error> {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: TranscriptSegment.self)
        let task = Task {
            if !text.isEmpty {
                continuation.yield(TranscriptSegment(
                    meetingID: hints.meetingID!, channel: .microphone, text: text, startTime: 0, endTime: 1))
            }
            for await _ in audio {}
            await release.wait()
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }
}
