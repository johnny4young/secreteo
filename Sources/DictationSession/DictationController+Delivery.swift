import AppKit
import DictationKit
import Foundation
import LiveSpeech

/// What delivery pastes, and the version Paste last can offer instead.
struct DictationDeliveryText: Equatable {
    var text: String
    /// The clean text before Polish or translation, when one of them changed it.
    var alternate: String?
    /// True when the alternate is the untranslated original, not just the unpolished text.
    var alternateIsOriginal = false
    /// Set when the text or its rewrite holds a list, so a later paste can fit the app that receives it.
    var lists: DictationListForms?
    /// What Paste last keeps when the app that receives the paste needed another form.
    var stored: String?
}

extension DictationController {
    var hasPendingOutput: Bool {
        switch phase {
        case .recovery, .noSpeech: true
        case .failed: !recoveryText.isEmpty
        default: false
        }
    }

    func copyPendingText() {
        guard hasPendingOutput, !isRetryingDelivery, let dependencies else { return }
        copyStatus = dependencies.copyText(recoveryText) ? .copied : .failed
        if copyStatus == .copied { endRecoveryHold() }
    }

    /// Closes a delivery notice now, keeping the text for Paste last.
    func dismissFeedback() {
        switch phase {
        case .verified, .dispatched: closeFeedback()
        case .failed where !recoveryText.isEmpty: closeFeedback()
        default: return
        }
    }

    var canRetryDelivery: Bool {
        if case .recovery(.typingInterrupted) = phase { return false }
        return destination?.canRetry == true
    }
    var canPasteWithoutRestoringClipboard: Bool {
        canRetryDelivery && destination?.insertWithoutRestoringClipboard != nil
    }

    func retryUndeliveredText() {
        guard case .recovery(let failure) = phase, failure != .typingInterrupted, !isRetryingDelivery,
              let id = deliveryID, let destination, destination.canRetry,
              case .success(let lease) = dependencies?.admission.acquire(.global) else { return }
        // The lease holds the relaunch from here; another refusal holds it again.
        endRecoveryHold()
        replay(recoveryDelivery ?? DictationDeliveryText(text: recoveryText), into: destination, id: id, lease: lease)
    }

    func pasteWithoutRestoringClipboard() {
        guard case .recovery(.clipboardUnavailable) = phase, !isRetryingDelivery,
              let id = deliveryID, let destination, destination.canRetry,
              let directInsert = destination.insertWithoutRestoringClipboard,
              case .success(let lease) = dependencies?.admission.acquire(.global) else { return }
        endRecoveryHold()
        replay(
            recoveryDelivery ?? DictationDeliveryText(text: recoveryText), into: destination, id: id, lease: lease,
            perform: directInsert)
    }

    /// Pastes the remembered text into whatever is focused now, through the
    /// same delivery and recovery path as a fresh dictation. Undelivered words
    /// in recovery are that text, so they paste where the user is now.
    /// False when nothing was sent.
    @discardableResult
    func pasteLastDictation(using dependencies: DictationSessionDependencies, alternate: Bool = false) -> Bool {
        // Pasting older text would close the card with the only copy of its words.
        if holdsOnlyCopy { showPanel(); return false }
        guard !isActive, retryDeliveryTask == nil,
              case .success(let lease) = dependencies.admission.acquire(dependencies.admissionKind)
        else { return false }
        let store = dependencies.admissionKind == .practice ? practiceLastText : lastText
        guard let text = alternate ? store.takeCurrentAlternate() : store.takeCurrent(), dependencies.canInsert() else {
            lease.release()
            return false
        }
        cancelEditLearning()
        cancelFeedbackDismissal()
        polishNotice = nil
        correctionSummary = nil
        learnableCorrection = nil
        self.dependencies = dependencies
        let captured = dependencies.captureDestination()
        if store.isPartlyTyped { captured.withholdReturn() }
        targetApp = captured.name
        let id = UUID()
        deliveryID = id
        let fitting = store.lists?.pasting(text, intoAppWith: captured.bundleIdentifier) ?? text
        replay(
            DictationDeliveryText(text: fitting, lists: store.lists, stored: text), into: captured, id: id,
            lease: lease)
        return true
    }

    private func replay(
        _ delivery: DictationDeliveryText, into destination: CapturedDictationDestination, id: UUID,
        lease: DictationLease,
        perform: ((String) async -> DictationDeliveryOutcome)? = nil
    ) {
        self.destination = destination
        dispatched = (id, false)
        isRetryingDelivery = true
        let insert = perform ?? destination.insert
        retryDeliveryTask = Task { [weak self] in
            await Self.applyBrowserDomain(of: destination)
            let result = lease.revalidate() ? await insert(delivery.text) : .refused(.ownershipChanged)
            // A closed notice clears the ID, and the replay must still let go of its slot.
            if let self, !Task.isCancelled {
                self.isRetryingDelivery = false
                if self.deliveryID == id { self.presentDelivery(result, delivery, id: id, replays: true) }
                self.retryDeliveryTask = nil
            }
            await lease.releaseAfterDelivery()
        }
    }

