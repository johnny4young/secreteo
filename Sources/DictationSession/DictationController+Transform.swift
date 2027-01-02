import DictationKit
import Foundation
import LiveSpeech

/// The post-recognition steps that run between the speech gate and the paste.
enum DictationTransformKind: Equatable { case polish, translate }

enum DictationTransformResult: Equatable {
    case polish(DictationPolishOutcome)
    case chunkedPolish(DictationIncrementalPolishResult)
    case translation(DictationTranslationOutcome)
}

/// One pending transform: the delivery waiting for it, the task, its token and kind.
struct DictationPolishRun {
    var wait: CheckedContinuation<DictationTransformResult?, Never>?
    var task: Task<Void, Never>?
    var token: UUID?
    var kind: DictationTransformKind?
}

// A session override changes text policy, never preferences or destination authority.
extension DictationController {
    var isActive: Bool { phase == .preparing || phase == .listening || phase == .delivering }
    /// When the first audio arrived, for the compact indicator's elapsed time.
    var captureStartedAt: Date? { microphoneReadiness?.firstFrameAt }
    static let noticeFeedbackDuration: Duration = .seconds(4)
    /// How long a result stays: the pill with a correction, or only the menu bar face.
    static let resultFeedbackDuration: Duration = .milliseconds(1600)
    /// A failure, or a correction offered to learn, stays long enough to read and act on.
    static let failureFeedbackDuration: Duration = .seconds(6)
    /// Listening while the model still loads; the relay holds the speech.
    var isLoadingModel: Bool { loadingModelSessionID != nil && loadingModelSessionID == activeSessionID }
    var textMode: DictationTextMode { textPolicy.mode }
    var canChangeTextMode: Bool {
        isActive && activeSessionID != nil && !textPolicySealed && stopTask == nil
            && stopIssuedSessionID != activeSessionID && dependencies?.answersCaller != true
    }

    func selectTextMode(_ mode: DictationTextMode) {
        guard canChangeTextMode else { return }
        textModeManuallyChosen = true
        oneShot.mode = nil
        textPolicy.mode = mode
        if mode.appliesCleanRules {
            if screenVocabularyTask == nil, !screenVocabularySettled,
               let dependencies, let sessionID = activeSessionID {
                beginScreenVocabularyRead(
                    sessionID: sessionID, dependencies: dependencies, processID: destination?.processID)
            }
        } else {
            cancelScreenVocabularyRead()
        }
        updateCursorContextReadForCurrentMode()
        handleIncrementalPolishPolicyChange()
    }

    var textChoice: DictationTextChoice { textPolicy.choice }
    var translationTarget: DictationTranslationTarget { textPolicy.translationTarget }

    func selectTranslationTarget(_ target: DictationTranslationTarget) {
        guard canChangeTextMode else { return }
        translationManuallyChosen = true
        textPolicy.translationTarget = target
    }

    /// The recipes read when this session started, for the strip's choice.
    var availableRecipes: [DictationRecipe] { textPolicy.recipes }

    func selectTextChoice(_ choice: DictationTextChoice) {
        guard canChangeTextMode else { return }
        textModeManuallyChosen = true
        oneShot.mode = nil
        textPolicy.mode = choice.mode
        textPolicy.recipeID = choice.recipeID
        if choice.mode.appliesCleanRules {
            if screenVocabularyTask == nil, !screenVocabularySettled,
               let dependencies, let sessionID = activeSessionID {
                beginScreenVocabularyRead(
                    sessionID: sessionID, dependencies: dependencies, processID: destination?.processID)
            }
        } else {
            cancelScreenVocabularyRead()
        }
        updateCursorContextReadForCurrentMode()
        handleIncrementalPolishPolicyChange()
    }

