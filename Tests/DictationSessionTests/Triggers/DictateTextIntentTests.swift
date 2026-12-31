import DictationKit
import Foundation
import LiveSpeech
import SpeechCore
import XCTest

@testable import DictationSession

@MainActor
final class DictateTextIntentTests: XCTestCase {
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
        let suite = ScratchDefaults("DictateTextIntentTests-rewrite")
        defer { suite.remove() }
        suite.defaults.set(true, forKey: DictationController.defaultsKey)
        let feature = try DictationFeature(usesTemporaryStore: true, arguments: [], defaults: suite.defaults)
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
        let suite = ScratchDefaults("DictateTextIntentTests-pause")
        defer { suite.remove() }
        suite.defaults.set(false, forKey: DictationAutoStop.defaultsKey)
        let feature = try DictationFeature(usesTemporaryStore: true, arguments: [], defaults: suite.defaults)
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
        var isOwner = true
        var checks = 0
        let finish: (DictationController) -> Void = { $0.finishAndInsert() }
        let cases: [Case] = [
            ("empty", "", .noSpeech, { _ in }, finish),
            ("speech gate", "Ghost words.", .noSpeech, {
                $0.makeSpeechGate = { DictationSpeechGate { { _ in false } } }
            }, finish),
            ("cancel", "Draft.", .cancelled, { _ in }, { $0.cancel() }),
            ("sleep", "Draft.", .cancelled, { _ in }, { $0.lastText.onSystemSleep?() }),
            ("failure", "Draft.", .failed, { _ in }, {
                $0.failSession(id: $0.activeSessionID!, message: "boom", keepsWords: true)
            }),
            ("ownership lost while listening", "Words.", .notOwner, {
                $0.admission = DictationAdmission(
                    acquire: { _ in .success(DictationLease(revalidate: { isOwner })) }, isEligible: { true })
            }, { isOwner = false; $0.finishAndInsert() }),
            ("ownership lost at delivery", "Words.", .notOwner, {
                $0.admission = DictationAdmission(
                    acquire: { _ in .success(DictationLease(revalidate: { checks += 1; return checks == 1 })) },
                    isEligible: { true })
            }, finish)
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

    func testTheCaptureLimitReturnsWhatWasHeard() async throws {
        let limit = PreparationGate()
        let harness = DictationControllerHarness(text: "Long talk.")
        let task = dictate(harness, session: DictateTextIntentSession(waitForMaxCapture: { _ in await limit.wait() }))
        await heard(harness)
        limit.release()
        let text = try await task.value
        XCTAssertEqual(text, "Long talk.")
    }

    func testAStalledTranscriptionTimesOut() async {
        let (engine, limit, drain) = (PreparationGate(), PreparationGate(), PreparationGate())
        defer { engine.release() }
        let harness = DictationControllerHarness(text: "")
        var dependencies = harness.dependencies
        dependencies.acquireRuntime = {
            LiveTranscriptionRuntime(engine: StalledDrainEngine(release: engine), lane: nil) {}
        }
        let task = dictate(harness, using: dependencies, session: DictateTextIntentSession(
            waitForMaxCapture: { _ in await limit.wait() }, waitForDrain: { _ in await drain.wait() }))
        await heard(harness)
        limit.release()
        let stalled = await TestPolling.until { engine.started && drain.started }
        XCTAssertTrue(stalled)
        drain.release()
        await assertFails(task, with: .timedOut)
        XCTAssertEqual(harness.controller.phase, .idle)
        XCTAssertNil(harness.controller.activeSessionID)
    }

    func testTheCaptureLimitAnswersEvenWhenItsSessionIsGone() async {
        let limit = PreparationGate()
        let harness = DictationControllerHarness(text: "Replacement.")
        defer { harness.controller.cancel() }
        let task = dictate(harness, session: DictateTextIntentSession(waitForMaxCapture: { _ in await limit.wait() }))
        await heard(harness)
        let replacement = replace(harness)
        limit.release()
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

    private func assertCleanIdle(_ harness: DictationControllerHarness, _ name: String = "", line: UInt = #line) {
        let controller = harness.controller
        XCTAssertEqual(controller.phase, .idle, name, line: line)
        XCTAssertNil(controller.activeSessionID, name, line: line)
        XCTAssertEqual(controller.recoveryText + controller.confirmedText + controller.partialText, "", name, line: line)
        XCTAssertEqual(controller.lastText.current, "Untouched.", name, line: line)
    }
}

private struct StalledDrainEngine: TranscriptionEngine {
    let release: PreparationGate
    let descriptor = EngineDescriptor(
        id: "stalled-drain", displayName: "Stalled", realTimeFactor: 0,
        runsOnDevice: true, approximateMemoryMB: 0)

    func transcribe(
        _ audio: AsyncStream<AudioChunk>, hints: TranscriptionHints
    ) -> AsyncThrowingStream<TranscriptSegment, Error> {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: TranscriptSegment.self)
        let task = Task {
            for await _ in audio {}
            await release.wait()
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }
}