    /// Paste Last captures a fresh destination, whose website rule may still turn off caret recasing.
    private static func applyBrowserDomain(of destination: CapturedDictationDestination) async {
        guard let task = destination.domainTask,
              let host = await DictationBrowserURLReader.awaitHost(
                  task, budget: DictationBrowserURLReader.deliveryAwaitBudget)
        else { return }
        destination.applyResolvedDomain(host)
    }

    func presentDelivery(
        _ result: DictationDeliveryOutcome, _ delivery: DictationDeliveryText, id: UUID,
        canLearnEdits: Bool = false, replays: Bool = false
    ) {
        // Words kept from a handoff stay on screen even for a session that delivers internally.
        guard deliveryID == id, let dependencies else { return }
        if result != .refused(.ownershipChanged), closesInternalDelivery() {
            dependencies.onInternalSessionEnded?(.delivered)
            return
        }
        let text = delivery.text
        lastInsertion = result == .verified ? destination?.lastInsertion() : nil
        cancelFeedbackDismissal()
        copyStatus = .idle
        if holdsCallerWords {
            // Only recovery keeps these.
        } else if renewsPasteLast(id), replays {
            sessionLastText.renew(delivery.stored ?? text, app: destination?.name, lists: delivery.lists)
        } else if renewsPasteLast(id) {
            sessionLastText.remember(
                text, app: destination?.name, alternate: delivery.alternate,
                isOriginal: delivery.alternateIsOriginal, lists: delivery.lists)
        }
        if !holdsCallerWords { sessionLastText.noteDelivery(result) }
        recordHistory(result, id: id)
        if case .refused(let failure) = result {
            recoveryText = text
            recoveryDelivery = delivery
            holdRecoveryForUpdate()
            phase = .recovery(failure)
            showPanel()
            // Only lost ownership brings an internal session here.
            dependencies.onInternalSessionEnded?(.ownershipLost)
            return
        }
        destination = nil
        endRecoveryHold()
        let words = text.split(whereSeparator: \.isWhitespace).count
        phase = result == .verified ? .verified(words) : .dispatched(words)
        recoveryText = ""
        // The words in the field are the result. Many apps never let a paste be verified,
        // so an unverified one stays quiet too; Paste Last and history still hold the words.
        let showsNotice = polishNotice != nil
        if showsNotice {
            showPanel()
        } else {
            panel.close()
            if presentsPanel { DictationCompactIndicator.announce(phase) }
        }
        scheduleFeedbackDismiss(
            after: showsNotice ? Self.noticeFeedbackDuration : Self.resultFeedbackDuration,
            wait: dependencies.waitForFeedbackDismissal)
        if result == .verified, canLearnEdits {
            scheduleEditLearning(dependencies: dependencies, sourceDeliveryID: id)
        }
    }

    /// An internal destination already holds the text; the strip just closes.
    func closesInternalDelivery() -> Bool {
        guard dependencies?.deliversInternally == true else { return false }
        closeFeedback()
        return true
    }

    func cancelFeedbackDismissal() {
        feedback.cancel()
    }

    func scheduleFeedbackDismiss(
        after delay: Duration,
        wait: @escaping @MainActor (Duration) async throws -> Void
    ) {
        feedback.schedule(after: delay, wait: wait) { [weak self] in self?.closeFeedback() }
    }

    private func closeFeedback() {
        releaseCancelKey()
        cancelFeedbackDismissal()
        polishNotice = nil
        correctionSummary = nil
        learnableCorrection = nil
        targetApp = nil
        deliveryID = nil
        destination = nil
        dependencies = nil
        recoveryText = ""
        endRecoveryHold()
        copyStatus = .idle
        clearTranscript()
        phase = .idle
        panel.close()
    }

    func handleMouse(_ event: MousePTTGesture.Event, start beginSession: () -> Void) {
        switch MousePTTGesture.action(
            for: event,
            isListening: isActive,
            mouseOwnsSession: mouseOwnsSession) {
        case .start:
            mouseOwnsSession = true
            beginSession()
            // A refused start (missing Accessibility trust) must not leave
            // the button claiming a session that never began.
            if !isActive { mouseOwnsSession = false }
        case .finish:
            mouseOwnsSession = false
            // A press that ends another trigger's session proved no hold.
            finishAndInsert(isHeld: event == .release)
        case .ignore:
            break
        }
    }
}