    static func textPolicy(
        for dependencies: DictationSessionDependencies, destination: CapturedDictationDestination
    ) -> DictationTextPreferenceSnapshot {
        var policy = DictationTextPreferences.snapshot(
            in: dependencies.defaults, bundleIdentifier: destination.bundleIdentifier,
            activeDomain: destination.activeDomain)
        policy.lexicon = dependencies.lexicon
        if let mode = dependencies.textModeOverride {
            policy.mode = mode
            policy.recipeID = nil
        }
        // An internal receiver takes the words as spoken; nothing is pasted to translate.
        if dependencies.deliversInternally { policy.translationTarget = .off }
        return policy
    }

    /// Polish rewrites inside `.delivering`, so every delivering guard still applies.
    var isPolishing: Bool { polishRun.token != nil && polishRun.kind == .polish }
    var isTranslating: Bool { polishRun.token != nil && polishRun.kind == .translate }

    /// Escape or the strip: paste the clean text now.
    /// Skips polish or translation, whichever is running.
    func skipPolish() {
        guard isPolishing || isTranslating else { return }
        incrementalPolish.cancel()
        endPolish(nil)
    }

    /// The mic keeps capturing this long after the finish gesture, so the tail of the
    /// last word survives; stopping on the release clips it mid-phoneme.
    private static let stopTail: Duration = .milliseconds(250)

    /// False when the stop itself was cancelled. Silence after the gesture ends the wait early.
    static func stopTailEnded(
        wait: @escaping @MainActor (Duration) async throws -> Void, silence: DictationTrailingSilence
    ) async -> Bool {
        let tail = Task { @MainActor in try await wait(stopTail) }
        silence.onSilence { tail.cancel() }
        let outcome = await withTaskCancellationHandler { await tail.result } onCancel: { tail.cancel() }
        if Task.isCancelled { return false }
        if case .success = outcome { return true }
        // The tail was cancelled but the stop was not: only the silence callback does that.
        return silence.isSilent
    }

    /// Second hotkey press or release of a held trigger: stop the mic; the drained stream delivers.
    func finishAndInsert(isHeld: Bool = false) {
        guard phase == .preparing || phase == .listening else { return }
        guard stopTask == nil else { return }
        measurement?.record(.stopRequested)
        incrementalPolish.stopDispatching()
        guard DictationCapturePolicy.finishDecision(
            captureStartedAt: microphoneReadiness?.firstFrameAt,
            now: sessionClock?() ?? Date(), isHeld: isHeld) == .stopAfterTail
        else {
            cancel()
            return
        }
        guard let sessionID = activeSessionID else {
            cancel()
            return
        }
        let microphone = self.microphone
        guard let dependencies else {
            cancel()
            return
        }
        let playCue = dependencies.playCue
        let waitForTail = dependencies.waitForStopTail
        let silence = analysis.tail
        disarmSpaceMuteForCaptureEnd(keepAudioMutedForStopTail: true)
        silence.finishRequested()
        // A stopping session is past preparing, so a later press or handoff cannot discard its words.
        if phase == .preparing { phase = .listening }
        stopTask = Task { [weak self] in
            guard await Self.stopTailEnded(wait: waitForTail, silence: silence) else { return }
            guard let self, self.activeSessionID == sessionID else { return }
            self.measurement?.noteTail(silence.report)
            self.stopIssuedSessionID = sessionID
            self.unmuteSpaceMuteAfterStopTail()
            await microphone?.stop()
            playCue(.stop)
        }
        dependencies.onStopRequested()
    }
}

