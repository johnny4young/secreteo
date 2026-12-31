import DictationKit
import Foundation
import LiveSpeech

/// How an internally delivered dictation session ended after controller teardown.
enum DictationInternalSessionEnd: Equatable {
    case delivered
    case empty
    case noSpeech
    case ownershipLost
    case cancelled
    case failed(String)
}

/// Runs a single headless dictation capture for `DictateTextIntent`, returning
/// the cleaned text once the session is torn down.
@MainActor
final class DictateTextIntentSession {
    typealias Wait = @MainActor (Duration) async throws -> Void

    static let defaultNoSpeechTimeout: Duration = .seconds(15)
    static let defaultMaxCaptureTimeout: Duration = .seconds(60)
    static let defaultDrainTimeout: Duration = .seconds(5)

    private let noSpeechTimeout: Duration
    private let maxCaptureTimeout: Duration
    private let drainTimeout: Duration
    private let waitForNoSpeech: Wait
    private let waitForMaxCapture: Wait
    private let waitForDrain: Wait

    private var capturedText: String?
    private var continuation: CheckedContinuation<String, Error>?
    private var hasResolved = false
    private var listeningReady = false
    private var pendingEnd: DictationInternalSessionEnd?
    private var pendingTimeoutError: SecreteoDictationIntentError?
    private var ownedSessionID: UUID?

    private var noSpeechTask: Task<Void, Never>?
    private var maxCaptureTask: Task<Void, Never>?
    private var drainTask: Task<Void, Never>?

    init(
        noSpeechTimeout: Duration = defaultNoSpeechTimeout,
        maxCaptureTimeout: Duration = defaultMaxCaptureTimeout,
        drainTimeout: Duration = defaultDrainTimeout,
        waitForNoSpeech: @escaping Wait = { try await Task.sleep(for: $0) },
        waitForMaxCapture: @escaping Wait = { try await Task.sleep(for: $0) },
        waitForDrain: @escaping Wait = { try await Task.sleep(for: $0) }
    ) {
        self.noSpeechTimeout = noSpeechTimeout
        self.maxCaptureTimeout = maxCaptureTimeout
        self.drainTimeout = drainTimeout
        self.waitForNoSpeech = waitForNoSpeech
        self.waitForMaxCapture = waitForMaxCapture
        self.waitForDrain = waitForDrain
    }

    func run(on controller: DictationController, using base: DictationSessionDependencies) async throws -> String {
        try Task.checkCancellation()
        let dependencies = dependencies(from: base, controller: controller)
        guard let sessionID = controller.start(using: dependencies) else {
            if let refusal = dependencies.admission.refusalNow(for: .global) {
                try DictationController.dictationIntentOutcome(for: refusal).throwUnlessAccepted()
            }
            throw SecreteoDictationIntentError.busy
        }
        ownedSessionID = sessionID
        return try await awaitOutcome(on: controller, sessionID: sessionID)
    }

    private func dependencies(
        from base: DictationSessionDependencies, controller: DictationController
    ) -> DictationSessionDependencies {
        var result = base.deliveringInternally(named: L10n.text("Shortcuts dictation")) { [weak self] text in
            self?.capturedText = text
        }
        // Nothing is pasted, so this never prompts for Accessibility.
        result.canInsert = { true }
        result.triggersMayArm = { false }
        result.onListeningReady = { [weak self, weak controller] in
            guard let self, let controller else { return }
            self.noteListeningReady(on: controller)
        }
        result.onStopRequested = { [weak self, weak controller] in
            guard let self, let controller else { return }
            self.startDrainTimerOnceReady(on: controller)
        }
        result.onInternalSessionEnded = { [weak self] in self?.handleEnd($0) }
        return result
    }

    private func noteListeningReady(on controller: DictationController) {
        listeningReady = true
        guard !hasResolved, continuation != nil, let sessionID = ownedSessionID else { return }
        // Preparing had this long too; a permission prompt or a cold model never shortens the capture.
        maxCaptureTask?.cancel()
        maxCaptureTask = nil
        startMaxCaptureTimer(on: controller, sessionID: sessionID)
        startNoSpeechTimer(on: controller, sessionID: sessionID)
        startDrainTimerOnceReady(on: controller)
    }

    /// A finish before the model is ready keeps its audio waiting, so its drain starts with the model.
    private func startDrainTimerOnceReady(on controller: DictationController) {
        guard listeningReady, let sessionID = ownedSessionID, controller.activeSessionID == sessionID,
              controller.stopTask != nil else { return }
        startDrainTimer(on: controller, sessionID: sessionID)
    }

