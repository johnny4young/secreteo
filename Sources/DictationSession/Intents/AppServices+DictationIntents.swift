import DictationKit
import Foundation

/// Saved dictation texts for the Search Dictations Shortcut, behind the same
/// agent consent the MCP tools check: word matches first, then those close in meaning.
struct AppDictationIntentReader: SecreteoDictationReader {
    let store: any DictationHistoryStore
    var embedding: (any DictationTextEmbedding)?

    func dictationTexts(matching words: String, limit: Int) async throws -> [String]? {
        let filter = DictationRecordFilter(query: words)
        var read: DictationAgentRead<DictationSearchPage>
        do {
            // Words first: the model never sees an unshared query, nor one whose words fill the limit.
            read = try await store.searchDictationsForAgents(matching: filter, meaning: nil, offset: 0, limit: limit)
            if case .allowed(let search) = read, search.page.records.count < limit,
               let meaning = await DictationMeaningQuery.make(for: words, using: embedding) {
                read = try await store.searchDictationsForAgents(
                    matching: filter, meaning: meaning, offset: 0, limit: limit)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // A database this build cannot read; the error names no dictated text either way.
            throw SecreteoDictationIntentError.historyUnavailable
        }
        switch read {
        case .notAllowed: return nil
        case .allowed(let search): return search.page.records.map(\.text)
        }
    }
}

extension DictationController {
    /// Answers an intent through the same dependencies and admission as the shortcut,
    /// so it never starts while another app owns dictation.
    func performIntent(
        _ request: SecreteoAppIntentBridge.DictationRequest, using dependencies: DictationSessionDependencies
    ) -> SecreteoAppIntentBridge.DictationRequestOutcome {
        let store = dependencies.admissionKind == .practice ? practiceLastText : lastText
        let outcome = Self.dictationIntentOutcome(
            for: request,
            refusal: isActive ? nil : dependencies.admission.refusalNow(for: dependencies.admissionKind),
            phase: phase,
            hasPastableText: store.current != nil)
        guard outcome == .accepted else { return outcome }
        switch request {
        case .toggle:
            toggle(using: dependencies)
            return outcome
        case .pasteLast:
            if pasteLastDictation(using: dependencies) { return outcome }
            return dependencies.canInsert() ? .busy : .needsAccessibility
        }
    }

    func preflightTextDictationIntent(
        using dependencies: DictationSessionDependencies
    ) -> SecreteoAppIntentBridge.DictationRequestOutcome {
        if let refusal = dependencies.admission.refusalNow(for: .global) {
            return Self.dictationIntentOutcome(for: refusal)
        }
        if isActive || holdsProtectedRecovery || isRetryingDelivery {
            return .busy
        }
        return .accepted
    }

    static func dictationIntentOutcome(
        for refusal: DictationAdmissionRefusal
    ) -> SecreteoAppIntentBridge.DictationRequestOutcome {
        switch refusal {
        case .dictationOff: .dictationOff
        case .notOwner: .notOwner
        case .unavailable: .unavailable
        case .busy, .transferring: .busy
        }
    }

    static func dictationIntentOutcome(
        for request: SecreteoAppIntentBridge.DictationRequest,
        refusal: DictationAdmissionRefusal?,
        phase: DictationController.Phase,
        hasPastableText: Bool
    ) -> SecreteoAppIntentBridge.DictationRequestOutcome {
        if let refusal { return dictationIntentOutcome(for: refusal) }
        switch (request, phase) {
        case (_, .delivering), (.toggle, .recovery):
            return .busy
        case (.toggle, _):
            return .accepted
        case (.pasteLast, .preparing), (.pasteLast, .listening):
            return .busy
        case (.pasteLast, _):
            return hasPastableText ? .accepted : .nothingToPaste
        }
    }
}

extension DictationFeature {
    func installDictationIntents() {
        SecreteoAppIntentBridge.dictationHandler = { [weak self] request in
            self?.performDictationIntent(request) ?? .unavailable
        }
        SecreteoAppIntentBridge.textDictationHandler = { [weak self] in
            guard let self else { throw SecreteoDictationIntentError.unavailable }
            return try await self.performTextDictationIntent()
        }
        SecreteoAppIntentBridge.dictationReader = AppDictationIntentReader(
            store: history.store, embedding: history.semantic?.embedding)
    }

    /// Opens the history window for Open Dictations, including one asked for while launching.
    public func installDictationNavigation(openHistory: @escaping @MainActor () -> Void) {
        SecreteoAppIntentBridge.navigationHandler = { [weak self] in
            guard let self, case .dictations(let words)? = SecreteoAppIntentBridge.consumeNavigationRequest() else {
                return
            }
            history.show(search: words)
            openHistory()
        }
    }

    func performDictationIntent(
        _ request: SecreteoAppIntentBridge.DictationRequest
    ) -> SecreteoAppIntentBridge.DictationRequestOutcome {
        controller.performIntent(request, using: makeDictationSessionDependencies())
    }

    func performTextDictationIntent() async throws -> String {
        guard !selectionRewrite.capturesInstruction else {
            throw SecreteoDictationIntentError.busy
        }
        let base = unroutedDependencies()
        try controller.preflightTextDictationIntent(using: base).throwUnlessAccepted()
        return try await DictateTextIntentSession.run(on: controller) { onListeningReady, onText, onEnd in
            textDictationDependencies(
                from: base, onListeningReady: onListeningReady, onText: onText, onEnd: onEnd)
        }
    }

    func textDictationDependencies(
        from base: DictationSessionDependencies,
        onListeningReady: @escaping @MainActor () -> Void,
        onText: @escaping @MainActor (String) -> Void,
        onEnd: @escaping @MainActor (DictationInternalSessionEnd) -> Void
    ) -> DictationSessionDependencies {
        var dependencies = base
        dependencies.canInsert = { true }
        dependencies.captureDestination = {
            CapturedDictationDestination(
                name: L10n.text("Shortcuts dictation"),
                canRetry: false,
                insert: { text in
                    onText(text)
                    return .verified
                })
        }
        dependencies.locatePanelAnchor = { nil }
        dependencies.beginHistory = { nil }
        dependencies.recordStats = { _ in }
        dependencies.textModeOverride = .clean
        dependencies.deliversInternally = true
        dependencies.keepsRecoveryOnHandoff = false
        dependencies.polishDictation = { _, _, _, _, _ in .kept(.failed) }
        dependencies.translateDictation = { _, _, _ in .kept(.unsupported) }
        dependencies.triggersMayArm = { false }
        dependencies.makeSpaceMuteMonitor = { _ in nil }
        let pause = DictationAutoStop.pause(in: base.defaults)
        dependencies.makePauseDetector = { [weak self] onPause in
            guard let self else { return nil }
            return DictationAutoStop.silero(
                acquire: { [weak self] in
                    guard let self else { throw CancellationError() }
                    return try await self.acquireSpeechDetector(channel: .microphone)
                },
                pause: pause, onPause: onPause)
        }
        dependencies.onListeningReady = onListeningReady
        dependencies.onInternalSessionEnded = onEnd
        return dependencies
    }

    /// A build or launch with no dictation still lists the actions, so they say why they do nothing.
    public static func answerIntentsWithoutDictation() {
        SecreteoAppIntentBridge.dictationHandler = { _ in .unavailable }
        SecreteoAppIntentBridge.textDictationHandler = { throw SecreteoDictationIntentError.unavailable }
        SecreteoAppIntentBridge.dictationReader = UnavailableSecreteoDictationReader(error: .unavailable)
        SecreteoAppIntentBridge.historyIsUnavailable = true
    }
}