// Polish, translation, and session-owned auxiliaries (Escape key, speech gate, pause auto-stop).
extension DictationController {
    /// The clean text after Polish and translation when they apply; nil when the session ended.
    func textToDeliver(
        _ clean: String, original: String, sessionID: UUID, dependencies: DictationSessionDependencies,
        capture: DictationCaptureOwnership
    ) async -> DictationDeliveryText? {
        guard textPolicy.mode == .polish || textPolicy.translationTarget != .off else {
            return DictationDeliveryText(text: clean)
        }
        // The microphone is done. Below the live-capture memory floor, no local model has run before this.
        capture.end()
        var delivery = DictationDeliveryText(text: clean)
        if textPolicy.mode == .polish {
            guard let polished = await polish(clean, original: original, sessionID: sessionID,
                                              dependencies: dependencies) else { return nil }
            delivery = polished
        }
        guard textPolicy.translationTarget != .off else { return delivery }
        guard let translated = await translate(delivery.text, sessionID: sessionID, dependencies: dependencies)
        else { return nil }
        guard translated != delivery.text else { return delivery }
        // History keeps the mode that produced the text before translation.
        let unpolishedMode: DictationTextMode = textPolicy.mode == .literal ? .literal : .clean
        let mode = delivery.alternate != nil ? DictationTextMode.polish : unpolishedMode
        reviseHistory(text: translated, original: original, mode: mode)
        return DictationDeliveryText(text: translated, alternate: delivery.text, alternateIsOriginal: true)
    }

    /// Nil when the session ended meanwhile. A skip, Escape or the strip's button,
    /// pastes the clean text at once; the rewrite is abandoned, never awaited.
    private func polish(
        _ clean: String, original: String, sessionID: UUID, dependencies: DictationSessionDependencies
    ) async -> DictationDeliveryText? {
        guard let contextTerms = await settleCursorContext(sessionID: sessionID, dependencies: dependencies) else {
            return nil
        }
        let recipe = textPolicy.polishRecipe?.instruction
        // A recipe shapes the whole text: per chunk, an email would greet the reader several times.
        if recipe == nil, incrementalPolish.splits(clean) {
            return await polishChunked(
                clean, original: original, contextTerms: contextTerms, sessionID: sessionID,
                dependencies: dependencies)
        }
        incrementalPolish.cancel()
        let replacements = textPolicy.replacements
        let vocabulary = textPolicy.effectiveVocabulary
        let literalPhrases = textPolicy.literalPhrases(in: original)
        let writesAmounts = textPolicy.writesAmounts
        let end = await runTransform(.polish, sessionID: sessionID, dependencies: dependencies) {
            .polish(await PolishDictation.$writesAmounts.withValue(writesAmounts) {
                await PolishDictation.$mayStartList.withValue(false) {
                    await PolishDictation.$contextTerms.withValue(contextTerms) {
                        await dependencies.polishDictation(clean, replacements, vocabulary, recipe, literalPhrases)
                    }
                }
            })
        }
        switch end {
        case .ended:
            return nil
        case .finished(.polish(.polished(let polished))):
            measurement?.notePolish(DictationSessionPolishDiagnostics(
                chunkCount: 1, reusedChunkCount: 0, fallbackReasons: []))
            reviseHistory(text: polished, original: original, mode: .polish)
            return DictationDeliveryText(text: polished, alternate: clean)
        case .finished(.polish(.kept(let skip))):
            measurement?.notePolish(DictationSessionPolishDiagnostics(
                chunkCount: 1, reusedChunkCount: 0, fallbackReasons: [skip.diagnosticTag]))
            polishNotice = Self.polishNotice(for: skip)
        case .skipped, .finished(.translation), .finished(.chunkedPolish):
            measurement?.notePolish(DictationSessionPolishDiagnostics(
                chunkCount: 1, reusedChunkCount: 0, fallbackReasons: ["skipped"]))
            polishNotice = L10n.text("Pasted without polish.")
        }
        reviseHistory(text: clean, original: original, mode: .clean)
        return DictationDeliveryText(text: clean)
    }

