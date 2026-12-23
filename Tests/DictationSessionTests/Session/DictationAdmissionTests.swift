import AppKit
import Carbon.HIToolbox
import DictationOwnership
import Foundation
import DictationKit
import LiveSpeech
import SpeechCore
import Testing

@testable import DictationSession

// The controller harness overrides process-wide NSArgumentDomain.
@Suite(.serialized, .exclusiveArgumentDomain, .timeLimit(.minutes(1)))
@MainActor
struct DictationAdmissionTests {
    @MainActor
    private final class Port {
        var refuses = false
        var kinds: [DictationAdmissionKind] = []
        var released = 0
        var settle: () async -> Void = {}
        var held: Int { kinds.count - released }

        var admission: DictationAdmission {
            DictationAdmission(
                acquire: { kind in
                    guard !self.refuses else { return .failure(.dictationOff) }
                    self.kinds.append(kind)
                    return .success(DictationLease(settle: { await self.settle() }, end: { self.released += 1 }))
                },
                isEligible: { !self.refuses })
        }
    }

    private func eventually(_ condition: @MainActor () -> Bool) async throws {
        _ = await TestPolling.until(condition)
        try #require(condition())
    }

    @Test
    func thePracticeFieldAsksForPracticeOnlyWhileItIsTheTarget() {
        let harness = DictationControllerHarness(text: "Hola")
        let practice = DictationPracticeField()
        let holder = UUID()

        #expect(practice.route(harness.dependencies, appIsActive: true).admissionKind == .global)
        practice.show(holder, isKey: true)
        #expect(practice.route(harness.dependencies, appIsActive: false).admissionKind == .global)
        #expect(practice.route(harness.dependencies, appIsActive: true).admissionKind == .practice)
    }

    @Test
    func aPracticeSessionRunsWithTheGlobalPreferenceOff() async throws {
        let harness = DictationControllerHarness(text: "Hola")
        defer { harness.controller.cancel() }
        let practice = DictationPracticeField()
        practice.show(UUID(), isKey: true)
        var dependencies = practice.route(harness.dependencies, appIsActive: true)
        dependencies.admission = .preference(in: harness.defaults)

        try await dictate(harness, dependencies)

        try await eventually { practice.text == "Hola" }
    }

    @Test
    func practiceWordsNeverReplaceTheLastDictation() async throws {
        let harness = DictationControllerHarness(text: "Hola")
        defer { harness.controller.cancel() }
        let realWords = "Real words"
        harness.controller.lastText.remember(realWords)
        let practice = DictationPracticeField()
        practice.show(UUID(), isKey: true)

        try await dictate(harness, practice.route(harness.dependencies, appIsActive: true))
        try await eventually { practice.text == harness.text && !harness.controller.isActive }

        #expect(harness.controller.lastText.current == realWords)
        #expect(harness.controller.practiceLastText.current == harness.text)
    }

    @Test
    func pasteLastIntoThePracticeFieldRunsWithTheGlobalPreferenceOff() async throws {
        let harness = DictationControllerHarness(text: "Hola")
        defer { harness.controller.cancel() }
        let practice = DictationPracticeField()
        practice.show(UUID(), isKey: true)
        var dependencies = practice.route(harness.dependencies, appIsActive: true)
        dependencies.admission = .preference(in: harness.defaults)
        try await dictate(harness, dependencies)
        try await eventually { practice.text == "Hola" && !harness.controller.isActive }

        harness.controller.pasteLastDictation(using: dependencies)

        try await eventually { practice.text == "Hola Hola" }
    }