// The session's side of the ownership protocol and panel presentation.
extension DictationController {
    var sessionIsPractice: Bool { dependencies?.admissionKind == .practice }
    var sessionLastText: DictationLastText { sessionIsPractice ? practiceLastText : lastText }
    var sessionHandoffGrace: Duration? { dependencies?.handoffGrace }
    /// Stays listening until transcription ends, so the phase alone cannot say the microphone is open.
    var microphoneIsOpen: Bool {
        phase == .listening && stopTask == nil && stopIssuedSessionID != activeSessionID
    }

    func discardPreviousDelivery() {
        cancelEditLearning()
        historyFailure.clear()
        retryDeliveryTask?.cancel()
        retryDeliveryTask = nil
        isRetryingDelivery = false
        deliveryID = nil
        destination = nil
        recoveryText = ""
        endRecoveryHold()
        copyStatus = .idle
    }

    func holdRecoveryForUpdate() {
        guard releaseRecoveryHold == nil, !recoveryText.isEmpty else { return }
        releaseRecoveryHold = dependencies?.pendingWrites?.begin()
    }

    func endRecoveryHold() {
        let release = releaseRecoveryHold
        releaseRecoveryHold = nil
        release?()
    }

    func refuseDelivery(_ text: String, sessionID: UUID) {
        let refused = DictationDeliveryOutcome.refused(.ownershipChanged)
        measurement?.finishDelivery(refused)
        let delivery = DictationDeliveryText(text: text, lists: sessionListForms())
        completeSession(id: sessionID)
        deliveryID = sessionID
        presentDelivery(refused, delivery, id: sessionID)
    }

    func showPanel() {
        if presentsPanel { panel.show(controller: self) }
    }

    static let batchFinalizeTimeout: Duration = .milliseconds(1500)
    /// A pass older than this no longer holds later sessions back, so a hung pass cannot switch batch off.
    static let batchFinalizationStallCeiling: Duration = .seconds(30)

    func deliver(
        sessionID: UUID, dependencies: DictationSessionDependencies, capture: DictationCaptureOwnership,
        engine: any TranscriptionEngine, hints: TranscriptionHints, finalAudio: DictationFinalAudioBuffer?
    ) async {
        guard activeSessionID == sessionID, let destination else {
            finalAudio?.clear()
            return
        }
        await settleBrowserDomain(sessionID: sessionID, dependencies: dependencies)
        guard activeSessionID == sessionID else {
            finalAudio?.clear()
            return
        }
        await settleScreenVocabulary(sessionID: sessionID)
        guard activeSessionID == sessionID else {
            finalAudio?.clear()
            return
        }
        let measurement = self.measurement
        var original = DictationAssembler.text(confirmed: confirmedText, partial: partialText)
        var text = textPolicy.applying(to: original)
        let hasLiveWords = DictationAssembler.hasLexicalContent(text)
        // The batch pass settles after the capture clock retires; the spoken time is fixed here.
        let stoppedAt = dependencies.now()
        let spoken = DateInterval(start: min(captureStartedAt ?? stoppedAt, stoppedAt), end: stoppedAt)
        prepareHistory(original: original, text: text, dependencies: dependencies, spoken: spoken)
        textPolicySealed = true
        measurement?.record(.textPrepared)
        retireStopBookkeeping()
        // No live words: only the batch pass could find some, and it runs only with a gate to vouch for speech.
        if !hasLiveWords, !(engine.supportsBatchFinalization && analysis.gate != nil) {
            finalAudio?.clear()
            finishEmptyDelivery(sessionID: sessionID, measurement: measurement)
            return
        }
        releaseCancelKey()
        phase = .delivering
        if hasLiveWords { showPanel() }
        guard await admitDeliveryAfterGate(
            text: text, hasLiveWords: hasLiveWords, sessionID: sessionID, measurement: measurement,
            finalAudio: finalAudio) else { return }
        if !hasLiveWords { showPanel() }
        if let finalized = await finalizeBatchTranscriptIfAvailable(
            using: engine, hints: batchFinalizeHints(from: hints), sessionID: sessionID,
            finalAudio: finalAudio, mayOverlap: !hasLiveWords) {
            original = finalized
            text = textPolicy.applying(to: original)
            prepareHistory(original: original, text: text, dependencies: dependencies, spoken: spoken)
        }
        guard activeSessionID == sessionID, !Task.isCancelled else { return }
        guard DictationAssembler.hasLexicalContent(text) else {
            finishEmptyDelivery(sessionID: sessionID, measurement: measurement)
            return
        }
        if await correctsLastInsertion(original: original, sessionID: sessionID, dependencies: dependencies) { return }
        guard activeSessionID == sessionID, let delivery = await textToDeliver(
            text, original: original, sessionID: sessionID, dependencies: dependencies, capture: capture)
        else { return }
        await commitDelivery(
            delivery, cleanText: text, destination: destination, sessionID: sessionID, dependencies: dependencies)
    }