    private func polishChunked(
        _ clean: String, original: String, contextTerms: [String], sessionID: UUID,
        dependencies: DictationSessionDependencies
    ) async -> DictationDeliveryText? {
        let end = await runTransform(.polish, sessionID: sessionID, dependencies: dependencies) { [weak self] in
            guard let self else { return .polish(.kept(.failed)) }
            let result = await self.runChunkedPolish(
                clean, original: original, contextTerms: contextTerms, dependencies: dependencies)
            return .chunkedPolish(result)
        }
        switch end {
        case .ended:
            return nil
        case .finished(.chunkedPolish(let result)):
            incrementalPolish.cancel()
            measurement?.notePolish(DictationSessionPolishDiagnostics(
                chunkCount: result.chunkCount,
                reusedChunkCount: result.reusedChunkCount,
                fallbackReasons: result.skips.map(\.diagnosticTag)))
            let missed = result.skips.first { $0 != .tooShort }
            guard result.polishedChunkCount > 0 else {
                polishNotice = missed.flatMap(Self.polishNotice(for:))
                break
            }
            polishNotice = missed.map { _ in L10n.text("Only part of the text was polished.") }
            reviseHistory(text: result.text, original: original, mode: .polish)
            return DictationDeliveryText(text: result.text, alternate: clean)
        case .skipped:
            measurement?.notePolish(DictationSessionPolishDiagnostics(
                chunkCount: 0, reusedChunkCount: 0, fallbackReasons: ["skipped"]))
            polishNotice = L10n.text("Pasted without polish.")
        case .finished(.polish), .finished(.translation):
            polishNotice = L10n.text("Pasted without polish.")
        }
        reviseHistory(text: clean, original: original, mode: .clean)
        return DictationDeliveryText(text: clean)
    }

    /// The text untouched unless the system translator produced the target language.
    private func translate(
        _ text: String, sessionID: UUID, dependencies: DictationSessionDependencies
    ) async -> String? {
        guard let target = textPolicy.translationTarget.languageCode else { return text }
        let source = sessionLanguage ?? SpokenLanguageDetector.dictationLanguage(in: text)
        let end = await runTransform(.translate, sessionID: sessionID, dependencies: dependencies) {
            .translation(await dependencies.translateDictation(text, source, target))
        }
        switch end {
        case .ended:
            return nil
        case .finished(.translation(.translated(let translated))):
            return translated
        case .finished(.translation(.kept(let skip))):
            appendNotice(Self.translationNotice(for: skip))
        case .skipped, .finished(.polish), .finished(.chunkedPolish):
            appendNotice(L10n.text("Pasted without translation."))
        }
        return text
    }

    private func appendNotice(_ notice: String?) {
        guard let notice else { return }
        polishNotice = [polishNotice, notice].compactMap { $0 }.joined(separator: " ")
    }

    private enum TransformEnd { case ended, skipped, finished(DictationTransformResult) }

    /// One bounded step with "Polishing…" or "Translating…" in the strip and Escape to skip it.
    private func runTransform(
        _ kind: DictationTransformKind, sessionID: UUID, dependencies: DictationSessionDependencies,
        work: @escaping @MainActor () async -> DictationTransformResult
    ) async -> TransformEnd {
        let token = UUID()
        polishRun.token = token
        polishRun.kind = kind
        showPanel()
        armPolishSkipKey(dependencies, sessionID: sessionID)
        let result: DictationTransformResult? = await withCheckedContinuation { continuation in
            polishRun.wait = continuation
            polishRun.task = Task { [weak self] in
                let result = await work()
                guard let self, self.polishRun.token == token else { return }
                self.endPolish(result)
            }
        }
        // Only a live session owns the key: a cancel already released this one's.
        guard activeSessionID == sessionID else { return .ended }
        releaseCancelKey()
        return result.map(TransformEnd.finished) ?? .skipped
    }

    /// Resumes the waiting delivery once; a late result after a skip is dropped.
    private func endPolish(_ result: DictationTransformResult?) {
        if result == nil { polishRun.task?.cancel() }
        let wait = polishRun.wait
        polishRun = DictationPolishRun()
        wait?.resume(returning: result)
    }

    func resetPolicyForNewSession() {
        textPolicySealed = false
        textModeManuallyChosen = false
        translationManuallyChosen = false
        recognizerLanguageBound = false
        screenVocabularySettled = false
    }