    private func awaitOutcome(on controller: DictationController, sessionID: UUID) async throws -> String {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                if let pendingEnd {
                    self.pendingEnd = nil
                    self.handleEnd(pendingEnd)
                    return
                }
                if Task.isCancelled {
                    self.cancelOwnedSession(on: controller, sessionID: sessionID)
                    return
                }
                self.startMaxCaptureTimer(on: controller, sessionID: sessionID)
                if self.listeningReady {
                    self.startNoSpeechTimer(on: controller, sessionID: sessionID)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self, weak controller] in
                guard let self, let controller else { return }
                self.cancelOwnedSession(on: controller, sessionID: sessionID)
            }
        }
    }

    private func handleEnd(_ end: DictationInternalSessionEnd) {
        guard !hasResolved else { return }
        guard continuation != nil else {
            pendingEnd = end
            return
        }
        switch end {
        case .delivered:
            if let text = capturedText {
                resolve(.success(text))
            } else {
                resolve(.failure(pendingTimeoutError ?? .noSpeech))
            }
        case .empty, .noSpeech:
            resolve(.failure(pendingTimeoutError ?? .noSpeech))
        case .ownershipLost:
            resolve(.failure(.notOwner))
        case .cancelled:
            resolve(.failure(pendingTimeoutError ?? .cancelled))
        case .failed(let message):
            resolve(.failure(.failed(message)))
        }
    }

    private func cancelOwnedSession(on controller: DictationController, sessionID: UUID) {
        guard !hasResolved else { return }
        pendingTimeoutError = pendingTimeoutError ?? .cancelled
        if controller.activeSessionID == sessionID {
            controller.cancel()
        } else {
            resolve(.failure(.cancelled))
        }
    }

    private func resolve(_ result: Result<String, SecreteoDictationIntentError>) {
        guard !hasResolved else { return }
        hasResolved = true
        cancelTimers()
        let continuation = self.continuation
        self.continuation = nil
        continuation?.resume(with: result.mapError { $0 as Error })
    }

    private func cancelTimers() {
        noSpeechTask?.cancel()
        noSpeechTask = nil
        maxCaptureTask?.cancel()
        maxCaptureTask = nil
        drainTask?.cancel()
        drainTask = nil
    }

    private func startNoSpeechTimer(on controller: DictationController, sessionID: UUID) {
        guard noSpeechTask == nil, !hasResolved else { return }
        let timeout = noSpeechTimeout
        let wait = waitForNoSpeech
        noSpeechTask = Task { [weak self, weak controller] in
            while true {
                do { try await wait(timeout) } catch { return }
                guard let self, let controller, !self.hasResolved, !Task.isCancelled,
                      controller.activeSessionID == sessionID, controller.phase == .listening,
                      controller.stopTask == nil
                else { return }
                // A preview can still be withdrawn, so words only put this off.
                if controller.hasHeardSpeech { continue }
                self.pendingTimeoutError = .noSpeech
                controller.finishAndInsert()
                return
            }
        }
    }

    private func startMaxCaptureTimer(on controller: DictationController, sessionID: UUID) {
        guard maxCaptureTask == nil, !hasResolved else { return }
        let timeout = maxCaptureTimeout
        let wait = waitForMaxCapture
        maxCaptureTask = Task { [weak self, weak controller] in
            do { try await wait(timeout) } catch { return }
            guard let self, let controller, !self.hasResolved, !Task.isCancelled else { return }
            guard controller.activeSessionID == sessionID else {
                self.timeoutAndCancel(on: controller, sessionID: sessionID)
                return
            }
            self.pendingTimeoutError = .timedOut
            switch controller.phase {
            case .listening:
                controller.finishAndInsert()
                if !self.hasResolved {
                    self.startDrainTimer(on: controller, sessionID: sessionID)
                }
            case .delivering:
                self.startDrainTimer(on: controller, sessionID: sessionID)
            default:
                self.timeoutAndCancel(on: controller, sessionID: sessionID)
            }
        }
    }

    private func startDrainTimer(on controller: DictationController, sessionID: UUID) {
        guard drainTask == nil, !hasResolved else { return }
        let timeout = drainTimeout
        let wait = waitForDrain
        drainTask = Task { [weak self, weak controller] in
            do { try await wait(timeout) } catch { return }
            guard let self, let controller, !self.hasResolved, !Task.isCancelled else { return }
            self.timeoutAndCancel(on: controller, sessionID: sessionID)
        }
    }

    private func timeoutAndCancel(on controller: DictationController, sessionID: UUID) {
        resolve(.failure(.timedOut))
        controller.timeOutSession(
            id: sessionID, message: L10n.text("Dictation timed out before it could finish. Run the action again."))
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
