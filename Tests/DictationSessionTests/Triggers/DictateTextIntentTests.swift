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
        XCTAssertEqual(preflight(), .wordsWaiting)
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
        dependencies.lexicon = DictationLexicon { _, _ in false }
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
            ("failure with no words", "", .failed(DictationMicrophoneReadiness.Failure.interrupted.message), { _ in }, {
                $0.microphoneReadiness?.failCapture()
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
            harness.controller.lastText.remember("Untouched.")
            var dependencies = harness.dependencies
            dependencies.admission = DictationAdmission(
                acquire: { _ in
                    .success(DictationLease(revalidate: { checks += 1; return checks <= checksBeforeLoss }))
                },
                isEligible: { true })
            let task = dictate(harness, using: dependencies)
            await heard(harness)
            harness.controller.finishAndInsert()
            await assertFails(task, with: .keptWords(after: .notOwner))
            XCTAssertEqual(harness.controller.phase, .recovery(.ownershipChanged))
            XCTAssertEqual(harness.controller.recoveryText, "Long talk.")
            XCTAssertEqual(harness.controller.lastText.current, "Untouched.")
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
        await assertFails(task, with: .keptWords(after: .notOwner))
        XCTAssertEqual(harness.controller.recoveryText, "Long talk.")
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
        let deadlines = Deadlines()
        let stale = dictate(replaced, deadlines: deadlines)
        await heard(replaced)
        let replacement = replace(replaced)
        stale.cancel()
        await deadlines.expire(.release)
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
        let (model, deadlines) = (PreparationGate(), Deadlines())
        let harness = DictationControllerHarness(text: "")
        let task = dictate(harness, using: loading(harness, until: model), deadlines: deadlines)
        await loading(harness, model)
        XCTAssertEqual(deadlines.waits, [.preparing])
        model.release()
        await deadlines.expire(.noSpeech)
        await assertFails(task, with: .noSpeech)
        XCTAssertEqual(harness.controller.phase, .idle)
    }

    func testTheNoSpeechDeadlineWaitsForAVoiceWithoutCaptionsYet() async throws {
        let deadlines = Deadlines()
        let harness = DictationControllerHarness(text: "")
        var dependencies = harness.dependencies
        dependencies.acquireRuntime = { LiveTranscriptionRuntime(engine: LateCaptionEngine(), lane: nil) {} }
        dependencies.makePauseDetector = { onPause in
            DictationPauseDetector(pause: 60, load: { { _ in .speech } }, onPause: onPause)
        }
        let task = dictate(harness, using: dependencies, deadlines: deadlines)
        await heard(harness)
        let voice = await TestPolling.until { harness.controller.analysis.pause?.heardSpeech == true }
        XCTAssertTrue(voice)
        await deadlines.expire(.noSpeech)
        let checksAgain = await TestPolling.until { deadlines.count(.noSpeech) == 2 }
        XCTAssertTrue(checksAgain)
        XCTAssertNil(harness.controller.stopTask)
        harness.controller.finishAndInsert()
        let text = try await task.value
        XCTAssertEqual(text, "All of it.")
    }

    func testANoisePreviewDoesNotHoldTheNoSpeechDeadline() async {
        for noise in [".", "DDDDD"] {
            let deadlines = Deadlines()
            let harness = DictationControllerHarness(text: "")
            var dependencies = harness.dependencies
            dependencies.acquireRuntime = {
                LiveTranscriptionRuntime(engine: PreviewEngine(preview: noise), lane: nil) {}
            }
            let task = dictate(harness, using: dependencies, deadlines: deadlines)
            let shown = await TestPolling.until { harness.controller.partialText == noise }
            XCTAssertTrue(shown, noise)
            harness.now += 1
            await deadlines.expire(.noSpeech)
            await assertFails(task, with: .noSpeech, noise)
        }
    }

    func testPreparingAndCaptureEachHaveTheirOwnLimit() async throws {
        let (model, deadlines) = (PreparationGate(), Deadlines())
        let harness = DictationControllerHarness(text: "Long talk.")
        let task = dictate(harness, using: loading(harness, until: model), deadlines: deadlines)
        await loading(harness, model)
        model.release()
        await heard(harness)
        XCTAssertEqual(Set(deadlines.waits), [.preparing, .capture, .noSpeech])
        await deadlines.expire(.capture)
        let text = try await task.value
        XCTAssertEqual(text, "Long talk.")
    }

    /// The preparing limit never becomes the drain of a finish that is still waiting for the model.
    func testAFinishWhileTheModelLoadsGetsAWholeDrainOnceItIsReady() async throws {
        let (model, captions, deadlines) = (PreparationGate(), PreparationGate(), Deadlines())
        let harness = DictationControllerHarness(text: "Long talk.", consumerGate: captions)
        let task = dictate(harness, using: loading(harness, until: model), deadlines: deadlines)
        await loading(harness, model)
        harness.controller.finishAndInsert()
        for _ in 0..<5 { await Task.yield() }
        XCTAssertEqual(deadlines.waits, [.preparing])
        model.release()
        let draining = await TestPolling.until { deadlines.count(.drain) == 1 && captions.started }
        XCTAssertTrue(draining)
        XCTAssertEqual(deadlines.waits, [.preparing, .drain])
        captions.release()
        let text = try await task.value
        XCTAssertEqual(text, "Long talk.")

        let (never, limits) = (PreparationGate(), Deadlines())
        let stuck = DictationControllerHarness(text: "Never heard.")
        let expired = dictate(stuck, using: loading(stuck, until: never), deadlines: limits)
        await loading(stuck, never)
        stuck.controller.finishAndInsert()
        await limits.expire(.preparing)
        let ended = await TestPolling.until { !stuck.controller.isActive }
        XCTAssertTrue(ended)
        never.release()
        await assertFails(expired, with: .timedOut)
        XCTAssertEqual(limits.count(.drain), 0)
        XCTAssertEqual(stuck.controller.phase, .idle)
    }

    func testTheDrainRestartsWhileCaptionsArriveUpToItsLimit() async {
        for progresses in [true, false] {
            let deadlines = Deadlines()
            let harness = DictationControllerHarness(text: "Long")
            defer { harness.controller.cancel() }
            var output: AsyncThrowingStream<TranscriptSegment, Error>.Continuation?
            var dependencies = harness.dependencies
            dependencies.acquireRuntime = {
                LiveTranscriptionRuntime(engine: ManualEngine { output = $0 }, lane: nil) {}
            }
            let task = dictate(harness, using: dependencies, deadlines: deadlines)
            let ready = await TestPolling.until { output != nil && deadlines.count(.capture) == 1 }
            XCTAssertTrue(ready)
            output?.yield(.caption("Long", at: 0))
            await heard(harness)
            harness.controller.finishAndInsert()
            let rounds = progresses ? DictateTextIntentSession.drainLimit : 1
            for round in 1...rounds {
                let waiting = await TestPolling.until { deadlines.count(.drain) == round }
                XCTAssertTrue(waiting, "round \(round)")
                guard waiting else { break }
                if progresses {
                    let shown = harness.controller.partialText
                    output?.yield(.caption("talk\(round)", at: Double(round)))
                    let moved = await TestPolling.until { harness.controller.partialText != shown }
                    XCTAssertTrue(moved)
                }
                await deadlines.expire(.drain)
            }
            await assertFails(task, with: .keptWords(after: .timedOut))
            XCTAssertEqual(deadlines.count(.drain), rounds)
            XCTAssertTrue(harness.controller.recoveryText.hasPrefix("Long"))
        }
    }

    /// Every finish, with the model still loading, just ready, or stalled after its first words.
    func testEveryFinishAnswersInEveryStage() async {
        enum Stage: CaseIterable { case loading, ready, stalled }
        typealias Finish = (
            name: String, end: @MainActor (DictationControllerHarness, Deadlines, (@Sendable () -> Void)?) async -> Void)
        let finishes: [Finish] = [
            ("pause", { _, _, pause in pause?() }),
            ("shortcut", { harness, _, _ in
                _ = harness.controller.performIntent(.toggle, using: harness.dependencies)
            }),
            ("strip", { harness, _, _ in harness.controller.finishAndInsert() }),
            ("cap", { harness, deadlines, _ in
                await deadlines.expire(deadlines.count(.capture) > 0 ? .capture : .preparing)
                let acted = await TestPolling.until {
                    !harness.controller.isActive || harness.controller.stopTask != nil
                }
                XCTAssertTrue(acted)
            }),
            ("cancel", { harness, _, _ in harness.controller.cancel() }),
            ("sleep", { harness, _, _ in harness.controller.lastText.onSystemSleep?() }),
            ("failure", { harness, _, _ in await harness.microphone.signalFailure(.sourceFailed) })
        ]
        let interrupted = DictationMicrophoneReadiness.Failure.interrupted.message
        for stage in Stage.allCases {
            for (finish, end) in finishes where !(stage == .loading && finish == "pause") {
                let name = "\(finish), \(stage)"
                let (model, engine, deadlines) = (PreparationGate(), PreparationGate(), Deadlines())
                let harness = DictationControllerHarness(text: "Long talk.")
                defer { harness.controller.cancel() }
                harness.controller.lastText.remember("Untouched.")
                var pause: (@Sendable () -> Void)?
                var dependencies = loading(harness, until: model)
                if stage == .stalled {
                    dependencies.acquireRuntime = {
                        await model.wait()
                        return LiveTranscriptionRuntime(
                            engine: StalledDrainEngine(release: engine, text: "Long talk."), lane: nil) {}
                    }
                }
                dependencies.makePauseDetector = { onPause in
                    pause = onPause
                    return DictationPauseDetector(pause: 60, load: { { _ in .silence } }, onPause: onPause)
                }
                let lease = LeaseCounter()
                dependencies.admission = lease.admission
                let task = dictate(harness, using: dependencies, deadlines: deadlines)
                await loading(harness, model)
                if stage != .loading {
                    model.release()
                    await heard(harness)
                }
                await end(harness, deadlines, pause)
                model.release()

                switch (finish, stage) {
                case ("cancel", _), ("sleep", .loading):
                    await assertFails(task, with: .cancelled, name)
                    XCTAssertEqual(harness.controller.recoveryText, "", name)
                case ("sleep", _):
                    await assertFails(task, with: .keptWords(after: .cancelled), name)
                    assertKeepsWords(harness, message: interrupted, name)
                case ("failure", .loading):
                    await assertFails(task, with: .failed(interrupted), name)
                    XCTAssertEqual(harness.controller.phase, .idle, name)
                case ("failure", _):
                    await assertFails(task, with: .keptWords(after: .failed(interrupted)), name)
                    assertKeepsWords(harness, message: interrupted, name)
                case ("cap", .loading):
                    await assertFails(task, with: .timedOut, name)
                    XCTAssertEqual(harness.controller.phase, .idle, name)
                case (_, .stalled):
                    await deadlines.expire(.drain)
                    await assertFails(task, with: .keptWords(after: .timedOut), name)
                    assertKeepsWords(
                        harness, message: L10n.text("Dictation timed out before it could finish."), name)
                default:
                    let text = try? await task.value
                    XCTAssertEqual(text, "Long talk.", name)
                }
                XCTAssertEqual(harness.controller.lastText.current, "Untouched.", name)
                XCTAssertEqual(lease.held, 0, "\(name): the next action must be able to dictate")
                engine.release()
            }
        }
    }

    func testTheAnswerWaitsForTheLeaseButNotForever() async throws {
        let restore = PreparationGate()
        let harness = DictationControllerHarness(text: "Hello.")
        let deadlines = Deadlines()
        let lease = LeaseCounter(settle: { await restore.wait() })
        var dependencies = harness.dependencies
        dependencies.admission = lease.admission
        var answered = false
        let task = dictate(harness, using: dependencies, deadlines: deadlines)
        let watch = Task { _ = try await task.value; answered = true }
        await heard(harness)
        harness.controller.finishAndInsert()
        let settling = await TestPolling.until { restore.started && deadlines.count(.release) == 1 }
        XCTAssertTrue(settling)
        for _ in 0..<5 { await Task.yield() }
        XCTAssertFalse(answered)
        await deadlines.expire(.release)
        try await watch.value
        XCTAssertEqual(lease.held, 1)
        restore.release()
    }

    func testBackToBackActionsBothDictate() async throws {
        let harness = DictationControllerHarness(text: "Hello.")
        let lease = LeaseCounter()
        var dependencies = harness.dependencies
        dependencies.admission = lease.admission
        for _ in 0..<2 {
            let task = dictate(harness, using: dependencies)
            await heard(harness)
            harness.controller.finishAndInsert()
            let text = try await task.value
            XCTAssertEqual(text, "Hello.")
            XCTAssertEqual(harness.controller.preflightTextDictationIntent(using: dependencies), .accepted)
        }
    }

    func testASessionThatIsGoneStillAnswers() async {
        let harness = DictationControllerHarness(text: "Replacement.")
        defer { harness.controller.cancel() }
        let deadlines = Deadlines()
        let task = dictate(harness, deadlines: deadlines)
        await heard(harness)
        let replacement = replace(harness)
        await deadlines.expire(.capture)
        await deadlines.expire(.release)
        await assertFails(task, with: .timedOut)
        XCTAssertEqual(harness.controller.activeSessionID, replacement)
        XCTAssertNil(harness.controller.stopTask)
    }

    func testAnErrorThatKeptTheWordsSaysWhereTheyAre() {
        let interrupted = DictationMicrophoneReadiness.Failure.interrupted.message
        for error in [SecreteoDictationIntentError.timedOut, .notOwner, .cancelled, .failed(interrupted)] {
            let lost = String(localized: error.localizedStringResource)
            let kept = String(localized: SecreteoDictationIntentError.keptWords(after: error).localizedStringResource)
            XCTAssertFalse(lost.contains("waiting in Secreteo"), lost)
            XCTAssertTrue(kept.contains("waiting in Secreteo"), kept)
        }
    }

    /// Paste last holds other words here, so it must not close the card that has these.
    func testPasteLastDoesNotDiscardTheWordsInRecovery() async {
        let harness = DictationControllerHarness(text: "Long talk.")
        defer { harness.controller.cancel() }
        harness.controller.lastText.remember("Older words.")
        let task = dictate(harness)
        await heard(harness)
        harness.controller.lastText.onSystemSleep?()
        await assertFails(task, with: .keptWords(after: .cancelled))
        XCTAssertEqual(harness.controller.performIntent(.pasteLast, using: harness.dependencies), .wordsWaiting)
        XCTAssertEqual(harness.controller.recoveryText, "Long talk.")
        XCTAssertEqual(harness.controller.lastText.current, "Older words.")
        XCTAssertTrue(harness.insertions.isEmpty)
    }

    // MARK: Helpers

    private func dictate(
        _ harness: DictationControllerHarness, using dependencies: DictationSessionDependencies? = nil,
        deadlines: Deadlines = Deadlines()
    ) -> Task<String, Error> {
        let dependencies = dependencies ?? harness.dependencies
        let session = DictateTextIntentSession(wait: deadlines.wait)
        return Task { try await session.run(on: harness.controller, using: dependencies) }
    }

    private func loading(
        _ harness: DictationControllerHarness, until model: PreparationGate
    ) -> DictationSessionDependencies {
        var dependencies = harness.dependencies
        let acquire = dependencies.acquireRuntime
        dependencies.acquireRuntime = { await model.wait(); return try await acquire() }
        return dependencies
    }

    /// Recording while the model still loads.
    private func loading(
        _ harness: DictationControllerHarness, _ model: PreparationGate, line: UInt = #line
    ) async {
        let ready = await TestPolling.until { model.started && harness.controller.phase == .listening }
        XCTAssertTrue(ready, line: line)
        harness.now += 1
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

/// Deadlines that pass when a test says so, or late enough to fail it instead of hanging the suite.
@MainActor
private final class Deadlines {
    private(set) var waits: [DictateTextIntentSession.Deadline] = []
    private var expired: [DictateTextIntentSession.Deadline: Int] = [:]

    func wait(_ deadline: DictateTextIntentSession.Deadline) async throws {
        waits.append(deadline)
        let turn = count(deadline)
        let giveUp = ContinuousClock.now + .seconds(25)
        while expired[deadline, default: 0] < turn, ContinuousClock.now < giveUp {
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    func count(_ deadline: DictateTextIntentSession.Deadline) -> Int { waits.count { $0 == deadline } }

    /// Expires the wait in progress, once there is one.
    func expire(_ deadline: DictateTextIntentSession.Deadline, line: UInt = #line) async {
        let waiting = await TestPolling.until { self.count(deadline) > self.expired[deadline, default: 0] }
        XCTAssertTrue(waiting, "\(deadline) never started", line: line)
        expired[deadline] = count(deadline)
    }
}

/// One lease at a time, as between apps.
@MainActor
private final class LeaseCounter {
    private(set) var held = 0
    private let settle: () async -> Void

    init(settle: @escaping () async -> Void = {}) { self.settle = settle }

    var admission: DictationAdmission {
        DictationAdmission(
            acquire: { [self] _ in
                guard held == 0 else { return .failure(.busy) }
                held += 1
                return .success(DictationLease(settle: settle, end: { [self] in held -= 1 }))
            },
            isEligible: { true })
    }
}

private extension TranscriptSegment {
    static func caption(_ text: String, at start: TimeInterval) -> TranscriptSegment {
        TranscriptSegment(meetingID: MeetingID(), channel: .microphone, text: text, startTime: start, endTime: start + 1)
    }
}

/// Hands its output to the test.
private struct ManualEngine: TranscriptionEngine {
    let receive: @MainActor @Sendable (AsyncThrowingStream<TranscriptSegment, Error>.Continuation) -> Void
    let descriptor = EngineDescriptor(
        id: "manual", displayName: "Manual", realTimeFactor: 0, runsOnDevice: true, approximateMemoryMB: 0)

    func transcribe(
        _ audio: AsyncStream<AudioChunk>, hints: TranscriptionHints
    ) -> AsyncThrowingStream<TranscriptSegment, Error> {
        AsyncThrowingStream { continuation in
            Task {
                await receive(continuation)
                for await _ in audio {}
            }
        }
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