    func beginSessionReaders(
        sessionID: UUID,
        destination: CapturedDictationDestination,
        dependencies: DictationSessionDependencies
    ) {
        beginScreenVocabularyRead(sessionID: sessionID, dependencies: dependencies, processID: destination.processID)
        beginCursorContextRead(dependencies: dependencies, destination: destination)
        beginBrowserDomainRead(sessionID: sessionID, destination: destination, dependencies: dependencies)
    }

    func cancelSessionReaders() {
        cancelScreenVocabularyRead()
        cancelCursorContextRead()
        cancelBrowserDomainRead()
    }

    func beginBrowserDomainRead(
        sessionID: UUID,
        destination: CapturedDictationDestination,
        dependencies: DictationSessionDependencies
    ) {
        cancelBrowserDomainRead()
        guard destination.activeDomain == nil else {
            destination.domainTask?.cancel()
            return
        }
        guard let task = destination.domainTask else { return }
        browserDomainTask = task
        browserDomainWatcher = Task { @MainActor [weak self] in
            let host = await task.value
            guard let self, self.activeSessionID == sessionID, !Task.isCancelled else { return }
            self.browserDomainTask = nil
            self.browserDomainWatcher = nil
            guard let host else { return }
            self.applyResolvedBrowserDomain(host, sessionID: sessionID, atDelivery: false, dependencies: dependencies)
        }
    }

    func cancelBrowserDomainRead() {
        browserDomainWatcher?.cancel()
        browserDomainWatcher = nil
        browserDomainTask?.cancel()
        browserDomainTask = nil
    }

    func settleBrowserLanguage(sessionID: UUID, dependencies: DictationSessionDependencies) async {
        guard browserDomainTask != nil,
              DictationTextPreferences.domainProfilesSetLanguage(
                  in: dependencies.defaults, for: destination?.bundleIdentifier) else { return }
        await settleBrowserDomain(sessionID: sessionID, dependencies: dependencies, atDelivery: false)
    }

    func settleBrowserDomain(
        sessionID: UUID, dependencies: DictationSessionDependencies,
        atDelivery: Bool = true
    ) async {
        guard let task = browserDomainTask else { return }
        browserDomainWatcher?.cancel()
        browserDomainWatcher = nil
        defer {
            if browserDomainTask == task { browserDomainTask = nil }
        }
        let budget = atDelivery
            ? browserDomainAwaitBudget
            : max(browserDomainAwaitBudget, DictationBrowserURLReader.languageAwaitBudget)
        let host = await DictationBrowserURLReader.awaitHost(task, budget: budget)
        guard !Task.isCancelled, activeSessionID == sessionID, let host else { return }
        applyResolvedBrowserDomain(host, sessionID: sessionID, atDelivery: atDelivery, dependencies: dependencies)
    }

    private func applyResolvedBrowserDomain(
        _ host: String, sessionID: UUID, atDelivery: Bool,
        dependencies: DictationSessionDependencies
    ) {
        guard activeSessionID == sessionID, !textPolicySealed, var current = destination else { return }
        current.activeDomain = host
        current.applyResolvedDomain(host)
        destination = current
        let existingEphemeral = textPolicy.ephemeralVocabulary
        let existingLanguage = textPolicy.languageOverride
        var updated = Self.textPolicy(for: dependencies, destination: current)
        updated.ephemeralVocabulary = existingEphemeral
        if recognizerLanguageBound {
            updated.languageOverride = existingLanguage
        } else {
            sessionLanguage = dependencies.resolvedLanguage(languageOverride: updated.languageOverride)
        }
        if textModeManuallyChosen {
            updated.mode = textPolicy.mode
            updated.recipeID = textPolicy.recipeID
        }
        if translationManuallyChosen { updated.translationTarget = textPolicy.translationTarget }
        if !updated.mode.appliesCleanRules { cancelScreenVocabularyRead() }
        if updated.mode != .polish { cancelCursorContextRead() }
        textPolicy = updated
        // At delivery a fresh read would only add its own wait to the domain's.
        if !atDelivery, updated.mode.appliesCleanRules, screenVocabularyTask == nil, !screenVocabularySettled {
            beginScreenVocabularyRead(sessionID: sessionID, dependencies: dependencies, processID: current.processID)
        }
        if !atDelivery, updated.mode == .polish, cursorContextTask == nil {
            beginCursorContextRead(dependencies: dependencies, destination: current)
        }
        handleIncrementalPolishPolicyChange()
    }