    private func admitDeliveryAfterGate(
        text: String, hasLiveWords: Bool, sessionID: UUID, measurement: DictationSessionMeasurementRecorder?,
        finalAudio: DictationFinalAudioBuffer?
    ) async -> Bool {
        guard !yieldsToHandoff, sessionLease?.revalidate() != false else {
            finalAudio?.clear()
            if hasLiveWords {
                refuseDelivery(text, sessionID: sessionID)
            } else {
                finishEmptyDelivery(sessionID: sessionID, measurement: measurement)
            }
            return false
        }
        if let gate = analysis.gate {
            let verdict = await gate.verdict()
            // Words only the batch pass would write need positive evidence of speech.
            if verdict == .noSpeech || (!hasLiveWords && verdict != .speech) {
                finalAudio?.clear()
                guard activeSessionID == sessionID else { return false }
                if hasLiveWords {
                    presentNoSpeech(text, id: sessionID)
                } else {
                    finishEmptyDelivery(sessionID: sessionID, measurement: measurement)
                }
                return false
            }
        }
        return activeSessionID == sessionID && !Task.isCancelled
    }

    private func commitDelivery(
        _ delivery: DictationDeliveryText, cleanText: String, destination: CapturedDictationDestination,
        sessionID: UUID, dependencies: DictationSessionDependencies
    ) async {
        var delivery = delivery
        // A rewrite of the plain form keeps no list to undo.
        if textPolicy.formatsLists || delivery.text == cleanText { delivery.lists = sessionListForms() }
        let delivered = delivery.text
        let learnsEdits = textPolicy.mode.appliesCleanRules && delivered == cleanText
            && dependencies.admissionKind == .global && !dependencies.deliversInternally
        destination.armEditAnchors(learnsEdits)
        measurement?.record(.deliveryStarted)
        let stillOwner = dispatchesInsert(sessionID: sessionID)
        let result = stillOwner ? await destination.insert(delivered) : .refused(.ownershipChanged)
        measurement?.finishDelivery(result)
        guard activeSessionID == sessionID else { return }
        completeSession(id: sessionID)
        deliveryID = sessionID
        presentDelivery(result, delivery, id: sessionID, canLearnEdits: learnsEdits)
    }

    private func finishEmptyDelivery(
        sessionID: UUID, measurement: DictationSessionMeasurementRecorder?
    ) {
        guard activeSessionID == sessionID else { return }
        let onEnd = dependencies?.onInternalSessionEnded
        measurement?.finish(.empty)
        completeSession(id: sessionID)
        destination = nil
        dependencies = nil
        phase = .idle
        panel.close()
        onEnd?(.empty)
    }

    private func batchFinalizeHints(from hints: TranscriptionHints) -> TranscriptionHints {
        guard textPolicy.mode.appliesCleanRules, !textPolicy.ephemeralVocabulary.isEmpty else { return hints }
        var enriched = hints
        enriched.vocabulary = DictationScreenVocabulary.recognitionTerms(
            personal: hints.vocabulary, screen: textPolicy.ephemeralVocabulary)
        return enriched
    }

    private func finalizeBatchTranscriptIfAvailable(
        using engine: any TranscriptionEngine,
        hints: TranscriptionHints,
        sessionID: UUID,
        finalAudio: DictationFinalAudioBuffer?,
        mayOverlap: Bool
    ) async -> String? {
        // With no live words the pass is the only text there is, and each pass owns its own decoder.
        let held = batchFinalizationInFlight.map { $0.since.duration(to: .now) < Self.batchFinalizationStallCeiling }
        guard engine.supportsBatchFinalization,
              mayOverlap || held != true,
              activeSessionID == sessionID,
              let samples = finalAudio?.takeSamples()
        else {
            finalAudio?.clear()
            return nil
        }
        incrementalPolish.cancelRunning()
        // Run off @MainActor and decouple delivery from inference so an uninterruptible pass cannot exceed the budget.
        let passID = UUID()
        batchFinalizationInFlight = (passID, .now)
        let job = Task.detached(priority: .userInitiated) { [weak self] () async throws -> String? in
            defer {
                Task { @MainActor [weak self] in
                    if self?.batchFinalizationInFlight?.id == passID { self?.batchFinalizationInFlight = nil }
                }
            }
            return try await engine.transcribeFinalSamples(samples, hints: hints)
        }
        let finalized = (await DictationBoundedRace.awaitValue(
            job, budget: Self.batchFinalizeTimeout)).flatMap { $0 }
        guard let finalized,
              activeSessionID == sessionID,
              !Task.isCancelled,
              DictationAssembler.hasLexicalContent(finalized)
        else { return nil }
        applyFinalizedBatchTranscript(finalized)
        return finalized
    }
}