    private func dictate(
        _ harness: DictationControllerHarness, _ dependencies: DictationSessionDependencies
    ) async throws {
        harness.controller.toggle(using: dependencies)
        try await eventually { harness.controller.partialText == harness.text }
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: dependencies)
    }

    private func dependencies(_ harness: DictationControllerHarness, _ port: Port) -> DictationSessionDependencies {
        var dependencies = harness.dependencies
        dependencies.admission = port.admission
        return dependencies
    }

    @Test
    func thePreferenceAdmitsGlobalWorkAndPracticeAlwaysRuns() throws {
        let suite = ScratchDefaults("dictation-admission")
        defer { suite.remove() }
        let defaults = suite.defaults
        let admission = DictationAdmission.preference(in: defaults)

        #expect(throws: DictationAdmissionRefusal.dictationOff) { try admission.acquire(.global).get() }
        #expect(!admission.isEligible())
        #expect(throws: Never.self) { try admission.acquire(.practice).get() }
        #expect(defaults.object(forKey: DictationController.defaultsKey) == nil, "A refusal writes nothing")

        defaults.set(true, forKey: DictationController.defaultsKey)
        #expect(throws: Never.self) { try admission.acquire(.global).get() }
        #expect(admission.isEligible())
    }

    @Test
    func aRefusedStartOpensNothing() async {
        let harness = DictationControllerHarness(text: "No borres estas notas.")
        let port = Port()
        port.refuses = true

        harness.controller.toggle(using: dependencies(harness, port))

        #expect(harness.controller.phase == .idle)
        #expect(harness.loads == 0)
        let starts = await harness.microphone.starts
        #expect(starts == 0)
        #expect(harness.insertions.isEmpty)
    }

    @Test
    func aReleaseAfterARefusedPressDoesNothing() {
        let harness = DictationControllerHarness(text: "No borres estas notas.")
        let port = Port()
        port.refuses = true
        let dependencies = dependencies(harness, port)

        harness.controller.handleHotkeyPress(using: dependencies, at: harness.now)
        harness.controller.handleHotkeyRelease(at: harness.now.addingTimeInterval(5))

        #expect(harness.controller.phase == .idle)
        #expect(harness.insertions.isEmpty)
    }

    @Test
    func theLeaseLastsThroughDelivery() async throws {
        let harness = DictationControllerHarness(text: "So we ship it tomorrow.")
        defer { harness.controller.cancel() }
        let port = Port()
        var dependencies = dependencies(harness, port)
        var heldWhileDelivering: [Int] = []
        dependencies.captureDestination = {
            CapturedDictationDestination(name: "Receiver", canRetry: false) { _ in
                heldWhileDelivering.append(port.held)
                return .verified
            }
        }

        try await dictate(harness, dependencies)

        try await eventually { heldWhileDelivering == [1] && port.held == 0 }
        #expect(port.kinds == [.global])
    }

    @Test
    func aRefusedModifierPressOwnsNothing() {
        let harness = DictationControllerHarness(text: "No borres estas notas.")
        let port = Port()
        port.refuses = true
        let dependencies = dependencies(harness, port)

        harness.controller.handleModifier(.press) { harness.controller.toggle(using: dependencies) }

        #expect(!harness.controller.modifierTrigger.ownsSession)
        #expect(harness.controller.phase == .idle)
    }

    @Test
    func theLeaseOutlastsTheClipboardRestoreWithoutDelayingTheResult() async throws {
        let harness = DictationControllerHarness(text: "So we ship it tomorrow.")
        defer { harness.controller.cancel() }
        let port = Port()
        let restore = PreparationGate()
        port.settle = { await restore.wait() }

        try await dictate(harness, dependencies(harness, port))

        try await eventually { restore.started && harness.insertions.count == 1 }
        #expect(!harness.controller.isActive)
        #expect(port.held == 1)
        restore.release()
        try await eventually { port.held == 0 }
    }

    @Test
    func aCancelledCallerCannotCutTheRestoreShort() async throws {
        let restore = PreparationGate()
        var settleWasCancelled = false
        var released = false
        let lease = DictationLease(
            settle: {
                await restore.wait()
                settleWasCancelled = Task.isCancelled
            },
            end: { released = true })
        let release = Task { await lease.releaseAfterDelivery() }
        try await eventually { restore.started }

        release.cancel()
        restore.release()
        await release.value

        #expect(!settleWasCancelled)
        #expect(released)
    }

    @Test
    func theLeaseEndsOnlyAfterTheRealClipboardIsBack() async throws {
        let board = NSPasteboard(name: .init("com.johnny4young.secreteo.admission.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("mine", forType: .string)
        let clipboard = DictationClipboard.shared
        let loan = try #require(clipboard.borrow("dictated", on: board))
        clipboard.restoreLater(loan, on: board, after: .milliseconds(50))
        var contentsAtRelease: String?
        let lease = DictationLease(
            settle: { _ = await clipboard.waitForRestoration(on: board) },
            end: { contentsAtRelease = board.string(forType: .string) })

        await lease.releaseAfterDelivery()

        #expect(contentsAtRelease == "mine")
    }

    @Test
    func aCancelledSessionReleasesItsLease() async throws {
        let harness = DictationControllerHarness(text: "No borres estas notas.")
        let port = Port()
        let dependencies = dependencies(harness, port)
        harness.controller.toggle(using: dependencies)
        try await eventually { harness.controller.partialText == harness.text }
        #expect(port.held == 1)

        harness.controller.cancel()

        try await eventually { port.held == 0 }
        #expect(harness.insertions.isEmpty)
    }

    @Test
    func aMissingPermissionReleasesTheLease() {
        let harness = DictationControllerHarness(text: "No borres estas notas.")
        let port = Port()
        var dependencies = dependencies(harness, port)
        dependencies.canInsert = { false }

        harness.controller.toggle(using: dependencies)

        #expect(port.kinds == [.global])
        #expect(port.held == 0)
        harness.controller.cancel()
    }

    @Test
    func aRefusedRetryKeepsTheWordsAndAnAdmittedOneDelivers() async throws {
        let harness = DictationControllerHarness(text: "No borres estas notas.")
        defer { harness.controller.cancel() }
        let port = Port()
        var dependencies = dependencies(harness, port)
        var accepts = false
        var delivered: [String] = []
        dependencies.captureDestination = {
            CapturedDictationDestination(name: "Receiver", canRetry: true) { text in
                guard accepts else { return .refused(.targetChanged) }
                delivered.append(text)
                return .verified
            }
        }
        try await dictate(harness, dependencies)
        try await eventually { harness.controller.phase == .recovery(.targetChanged) }
        try await eventually { port.held == 0 }
        accepts = true
        port.refuses = true

        harness.controller.retryUndeliveredText()

        #expect(harness.controller.phase == .recovery(.targetChanged))
        #expect(harness.controller.recoveryText == harness.text)
        #expect(!harness.controller.isRetryingDelivery)
        #expect(delivered.isEmpty)

        port.refuses = false
        harness.controller.retryUndeliveredText()

        try await eventually { delivered == [harness.text] && port.held == 0 }
    }

    @Test
    func aRefusedPasteLastKeepsTheTextAndAnAdmittedOneReleases() async throws {
        let harness = DictationControllerHarness(text: "So we ship it tomorrow.")
        defer { harness.controller.cancel() }
        let port = Port()
        let dependencies = dependencies(harness, port)
        try await dictate(harness, dependencies)
        try await eventually { harness.insertions.count == 1 && !harness.controller.isActive && port.held == 0 }
        port.refuses = true

        harness.controller.pasteLastDictation(using: dependencies)

        #expect(!harness.controller.isRetryingDelivery)
        #expect(harness.insertions.count == 1)
        #expect(harness.controller.hasPastableText)

        port.refuses = false
        harness.controller.pasteLastDictation(using: dependencies)

        try await eventually { harness.insertions.count == 2 && port.held == 0 }
    }

    @Test
    func aReplayHoldsItsLeaseThroughTheClipboardRestore() async throws {
        let harness = DictationControllerHarness(text: "So we ship it tomorrow.")
        defer { harness.controller.cancel() }
        let port = Port()
        let dependencies = dependencies(harness, port)
        try await dictate(harness, dependencies)
        try await eventually { harness.insertions.count == 1 && !harness.controller.isActive && port.held == 0 }
        let restore = PreparationGate()
        port.settle = { await restore.wait() }

        harness.controller.pasteLastDictation(using: dependencies)

        try await eventually { harness.insertions.count == 2 && restore.started }
        #expect(port.held == 1)
        restore.release()
        try await eventually { port.held == 0 }
    }

    @Test
    func compositionReadsOwnershipForPrewarmAndAdmission() throws {
        let suite = ScratchDefaults("dictation-admission")
        defer { suite.remove() }
        let defaults = suite.defaults
        defaults.set(true, forKey: DictationController.defaultsKey)
        let feature = try DictationFeature(usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: defaults)

        #expect(!feature.prewarmConditions.dictationEnabled, "Nothing is owned before the start")
        #expect(!feature.makeDictationSessionDependencies().admission.isEligible())
        #expect(!feature.makeSelectionRewriteDependencies().admission.isEligible())

        feature.start()

        #expect(feature.prewarmConditions.dictationEnabled)
        #expect(feature.makeDictationSessionDependencies().admission.isEligible())
        #expect(feature.makeSelectionRewriteDependencies().admission.isEligible())
    }

    // MARK: Rewrite

    @MainActor
    private final class RewriteRecorder {
        var captures = 0
        var insertions: [String] = []
        var heldWhileCapturing: [Int] = []
        var heldWhileReplacing: [Int] = []
    }

    private final class KeyRegistration: GlobalHotkeyRegistration {
        let onUnregister: () -> Void
        init(onUnregister: @escaping () -> Void) { self.onUnregister = onUnregister }
        func unregister() { onUnregister() }
    }

    private func rewriteDependencies(
        _ port: Port, _ recorder: RewriteRecorder,
        revalidate: @escaping @MainActor () async -> SelectionRewriteFailure? = { nil }
    ) -> SelectionRewriteController.Dependencies {
        SelectionRewriteController.Dependencies(
            admission: port.admission,
            capture: {
                recorder.captures += 1
                recorder.heldWhileCapturing.append(port.held)
                return .success(CapturedSelection(
                    text: "so we ship it tomorrow", applicationName: "Receiver",
                    revalidate: revalidate,
                    destination: CapturedDictationDestination(name: "Receiver", canRetry: false) { text in
                        recorder.heldWhileReplacing.append(port.held)
                        recorder.insertions.append(text)
                        return .verified
                    }))
            },
            polish: { text, _, _ in .polished(text.uppercased()) },
            recipes: { [] },
            protectedTerms: { [] },
            copyText: { _ in true },
            wait: { _ in try await Task.sleep(for: .seconds(3_600)) })
    }

    @Test
    func aRefusedRewriteReadsNothing() {
        let port = Port()
        port.refuses = true
        let recorder = RewriteRecorder()
        let controller = SelectionRewriteController(presentsPanel: false)

        controller.start(using: rewriteDependencies(port, recorder))

        #expect(controller.phase == .idle)
        #expect(recorder.captures == 0)
    }

    @Test
    func aRewriteHoldsNoLeaseWhileTheUserDecides() async throws {
        let port = Port()
        let recorder = RewriteRecorder()
        let controller = SelectionRewriteController(presentsPanel: false)
        defer { controller.cancel() }

        controller.start(using: rewriteDependencies(port, recorder))
        try await eventually { controller.phase == .choosing }
        #expect(recorder.heldWhileCapturing == [1])
        #expect(port.held == 0)

        controller.choose(nil)
        try await eventually { controller.phase == .preview("SO WE SHIP IT TOMORROW") }
        #expect(port.held == 0)

        controller.replace()
        try await eventually { controller.phase == .replaced }
        #expect(recorder.heldWhileReplacing == [1])
        #expect(port.held == 0)
    }

    @Test
    func aRefusedRewriteLeavesTheOneInProgressAlone() async throws {
        let port = Port()
        let recorder = RewriteRecorder()
        let controller = SelectionRewriteController(presentsPanel: false)
        defer { controller.cancel() }
        let dependencies = rewriteDependencies(port, recorder)
        controller.start(using: dependencies)
        try await eventually { controller.phase == .choosing }
        controller.choose(nil)
        try await eventually { controller.phase == .preview("SO WE SHIP IT TOMORROW") }
        port.refuses = true

        controller.start(using: dependencies)

        #expect(controller.phase == .preview("SO WE SHIP IT TOMORROW"))
        #expect(controller.result == "SO WE SHIP IT TOMORROW")
        #expect(recorder.captures == 1)
    }

    @Test
    func aRefusedSpokenInstructionLeavesTheChoicesOpen() async throws {
        let port = Port()
        let controller = SelectionRewriteController(presentsPanel: false)
        defer { controller.cancel() }
        controller.start(using: rewriteDependencies(port, RewriteRecorder()))
        try await eventually { controller.phase == .choosing }
        let harness = DictationControllerHarness(text: "make it formal")
        port.refuses = true
        var base = harness.dependencies
        base.admission = port.admission

        harness.controller.toggle(using: controller.instructionDependencies(base))

        #expect(controller.phase == .choosing)
        #expect(harness.controller.phase == .idle)
    }

    @Test
    func aCancelledRewriteKeepsItsLeaseUntilTheReadEnds() async throws {
        let port = Port()
        let read = PreparationGate()
        var dependencies = rewriteDependencies(port, RewriteRecorder())
        let capture = dependencies.capture
        dependencies.capture = {
            await read.wait()
            return await capture()
        }
        let controller = SelectionRewriteController(presentsPanel: false)
        controller.start(using: dependencies)
        try await eventually { read.started }

        controller.cancel()

        #expect(port.held == 1)
        read.release()
        try await eventually { port.held == 0 }
    }

    @Test
    func aReplaceHoldsItsLeaseThroughTheClipboardRestore() async throws {
        let port = Port()
        let recorder = RewriteRecorder()
        let controller = SelectionRewriteController(presentsPanel: false)
        defer { controller.cancel() }
        controller.start(using: rewriteDependencies(port, recorder))
        try await eventually { controller.phase == .choosing }
        controller.choose(nil)
        try await eventually { controller.phase == .preview("SO WE SHIP IT TOMORROW") }
        let restore = PreparationGate()
        port.settle = { await restore.wait() }

        controller.replace()

        try await eventually { controller.phase == .replaced && restore.started }
        #expect(port.held == 1)
        restore.release()
        try await eventually { port.held == 0 }
    }

    @Test
    func aRefusedReplaceKeepsTheRewriteToCopy() async throws {
        let port = Port()
        let recorder = RewriteRecorder()
        let controller = SelectionRewriteController(presentsPanel: false)
        defer { controller.cancel() }
        controller.start(using: rewriteDependencies(port, recorder))
        try await eventually { controller.phase == .choosing }
        controller.choose(nil)
        try await eventually { controller.phase == .preview("SO WE SHIP IT TOMORROW") }
        port.refuses = true

        controller.replace()

        guard case .failed = controller.phase else { throw CancellationError() }
        #expect(recorder.insertions.isEmpty)
        #expect(controller.result == "SO WE SHIP IT TOMORROW")
    }

    @Test
    func aHandoffWhileTheSelectionIsReadAgainReplacesNothing() async throws {
        let port = Port()
        let recorder = RewriteRecorder()
        let secondRead = PreparationGate()
        let controller = SelectionRewriteController(presentsPanel: false)
        defer { controller.cancel() }
        controller.start(using: rewriteDependencies(port, recorder) {
            await secondRead.wait()
            return nil
        })
        try await eventually { controller.phase == .choosing }
        controller.choose(nil)
        try await eventually { controller.phase == .preview("SO WE SHIP IT TOMORROW") }

        controller.replace()
        try await eventually { secondRead.started }
        #expect(port.held == 1)
        controller.revokeReplace()
        secondRead.release()

        try await eventually { port.held == 0 }
        guard case .failed = controller.phase else { throw CancellationError() }
        #expect(recorder.insertions.isEmpty)
    }

    @Test
    func aRewriteCancelledWhileTheSelectionIsReadAgainReplacesNothing() async throws {
        let port = Port()
        let recorder = RewriteRecorder()
        let secondRead = PreparationGate()
        let controller = SelectionRewriteController(presentsPanel: false)
        var dependencies = rewriteDependencies(port, recorder) {
            await secondRead.wait()
            return nil
        }
        var keys: [UInt32: () -> Void] = [:]
        dependencies.registerKey = { keyCode, onPress in
            keys[keyCode] = onPress
            return KeyRegistration { keys[keyCode] = nil }
        }
        controller.start(using: dependencies)
        try await eventually { controller.phase == .choosing }
        controller.choose(nil)
        try await eventually { controller.phase == .preview("SO WE SHIP IT TOMORROW") }

        controller.replace()
        try await eventually { secondRead.started }
        let enter = try #require(keys[UInt32(kVK_Return)], "a second Return must not reach the editor")
        enter()
        let escape = try #require(keys[UInt32(kVK_Escape)])
        escape()
        try await eventually { controller.phase == .idle }
        #expect(keys.isEmpty)
        #expect(port.kinds.count == 2, "a second Return starts no second replace")
        secondRead.release()

        try await eventually { port.held == 0 }
        #expect(controller.phase == .idle)
        #expect(recorder.insertions.isEmpty)
    }
}