    func beginScreenVocabularyRead(
        sessionID: UUID, dependencies: DictationSessionDependencies, processID: pid_t?
    ) {
        cancelScreenVocabularyRead()
        guard DictationScreenVocabularyReader.shouldRead(
                  in: dependencies.defaults, mode: textPolicy.mode),
              !dependencies.deliversInternally,
              let processID, processID > 0 else { return }
        let read = dependencies.readScreenVocabulary
        let readerTask = Task { await read(processID) }
        screenVocabularyTask = readerTask
        screenVocabularyWatcher = Task { @MainActor [weak self] in
            let terms = await readerTask.value
            guard let self, self.activeSessionID == sessionID, !Task.isCancelled,
                  self.screenVocabularyTask == readerTask else { return }
            self.screenVocabularyTask = nil
            self.screenVocabularyWatcher = nil
            self.screenVocabularySettled = true
            guard !self.textPolicySealed, self.textPolicy.mode.appliesCleanRules else { return }
            self.textPolicy.ephemeralVocabulary = terms
            self.handleIncrementalPolishPolicyChange()
        }
    }

    func cancelScreenVocabularyRead() {
        screenVocabularyWatcher?.cancel()
        screenVocabularyWatcher = nil
        screenVocabularyTask?.cancel()
        screenVocabularyTask = nil
        screenVocabularySettled = false
    }

    func settleScreenVocabulary(sessionID: UUID) async {
        guard let readerTask = screenVocabularyTask else { return }
        screenVocabularyWatcher?.cancel()
        screenVocabularyWatcher = nil
        screenVocabularyTask = nil
        screenVocabularySettled = true
        guard textPolicy.mode.appliesCleanRules else {
            readerTask.cancel()
            return
        }
        let terms = await DictationBoundedRace.awaitValue(
            readerTask, budget: DictationScreenVocabularyReader.deliveryAwaitBudget) ?? []
        guard !Task.isCancelled, activeSessionID == sessionID else { return }
        textPolicy.ephemeralVocabulary = terms
        handleIncrementalPolishPolicyChange()
    }

    private func updateCursorContextReadForCurrentMode() {
        if textPolicy.mode == .polish {
            if cursorContextTask == nil, let dependencies, let destination {
                beginCursorContextRead(dependencies: dependencies, destination: destination)
            }
        } else {
            cancelCursorContextRead()
        }
    }

    func beginCursorContextRead(
        dependencies: DictationSessionDependencies,
        destination: CapturedDictationDestination
    ) {
        cancelCursorContextRead()
        guard DictationCursorContextReader.shouldRead(in: dependencies.defaults, mode: textPolicy.mode),
              DictationPolishEngine.keepsTextOnThisMac(in: dependencies.defaults, capability: .current()),
              !dependencies.deliversInternally,
              !dependencies.isSecureEventInputEnabled(),
              let processID = destination.processID,
              DictationCursorContextReader.isPermittedProcess(elementPID: processID),
              let element = destination.cursorContextElement else { return }
        let read = dependencies.readCursorContext
        cursorContextTask = Task { await read(processID, element) }
    }

    func cancelCursorContextRead() {
        cursorContextTask?.cancel()
        cursorContextTask = nil
    }

