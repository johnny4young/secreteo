import DictationKit
import Foundation
import LiveSpeech

/// How an internally delivered dictation session ended after controller teardown.
enum DictationInternalSessionEnd: Equatable {
    case delivered
    case empty
    case noSpeech
    /// The words this session heard are in recovery.
    case ownershipLost
    case cancelled(keptWords: Bool)
    case failed(String, keptWords: Bool)
}

/// Runs a single headless dictation capture for `DictateTextIntent`, returning the
/// cleaned text once the next action can dictate again.
@MainActor
final class DictateTextIntentSession {
    /// One at a time, as the session moves on. Only `noSpeech` runs beside another, `capture`.
    enum Deadline: CaseIterable {
        case preparing, noSpeech, capture, drain, release

        var duration: Duration {
            switch self {
            case .preparing, .capture: .seconds(60)
            case .noSpeech: .seconds(15)
            case .drain: .seconds(5)
            case .release: .seconds(2)
            }
        }
    }

    typealias Wait = @MainActor (Deadline) async throws -> Void

    /// Audio that waited for a cold model may need more than one drain, but never more than this.
    static let drainLimit = 6

    private let wait: Wait
    private weak var controller: DictationController?
    private var sessionID: UUID?
    private var isReady = false
    private var capturedText: String?

    private var stage: Deadline?
    private var stageTask: Task<Void, Never>?
    private var noSpeechTask: Task<Void, Never>?
    private var drains = 0
    private var drained: Transcription?
    private var isTimingOut = false

    private var outcome: Result<String, SecreteoDictationIntentError>?
    private var isReleased = false
    private var continuation: CheckedContinuation<String, Error>?

    init(wait: @escaping Wait = { try await Task.sleep(for: $0.duration) }) {
        self.wait = wait
    }

    func run(on controller: DictationController, using base: DictationSessionDependencies) async throws -> String {
        try Task.checkCancellation()
        let dependencies = dependencies(from: base)
        guard let sessionID = controller.start(using: dependencies) else {
            if let refusal = dependencies.admission.refusalNow(for: .global) {
                try DictationController.dictationIntentOutcome(for: refusal).throwUnlessAccepted()
            }
            throw SecreteoDictationIntentError.busy
        }
        self.controller = controller
        self.sessionID = sessionID
        enter(.preparing)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                answerOnceReleased()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel() }
        }
    }

    private func dependencies(from base: DictationSessionDependencies) -> DictationSessionDependencies {
        var result = base.deliveringInternally(named: L10n.text("Shortcuts dictation")) { [weak self] text in
            self?.capturedText = text
        }
        // Nothing is pasted, so this never prompts for Accessibility.
        result.canInsert = { true }
        result.triggersMayArm = { false }
        result.onListeningReady = { [weak self] in self?.listeningReady() }
        result.onStopRequested = { [weak self] in self?.stopRequested() }
        result.onInternalSessionEnded = { [weak self] in self?.ended($0) }
        result.onLeaseReleased = { [weak self] in self?.leaseReleased() }
        return result
    }

    // MARK: Stages

    /// A finish before the model is ready leaves its audio waiting, so the drain starts here.
    private func listeningReady() {
        isReady = true
        if controller?.stopTask == nil {
            enter(.capture)
            watchForSpeech()
        } else {
            enter(.drain)
        }
    }

    private func stopRequested() {
        if isReady { enter(.drain) }
    }

    private func enter(_ next: Deadline) {
        guard outcome == nil || next == .release else { return }
        if next != .capture { noSpeechTask?.cancel() }
        stage = next
        drained = transcription
        stageTask?.cancel()
        stageTask = Task { [weak self, wait] in
            repeat {
                do { try await wait(next) } catch { return }
                guard !Task.isCancelled else { return }
            } while self?.isStillDraining == true
            self?.expired(next)
        }
    }

    private func expired(_ deadline: Deadline) {
        switch deadline {
        case .preparing, .drain:
            timeOut()
        case .capture, .noSpeech:
            if let controller, controller.activeSessionID == sessionID { controller.finishAndInsert() }
            // Finishing moves to the drain or ends the session; anything else has no session left.
            if outcome == nil, stage != .drain { timeOut() }
        case .release:
            isReleased = true
            answerOnceReleased()
        }
    }

    /// Captions still arriving, or delivery begun, since the last look.
    private var isStillDraining: Bool {
        guard stage == .drain else { return false }
        drains += 1
        defer { drained = transcription }
        return drains < Self.drainLimit && drained != transcription
    }

    private func watchForSpeech() {
        noSpeechTask = Task { [weak self, wait] in
            // A preview can still be withdrawn, so words only put this off.
            repeat {
                do { try await wait(.noSpeech) } catch { return }
                guard !Task.isCancelled else { return }
            } while self?.controller?.hasHeardSpeech == true
            self?.expired(.noSpeech)
        }
    }

    private func timeOut() {
        isTimingOut = true
        if let sessionID {
            controller?.timeOutSession(id: sessionID, message: L10n.text("Dictation timed out before it could finish."))
        }
        settle(.failure(.timedOut))
    }

    private func cancel() {
        guard outcome == nil else { return }
        if let controller, controller.activeSessionID == sessionID { controller.cancel() }
        settle(.failure(.cancelled))
    }

    // MARK: Answer

    private func ended(_ end: DictationInternalSessionEnd) {
        switch end {
        case .delivered:
            settle(capturedText.map { .success($0) } ?? .failure(.noSpeech))
        case .empty, .noSpeech:
            settle(.failure(.noSpeech))
        case .ownershipLost:
            fail(.notOwner, keptWords: true)
        case .cancelled(let keptWords):
            fail(.cancelled, keptWords: keptWords)
        case .failed(let message, let keptWords):
            fail(isTimingOut ? .timedOut : .failed(message), keptWords: keptWords)
        }
    }

    private func fail(_ error: SecreteoDictationIntentError, keptWords: Bool) {
        settle(.failure(keptWords ? .keptWords(after: error) : error))
    }

    private func leaseReleased() {
        isReleased = true
        // A session that was replaced ends without saying so.
        settle(.failure(.cancelled))
        answerOnceReleased()
    }

    /// The first outcome stands.
    private func settle(_ result: Result<String, SecreteoDictationIntentError>) {
        guard outcome == nil else { return }
        outcome = result
        enter(.release)
    }

    /// An answer before the lease is free would make the shortcut's next dictation busy.
    private func answerOnceReleased() {
        guard isReleased, let outcome, let continuation else { return }
        stageTask?.cancel()
        self.continuation = nil
        continuation.resume(with: outcome.mapError { $0 as Error })
    }

    private struct Transcription: Equatable {
        var confirmed: String
        var partial: String
        var phase: DictationController.Phase
    }

    private var transcription: Transcription? {
        controller.map { Transcription(confirmed: $0.confirmedText, partial: $0.partialText, phase: $0.phase) }
    }
}

private extension DictationController {
    /// The detector hears a voice over a second before its captions; a low signal previews as noise.
    var hasHeardSpeech: Bool {
        analysis.pause?.heardSpeech == true
            || !TranscriptionTextFilter.isCharacterNoise(
                DictationAssembler.text(confirmed: confirmedText, partial: partialText))
    }
}