    /// The hints to polish with, or nil when the session ended meanwhile.
    private func settleCursorContext(sessionID: UUID, dependencies: DictationSessionDependencies) async -> [String]? {
        guard let readerTask = cursorContextTask else {
            return (!Task.isCancelled && activeSessionID == sessionID) ? [] : nil
        }
        defer {
            readerTask.cancel()
            if cursorContextTask == readerTask { cursorContextTask = nil }
        }
        let terms = await DictationBoundedRace.awaitValue(
            readerTask, budget: DictationCursorContextReader.deliveryAwaitBudget) ?? []
        guard !Task.isCancelled, activeSessionID == sessionID else { return nil }
        guard !terms.isEmpty, !dependencies.isSecureEventInputEnabled(),
              destination?.matchesCapturedFocus() == true else { return [] }
        return terms
    }

    func abandonPolish() {
        endPolish(nil)
        polishNotice = nil
    }

    private static func translationNotice(for skip: DictationTranslationSkip) -> String? {
        switch skip {
        case .sameLanguage:
            nil
        case .unknownLanguage:
            L10n.text("Pasted without translation: the dictation's language was not clear.")
        case .notInstalled:
            L10n.text("Pasted without translation: download the languages in Settings first.")
        case .unsupported:
            L10n.text("Pasted without translation: this language pair is not available on this Mac.")
        case .unsupportedOS:
            L10n.text("Pasted without translation: on-device translation requires macOS 26 or later.")
        case .timedOut, .failed:
            L10n.text("Pasted without translation: the translator could not finish.")
        case .changedMeaning:
            L10n.text("Pasted without translation: the translation changed a fact, name or number.")
        }
    }

    private func armPolishSkipKey(_ dependencies: DictationSessionDependencies, sessionID: UUID) {
        releaseCancelKey()
        cancelKey = dependencies.registerCancelKey { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.activeSessionID == sessionID else { return }
                self.skipPolish()
            }
        }
    }

    private static func polishNotice(for skip: DictationPolishSkip) -> String? {
        switch skip {
        case .tooShort:
            nil
        case .tooLong:
            L10n.text("Pasted without polish: the dictation is too long to polish.")
        case .unavailable(let reason):
            L10n.format("Pasted without polish: %@", reason)
        case .timedOut:
            L10n.text("Pasted without polish: the rewrite took too long.")
        case .failed:
            L10n.text("Pasted without polish: the model could not rewrite it.")
        case .changedMeaning(.language):
            L10n.text("Pasted without polish: the rewrite changed the language.")
        case .changedMeaning:
            L10n.text("Pasted without polish: the rewrite changed a fact, name or number.")
        }
    }

    func armCancelKey(_ dependencies: DictationSessionDependencies, sessionID: UUID) {
        releaseCancelKey()
        cancelKey = dependencies.registerCancelKey { [weak self] in
            // Leave the Carbon callback before its own registration is removed.
            Task { @MainActor [weak self] in
                guard let self, self.activeSessionID == sessionID,
                      self.phase == .preparing || self.phase == .listening else { return }
                self.cancel()
            }
        }
    }

    func releaseCancelKey() {
        cancelKey?.unregister()
        cancelKey = nil
    }

    func releaseSpeechGate() {
        analysis.cancel()
        analysis = DictationSessionAnalysis()
    }

    /// A tap-started dictation ends itself after a pause; a held trigger never does.
    func stopAfterPause(sessionID: UUID) {
        guard isHandsFreeListening(sessionID: sessionID) else { return }
        if spaceMute.isAudioMuted || spaceMute.isVisuallyMuted {
            analysis.pause?.rearm()
            return
        }
        finishAndInsert()
    }

    /// No paste: the text stays reachable for Copy in case speech was missed.
    func presentNoSpeech(_ text: String, id: UUID) {
        measurement?.finish(.noSpeech)
        let lists = sessionListForms()
        let onEnd = dependencies?.onInternalSessionEnded
        completeSession(id: id)
        if closesInternalDelivery() {
            onEnd?(.noSpeech)
            return
        }
        deliveryID = id
        destination = nil
        cancelFeedbackDismissal()
        copyStatus = .idle
        recoveryText = text
        holdRecoveryForUpdate()
        sessionLastText.remember(text, lists: lists)
        phase = .noSpeech
        showPanel()
    }
}
