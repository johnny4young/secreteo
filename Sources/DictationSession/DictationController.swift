import AppKit
import MicCapture
import Carbon.HIToolbox
import Foundation
import Observation
import DictationKit
import LiveSpeech
import SpeechCore

/// System-wide dictation: trigger anywhere, speak, trigger again. The transcript lands in
/// the field captured at start, or stays available for recovery. Microphone only. Audio
/// never reaches disk; text is kept as Paste last in memory and, with history on, as one row.
@MainActor
@Observable
final class DictationController {
    static let defaultsKey = "globalDictationEnabled"
    /// "auto" (or absent) lets the multilingual engine detect; "es"/"en"
    /// request the backend's script-aware filter.
    static let languageKey = "dictationLanguage"
    /// Bilingual hesitation-filler removal; on by default — polished text
    /// is the point of dictation, and the filter only ever drops tokens
    /// that are meaningless in both languages.
    static let fillerFilterKey = "dictationFillerFilter"
    /// The deterministic replacement rules as one JSON string
    /// (`DictationTextRules` codec).
    static let replacementsKey = "dictationReplacements"
    static let vocabularyKey = "customVocabulary"

    static func fillerFilterEnabled(in defaults: UserDefaults) -> Bool {
        (defaults.object(forKey: fillerFilterKey) as? Bool) ?? true
    }

    enum Phase: Equatable {
        case idle
        case preparing
        case listening
        /// The paste is in flight: a second trigger can neither cancel nor restart it.
        case delivering
        case verified(Int)
        case dispatched(Int)
        /// The voice detector heard no speech; the text is offered, never pasted.
        case noSpeech
        case failed(String)
        case recovery(DictationDeliveryOutcome.Refusal)
    }

    var phase: Phase = .idle
    /// Rows confirmed by the engine so far (coalesced, echo-trimmed).
    private(set) var confirmedText = ""
    /// The still-changing tail of what's being said.
    private(set) var partialText = ""
    /// Mic peak with fast attack and slow decay, like a VU meter.
    var micLevel: Float = 0
    var microphoneNotice: String?
    var loadingModelSessionID: UUID?
    /// Why the last delivery kept its clean text; nil when it was polished or not asked to be.
    var polishNotice: String?
    /// What a spoken correction changed, shown instead of the inserted-words line.
    var correctionSummary: String?
    var learnableCorrection: DictationLearnableCorrection?
    @ObservationIgnored var onDictionaryLearned: (@MainActor () -> Void)?
    @ObservationIgnored var lastInsertion: DictationInsertion?
    /// Observed: the strip shows "Polishing…" while a rewrite is pending.
    var polishRun = DictationPolishRun()
    @ObservationIgnored var dispatched: (id: UUID, slept: Bool)?

    /// The app that was frontmost when dictation started — where the text
    /// will land. The strip shows it so you never dictate "blind".
    var targetApp: String?
    /// The caret or pointer the strip opens beside, read with the destination.
    var panelAnchor: DictationPanelAnchor?
    var expandedSessionID: UUID?

    enum CopyStatus: Equatable { case idle, copied, failed }
    var recoveryText = "" {
        didSet {
            recoveryDelivery = nil
            recoveryIsOnlyCopy = false
        }
    }
    /// True when Paste last holds other words, so replacing the card would lose these.
    @ObservationIgnored var recoveryIsOnlyCopy = false
    /// What Reinsert sends again. Kept only while `recoveryText` is; set after it.
    @ObservationIgnored var recoveryDelivery: DictationDeliveryText?
    /// Unresolved recovery words hold an accepted update's relaunch, since memory is their only copy.
    @ObservationIgnored var releaseRecoveryHold: (@MainActor () -> Void)?
    var copyStatus: CopyStatus = .idle
    var isRetryingDelivery = false
    var destination: CapturedDictationDestination?
    var dependencies: DictationSessionDependencies?
    var deliveryID: UUID?
    private(set) var history: DictationHistorySession?
    let historyFailure = DictationHistoryFailure()
    var statsDraft: DictationStatsDraft?
    @ObservationIgnored var retryDeliveryTask: Task<Void, Never>?

    let shortcut = DictationShortcut()
    private var mousePTT: MouseButtonPTT?
    private var mousePTTButton: Int?
    /// True while the active session was started by the mouse button, so
    /// only that button's release may deliver (`MousePTTGesture`).
    var mouseOwnsSession = false
    /// True while the active session was started by the secondary one-shot trigger.
    var secondaryOwnsSession = false
    var sessionModeOverride: DictationTextMode?
    var modifierTrigger = ModifierTriggerState()
    var spaceMute = SpaceMuteTriggerState()
    var microphone: (any AudioCaptureSource)?
    private var feed: AsyncStream<AudioChunk>.Continuation?
    private var session: Task<Void, Never>?
    var stopTask: Task<Void, Never>?
    var stopIssuedSessionID: UUID?
    private var relayEndedSessionID: UUID?
    @ObservationIgnored let feedback = DictationFeedbackTimer()
    @ObservationIgnored var editLearningTask: Task<Void, Never>?
    var pressedSessionID: UUID?
    var sessionFeedbackWait: (@MainActor (Duration) async throws -> Void)?
    private(set) var activeSessionID: UUID?
    var measurement: DictationSessionMeasurementRecorder?
    /// The lane that transcribed this session, which can differ from the preference.
    @ObservationIgnored private(set) var sessionEngine: LiveSpeechSelection?
    /// Snapshotted at session start so ASR, History, and Translation agree even if settings change mid-session.
    @ObservationIgnored var sessionLanguage: String?
    var textPolicy = DictationTextPreferenceSnapshot.inert
    /// Set once delivery has prepared its text; a later panel choice could not apply.
    /// Only `start` clears it: between sessions `canChangeTextMode` is already false.
    var textPolicySealed = false
    let panel = DictationPanelController()
    let presentsPanel: Bool
    var sessionClock: (() -> Date)?
    @ObservationIgnored var cancelKey: (any GlobalHotkeyRegistration)?
    @ObservationIgnored var analysis = DictationSessionAnalysis()
    @ObservationIgnored var screenVocabularyTask: Task<[String], Never>?
    @ObservationIgnored var screenVocabularyWatcher: Task<Void, Never>?
    @ObservationIgnored var screenVocabularySettled = false
    @ObservationIgnored var incrementalPolish = DictationIncrementalPolish()
    @ObservationIgnored var browserDomainTask: Task<String?, Never>?
    @ObservationIgnored var browserDomainWatcher: Task<Void, Never>?
    @ObservationIgnored var textModeManuallyChosen = false
    @ObservationIgnored var translationManuallyChosen = false
    @ObservationIgnored var recognizerLanguageBound = false
    @ObservationIgnored var browserDomainAwaitBudget: Duration = DictationBrowserURLReader.deliveryAwaitBudget
    /// The detached batch pass still unwinding, so repeated timeouts never pile up.
    @ObservationIgnored var batchFinalizationInFlight: (id: UUID, since: ContinuousClock.Instant)?

    let lastText: DictationLastText
    /// Practice words are not the user's last dictation, so they must not replace it.
    let practiceLastText: DictationLastText

    init(presentsPanel: Bool = true, lastText: DictationLastText? = nil) {
        self.presentsPanel = presentsPanel
        // A headless controller never watches system sleep or lock.
        self.lastText = lastText ?? DictationLastText(observesSystem: presentsPanel)
        practiceLastText = DictationLastText(observesSystem: presentsPanel)
        self.lastText.onClear = { [weak self] in self?.forgetDictatedText() }
        self.lastText.onSystemSleep = { [weak self] in self?.systemWillSleep() }
    }

    /// Arms/disarms the push-to-talk mouse button to match the Settings
    /// toggle AND the recorded button. Separate from `syncHotkey` because
    /// the event tap needs Accessibility trust the Carbon hotkey does not;
    /// setup can prompt explicitly and returning from System Settings retries
    /// a tap that could not be created while permission was absent.
    func syncMousePTT(
        services: AppServices,
        promptIfNeeded: Bool = false
    ) {
        let desiredButton = Self.armableMouseButton(services: services)
        if mousePTT != nil, mousePTTButton == desiredButton { return }

        // Rebinding or disabling while the mouse owns capture would otherwise
        // discard the matching release event and strand a listening session.
        if mouseOwnsSession {
            retireTriggerOwnedSession()
        }
        mousePTT?.invalidate()
        mousePTT = nil
        mousePTTButton = nil
        guard !services.usesTemporaryMeetingStore, let desiredButton else { return }

        // Configuring a system-wide mouse trigger is the earliest useful time
        // to explain its Accessibility requirement. A denied/pending prompt
        // leaves the keyboard hotkey intact; applicationDidBecomeActive retries
        // after the user returns from System Settings.
        if promptIfNeeded {
            _ = TextInserter.canInsert(promptIfNeeded: true)
        }
        guard let ptt = MouseButtonPTT(
            button: desiredButton,
            // Delivered FIFO onto the main queue from the background tap thread.
            onPress: { [weak self, weak services] in
                guard let self, let services else { return }
                self.handleMouse(.press) { self.start(services: services) }
            },
            onRelease: { [weak self, weak services] in
                guard let self, let services else { return }
                self.handleMouse(.release) { self.start(services: services) }
            })
        else { return }
        mousePTT = ptt
        mousePTTButton = desiredButton
    }

    /// Press-to-release lapse that separates a toggle TAP from a
    /// hold-to-talk gesture.
    static let holdThreshold: TimeInterval = 0.5
    var pressedAtUptime: TimeInterval?

    var microphoneReadiness: DictationMicrophoneReadiness?
    var sessionLease: DictationLease?
    var yieldsToHandoff = false
    var handoffGrace: Task<Void, Never>?

    /// Hotkey press: start listening, or finish-and-insert if already on.
    func toggle(using dependencies: DictationSessionDependencies) {
        if holdsProtectedRecovery { showPanel(); return }
        switch phase {
        case .idle, .failed, .verified, .dispatched, .noSpeech:
            start(using: dependencies)
        case .preparing:
            cancel()
        case .listening:
            finishAndInsert()
        case .delivering, .recovery:
            break
        }
    }

    func start(services: AppServices) {
        start(using: services.makeDictationSessionDependencies())
    }

    @discardableResult
    func start(using dependencies: DictationSessionDependencies) -> UUID? {
        // A global trigger cannot silently replace refused or interrupted words
        // waiting in recovery. A dispatched result was already sent: a new
        // dictation replaces it and never re-sends the old output.
        if holdsProtectedRecovery { showPanel(); return nil }
        guard phase != .delivering, let lease = acquireLeaseForStart(using: dependencies) else { return nil }
        discardPreviousDelivery()
        adopt(lease)
        self.dependencies = dependencies
        sessionFeedbackWait = dependencies.waitForFeedbackDismissal
        measurement = DictationSessionMeasurementRecorder.make(for: dependencies)
        pressedAtUptime = nil
        pressedSessionID = nil
        cancelFeedbackDismissal()
        // The paste needs Accessibility; ask BEFORE recording so the user
        // never dictates into a void.
        guard dependencies.canInsert() else {
            lease.release()
            self.dependencies = nil
            measurement?.finish(.permissionDenied)
            presentPermissionFailure(Self.accessibilityRequiredMessage, dependencies: dependencies)
            return nil
        }
        dependencies.sessionAdmitted()
        // Capture the destination BEFORE the non-activating panel appears —
        // the frontmost app is still the one the user will dictate into.
        let destination = dependencies.captureDestination()
        self.destination = destination
        targetApp = destination.name
        panelAnchor = dependencies.locatePanelAnchor()
        textPolicy = Self.textPolicy(for: dependencies, destination: destination)
        sessionModeOverride = dependencies.deliversInternally ? nil : dependencies.textModeOverride
        secondaryOwnsSession = false
        sessionLanguage = dependencies.resolvedLanguage(languageOverride: textPolicy.languageOverride)
        resetPolicyForNewSession()
        sessionEngine = nil
        phase = .preparing
        confirmedText = ""
        partialText = ""
        micLevel = 0
        microphoneNotice = nil
        polishNotice = nil
        correctionSummary = nil
        learnableCorrection = nil
        retireMicrophoneReadiness()
        stopTask?.cancel()
        stopTask = nil
        let sessionID = UUID()
        history = dependencies.beginHistory().map {
            DictationHistorySession(sessionID: sessionID, write: $0, pendingWrites: dependencies.pendingWrites)
        }
        activeSessionID = sessionID
        sessionClock = dependencies.now
        beginSessionReaders(sessionID: sessionID, destination: destination, dependencies: dependencies)
        configureIncrementalPolish(dependencies: dependencies)
        armCancelKey(dependencies, sessionID: sessionID)
        // Before the microphone opens, so the cue itself is never captured.
        dependencies.playCue(.start)
        showPanel()

        let capture = DictationCaptureOwnership(finish: dependencies.beginCapture())
        let measurement = self.measurement
        session = Task { [weak self] in
            await self?.runSession(
                id: sessionID, dependencies: dependencies, measurement: measurement, capture: capture)
            capture.end()
            await lease.releaseAfterDelivery()
            dependencies.onLeaseReleased()
        }
        return sessionID
    }

    private func runSession(
        id: UUID, dependencies: DictationSessionDependencies,
        measurement: DictationSessionMeasurementRecorder?, capture: DictationCaptureOwnership
    ) async {
        var microphone: (any AudioCaptureSource)?
        // Fixed-locale engines bind one language before loading; multilingual engines load immediately
        // and apply any website rule's language right before transcription hints are built.
        let acquisition = DictationRuntimeAcquisition { [weak self] in
            guard let self else { throw CancellationError() }
            if dependencies.acquireRuntimeForLanguage != nil {
                await self.settleBrowserLanguage(sessionID: id, dependencies: dependencies)
                guard self.activeSessionID == id else { throw CancellationError() }
                self.recognizerLanguageBound = true
            }
            return try await dependencies.runtimeAcquirer(language: self.sessionLanguage)()
        }
        await runCapture(
            id: id, dependencies: dependencies, measurement: measurement,
            acquisition: acquisition, capture: capture, microphone: &microphone)
        // The lease outlives catch-path native cleanup, never the session.
        acquisition.settle()
        // EOF can precede native teardown, and a cancelled session can overlap
        // its replacement. Retire only this source before releasing its owner.
        await microphone?.stop()
    }

    private func runCapture(
        id: UUID, dependencies: DictationSessionDependencies,
        measurement: DictationSessionMeasurementRecorder?,
        acquisition: DictationRuntimeAcquisition,
        capture: DictationCaptureOwnership,
        microphone: inout (any AudioCaptureSource)?
    ) async {
        var localFeed: AsyncStream<AudioChunk>.Continuation?
        var pump: Task<Void, Never>?
        // Its own buffer: a cancelled session can overlap its replacement's analysis.
        var finalAudio: DictationFinalAudioBuffer?
        do {
            let input = try await dependencies.authorizedMicrophone()
            guard activeSessionID == id else { return }
            microphone = input.source
            adoptSessionMicrophone(input, measurement: measurement)
            // Audio-first: speech during a cold load waits in the bounded relay.
            acquisition.start()
            let readiness = makeMicrophoneReadiness(id: id, dependencies: dependencies, measurement: measurement)
            defer { readiness.finish() }
            monitorCaptureFailure(input.source, id: id)
            readiness.beginDeadline(wait: dependencies.waitForFirstBufferDeadline)
            await input.warmUp()
            try Task.checkCancellation()
            let micStream = try await input.source.start()
            try Task.checkCancellation()
            guard activeSessionID == id else { throw CancellationError() }
            // Stream construction can precede its first hardware callback.
            // Only an admitted nonempty buffer starts the capture clock.
            measurement?.record(.microphoneReady)

            // Dictation has no durable original to replay. A bounded relay
            // remains safe only when every dropped chunk revokes delivery.
            let (audio, feed) = AsyncStream.makeStream(
                of: AudioChunk.self,
                bufferingPolicy: .bufferingNewest(DictationRelayPolicy.capacity))
            localFeed = feed
            self.feed = feed
            let analysis = installSessionAnalysis(id: id, dependencies: dependencies)
            finalAudio = analysis.finalAudio
            pump = startPump(
                readiness: readiness, stream: micStream, feed: feed, sessionID: id, measurement: measurement,
                mirror: analysis.offer)

            let runtime = try await awaitRuntime(acquisition, id: id, measurement: measurement)
            try await ensureRecognizerLanguageBound(sessionID: id, dependencies: dependencies)
            analysis.pause?.arm()
            dependencies.onListeningReady()
            syncSpaceMuteForActiveSession()
            let hints = dependencies.transcriptionHints(language: sessionLanguage)
            try await consumeCaptions(
                from: runtime.engine.transcribe(audio, hints: hints),
                sessionID: id, measurement: measurement)
            // Captions that end while audio still flows leave the rest untranscribed.
            if activeSessionID == id, relayEndedSessionID != id { throw rejectDelivery(id: id) }
            try await awaitCaptureCompletion(id: id, pump: pump, source: input.source)
            await deliver(
                sessionID: id, dependencies: dependencies, capture: capture,
                engine: runtime.engine, hints: hints, finalAudio: finalAudio)
        } catch {
            let cancelled = Task.isCancelled || activeSessionID != id
            let permissionDenied = (error as? DictationMicrophoneReadiness.Failure) == .permissionRequired
            measurement?.finish(cancelled ? .cancelled : (permissionDenied ? .permissionDenied : .pipelineFailed))
            finalAudio?.clear()
            await stopCapture(feed: localFeed, pump: pump, microphone: microphone)
            guard !Task.isCancelled, activeSessionID == id else { return }
            if let message = DictationMicrophoneReadiness.preparationMessage(for: error) {
                failSession(id: id, message: message, autoDismiss: false)
            } else if error is CancellationError {
                // Nothing was typed: keep it visible like a capture interruption.
                failSession(
                    id: id, message: LiveSpeechFailureMessage.dictation(DictationSessionError.unexpectedCompletion),
                    autoDismiss: false, keepsWords: true)
            } else {
                failSession(id: id, message: LiveSpeechFailureMessage.dictation(error), keepsWords: true)
            }
        }
    }

    /// Esc or the panel's cancel control: throw everything away.
    func cancel() {
        let onEnd = dependencies?.onInternalSessionEnded
        discardSession()
        onEnd?(.cancelled(keptWords: false))
    }

    private func discardSession() {
        cancelEditLearning()
        cancelScreenVocabularyRead()
        cancelBrowserDomainRead()
        incrementalPolish.cancel()
        releaseCancelKey()
        releaseSpeechGate()
        abandonPolish()
        retryDeliveryTask?.cancel()
        retryDeliveryTask = nil
        deliveryID = nil
        destination = nil
        dependencies = nil
        recoveryText = ""
        endRecoveryHold()
        targetApp = nil
        copyStatus = .idle
        isRetryingDelivery = false
        measurement?.finish(.cancelled)
        measurement = nil
        sessionFeedbackWait = nil
        activeSessionID = nil
        textPolicy = .inert
        sessionModeOverride = nil
        sessionClock = nil
        confirmedText = ""
        partialText = ""
        micLevel = 0
        retireMicrophoneReadiness()
        retireSpaceMute()
        mouseOwnsSession = false
        secondaryOwnsSession = false
        modifierTrigger.resetSessionState()
        stopTask?.cancel()
        stopTask = nil
        pressedAtUptime = nil
        pressedSessionID = nil
        cancelFeedbackDismissal()
        session?.cancel()
        session = nil
        let microphone = self.microphone
        Task { await microphone?.stop() }
        self.microphone = nil
        feed?.finish()
        feed = nil
        phase = .idle
        panel.close()
    }

    func applyFinalizedBatchTranscript(_ text: String) {
        confirmedText = text
        partialText = ""
    }

    func clearTranscript() {
        confirmedText = ""
        partialText = ""
    }

    func retireStopBookkeeping() {
        retireSpaceMute()
        microphone = nil
        feed = nil
        stopTask = nil
        retireMicrophoneReadiness()
    }
}

extension DictationController {
    func completeSession(id: UUID) {
        guard activeSessionID == id else { return }
        cancelScreenVocabularyRead()
        cancelBrowserDomainRead()
        incrementalPolish.cancel()
        releaseCancelKey()
        releaseSpeechGate()
        activeSessionID = nil
        textPolicy = .inert
        sessionModeOverride = nil
        sessionClock = nil
        pressedAtUptime = nil
        pressedSessionID = nil
        sessionFeedbackWait = nil
        session = nil
        retireSpaceMute()
        microphone = nil
        feed = nil
        stopTask = nil
        retireMicrophoneReadiness()
        mouseOwnsSession = false
        secondaryOwnsSession = false
        modifierTrigger.resetSessionState()
    }

    var holdsProtectedRecovery: Bool {
        switch phase {
        case .recovery: true
        case .failed: !recoveryText.isEmpty
        default: false
        }
    }

    /// - Parameter keepsWords: a capture failure leaves what was heard reachable for Copy
    ///   and Paste last, since nothing else can bring those words back.
    /// - Parameter renewsPasteLast: false leaves those words to Copy alone.
    func failSession(
        id: UUID, message: String, autoDismiss: Bool = true, keepsWords: Bool = false, renewsPasteLast: Bool = true
    ) {
        guard activeSessionID == id else { return }
        let ended = dependencies
        let wait: @MainActor (Duration) async throws -> Void = sessionFeedbackWait
            ?? { try await Task.sleep(for: $0) }
        let heard = keepsWords ? heardWords() : nil
        let lists = heard == nil ? nil : sessionListForms()
        completeSession(id: id)
        if heard == nil, let ended, ended.answersCaller {
            _ = closesInternalDelivery()
            ended.onInternalSessionEnded?(.failed(message, keptWords: false))
            return
        }
        destination = nil
        if heard != nil { deliveryID = id }
        keepAfterFailure(heard, lists: lists, renewsPasteLast: renewsPasteLast)
        phase = .failed(message)
        if heard != nil { showPanel() }
        if autoDismiss, heard == nil { scheduleFeedbackDismiss(after: Self.failureFeedbackDuration, wait: wait) }
        ended?.onInternalSessionEnded?(.failed(message, keptWords: heard != nil))
    }

    /// Ends a session whose transcription never settled; the words it showed stay for Copy.
    func timeOutSession(id: UUID, message: String) {
        guard activeSessionID == id else { return }
        measurement?.finish(.pipelineFailed)
        abandonCapture()
        failSession(id: id, message: message, autoDismiss: false, keepsWords: true)
    }

    private func abandonCapture() {
        session?.cancel()
        stopTask?.cancel()
        feed?.finish()
        let source = microphone
        Task { await source?.stop() }
    }

    private static var accessibilityRequiredMessage: String {
        L10n.text(
            // One-line UI copy.
            // swiftlint:disable:next line_length
            "Dictation needs the Accessibility permission to type into other apps — grant it in System Settings and try again.")
    }

    private func acquireLeaseForStart(using dependencies: DictationSessionDependencies) -> DictationLease? {
        switch dependencies.admission.acquire(dependencies.admissionKind) {
        case .success(let acquired):
            return acquired
        case .failure(.unavailable(.notReady(let missing))):
            handleReadinessRefusal(missing, dependencies: dependencies)
            return nil
        case .failure:
            return nil
        }
    }

    private func handleReadinessRefusal(_ missing: String, dependencies: DictationSessionDependencies) {
        dependencies.onReadinessRefusal(missing)
        // The caller gets the refusal instead of a panel.
        if dependencies.answersCaller { return }
        // Words still offered for Copy outrank the notice, which would dismiss them with it.
        guard recoveryText.isEmpty else { showPanel(); return }
        if missing == "accessibility" {
            _ = dependencies.canInsert()
            presentPermissionFailure(Self.accessibilityRequiredMessage, dependencies: dependencies)
        } else if missing == "microphone" {
            presentPermissionFailure(
                DictationMicrophoneReadiness.Failure.permissionRequired.message,
                dependencies: dependencies)
        }
    }

    private func presentPermissionFailure(_ message: String, dependencies: DictationSessionDependencies) {
        cancelFeedbackDismissal()
        phase = .failed(message)
        showPanel()
        scheduleFeedbackDismiss(after: Self.failureFeedbackDuration, wait: dependencies.waitForFeedbackDismissal)
    }

    private func systemWillSleep() {
        cancelEditLearning()
        // A dispatched edit or replay must finish its clipboard restore without reviving Paste last.
        if isRetryingDelivery, let deliveryID, dispatched?.id == deliveryID {
            dispatched?.slept = true
        }
        // A dispatched edit must finish its clipboard restore. Anything before it, polish
        // included, can still be cancelled without pasting, with Stop and the lease draining normally.
        if phase == .delivering, dispatched?.id == activeSessionID {
            dispatched?.slept = true
            return
        }
        guard phase == .preparing || phase == .listening || phase == .delivering else { return }
        let ended = dependencies
        let heard = heardWords()
        discardSession()
        defer { ended?.onInternalSessionEnded?(.cancelled(keptWords: heard != nil)) }
        if ended?.answersCaller == true, heard == nil { return }
        // Copy uses the session's sink; its destination and retry token stay cancelled.
        dependencies = heard == nil ? nil : ended
        recoveryText = heard ?? ""
        if heard != nil { deliveryID = UUID() }
        holdRecoveryForUpdate()
        phase = .failed(DictationMicrophoneReadiness.Failure.interrupted.message)
        showPanel()
    }

    /// From here sleep lets the delivery finish instead of cancelling it.
    func dispatchesInsert(sessionID: UUID) -> Bool {
        dispatched = (sessionID, false)
        return !yieldsToHandoff && sessionLease?.revalidate() != false
    }

    /// Sleep already ended Paste last; a delivery it let finish must not bring it back.
    func renewsPasteLast(_ id: UUID) -> Bool {
        dispatched?.id != id || dispatched?.slept != true
    }

    /// When Paste last ends, the same words leave the session's state too, unless a session is using them.
    private func forgetDictatedText() {
        guard !isActive else { return }
        cancelEditLearning()
        confirmedText = ""
        partialText = ""
        lastInsertion = nil
        history?.forgetDraft()
    }

    /// Read before the session completes, while its text policy still applies.
    /// A rewrite's spoken instruction is not dictation, so a failure drops it. A Shortcut's words are kept.
    private func heardWords() -> String? {
        if let dependencies, dependencies.deliversInternally, !dependencies.answersCaller { return nil }
        let heard = textPolicy.applying(to: DictationAssembler.text(confirmed: confirmedText, partial: partialText))
        return DictationAssembler.hasLexicalContent(heard) ? heard : nil
    }

    /// Dictate Text never touches Paste last, so recovery is the only place that has its words.
    var holdsCallerWords: Bool { dependencies?.answersCaller == true }
    var holdsOnlyCopy: Bool { holdsProtectedRecovery && (holdsCallerWords || recoveryIsOnlyCopy) }

    private func keepAfterFailure(_ heard: String?, lists: DictationListForms?, renewsPasteLast: Bool) {
        guard let heard else {
            dependencies = nil
            return
        }
        if renewsPasteLast, !holdsCallerWords { sessionLastText.remember(heard, lists: lists) }
        recoveryText = heard
        recoveryIsOnlyCopy = !renewsPasteLast
        holdRecoveryForUpdate()
        copyStatus = .idle
    }
}

private extension DictationController {
    func ensureRecognizerLanguageBound(
        sessionID: UUID, dependencies: DictationSessionDependencies
    ) async throws {
        guard !recognizerLanguageBound else { return }
        await settleBrowserLanguage(sessionID: sessionID, dependencies: dependencies)
        try Task.checkCancellation()
        guard activeSessionID == sessionID else { throw CancellationError() }
        recognizerLanguageBound = true
    }

    func awaitRuntime(
        _ acquisition: DictationRuntimeAcquisition, id: UUID,
        measurement: DictationSessionMeasurementRecorder?
    ) async throws -> LiveTranscriptionRuntime {
        loadingModelSessionID = id
        defer { if loadingModelSessionID == id { loadingModelSessionID = nil } }
        let runtime = try await acquisition.runtime()
        measurement?.record(.runtimeReady)
        try Task.checkCancellation()
        guard activeSessionID == id else { throw CancellationError() }
        sessionEngine = runtime.lane
        if let lane = runtime.lane { measurement?.noteEngine(lane.rawValue) }
        return runtime
    }

    func awaitCaptureCompletion(
        id: UUID, pump: Task<Void, Never>?, source: any AudioCaptureSource
    ) async throws {
        // Reject recognizer EOF before joining a producer that may still be live.
        guard stopIssuedSessionID == id else { throw rejectDelivery(id: id) }
        let nativeStop = stopTask
        await pump?.value
        await nativeStop?.value
        try Task.checkCancellation()
        guard activeSessionID == id else { throw CancellationError() }
        try verifyCaptureIntegrity(source: source, id: id)
    }

    func monitorCaptureFailure(_ source: any AudioCaptureSource, id: UUID) {
        (source as? any CaptureReportingSource)?.setCaptureFailureHandler { [weak self] in
            Task { @MainActor [weak self] in self?.failCapture(id: id) }
        }
    }

    func installSessionAnalysis(
        id: UUID, dependencies: DictationSessionDependencies
    ) -> DictationSessionAnalysis {
        let buffersFinalAudio = LiveSpeechPurpose.dictation.selectedEngine(in: dependencies.defaults)
            != .appleSpeech
        let analysis = DictationSessionAnalysis(
            gate: dependencies.makeSpeechGate(),
            pause: dependencies.makePauseDetector { [weak self] in
                Task { @MainActor in self?.stopAfterPause(sessionID: id) }
            },
            finalAudio: buffersFinalAudio ? DictationFinalAudioBuffer() : nil)
        self.analysis = analysis
        return analysis
    }

    func makeMicrophoneReadiness(
        id: UUID, dependencies: DictationSessionDependencies,
        measurement: DictationSessionMeasurementRecorder?
    ) -> DictationMicrophoneReadiness {
        let lag = dependencies.frameLag
        let readiness = DictationMicrophoneReadiness(now: dependencies.now, frameLag: lag, onReady: { [weak self] in
            guard let self, activeSessionID == id, phase == .preparing else { return }
            phase = .listening
            syncSpaceMuteForActiveSession()
        }, onFailure: { [weak self] failure in
            guard let self, activeSessionID == id else { return }
            // The session task then unwinds as cancelled; keep the real outcome.
            measurement?.finish(.pipelineFailed)
            let source = microphone
            abandonCapture()
            // The relay only overflows while nothing drains it: the model is still loading.
            // A source that reports its own failure lost the microphone instead.
            let lostMicrophone = (source as? any CaptureReportingSource)?.captureReport.failure != nil
            let message = failure == .interrupted && isLoadingModel && !lostMicrophone
                ? L10n.text("The speech model took too long to load. Nothing was inserted. Try again in a moment.")
                : failure.message
            failSession(id: id, message: message, autoDismiss: false, keepsWords: true)
        })
        microphoneReadiness = readiness
        return readiness
    }

    func retireMicrophoneReadiness() {
        stopIssuedSessionID = nil
        relayEndedSessionID = nil
        microphoneReadiness?.finish()
        microphoneReadiness = nil
    }

    /// Native stop runs before the pump drains, on every failed or cancelled start.
    func stopCapture(
        feed: AsyncStream<AudioChunk>.Continuation?, pump: Task<Void, Never>?,
        microphone: (any AudioCaptureSource)?
    ) async {
        feed?.finish()
        pump?.cancel()
        await microphone?.stop()
        await pump?.value
    }

    func startPump(
        readiness: DictationMicrophoneReadiness, stream: AsyncThrowingStream<AudioChunk, Error>,
        feed: AsyncStream<AudioChunk>.Continuation, sessionID: UUID,
        measurement: DictationSessionMeasurementRecorder?,
        mirror: @escaping @Sendable (AudioChunk) -> Void
    ) -> Task<Void, Never> {
        readiness.pump(
            stream: stream, feed: feed, mirror: mirror,
            onInputEnded: { [weak self] in
                if let measurement { await measurement.record(.inputEnded) }
                await self?.markRelayEnded(sessionID)
            },
            onRelayDrop: { frames in
                if let measurement { await measurement.noteRelayDrop(frames: frames) }
            },
            updateMeter: { [weak self] peak in
                guard let self, activeSessionID == sessionID else { return }
                measurement?.record(.firstBufferHandled)
                measurement?.noteBuffer(peak: peak)
                micLevel = spaceMute.isVisuallyMuted ? 0 : max(peak, micLevel * 0.8)
            })
    }

    func consumeCaptions(
        from stream: AsyncThrowingStream<TranscriptSegment, Error>,
        sessionID: UUID, measurement: DictationSessionMeasurementRecorder?
    ) async throws {
        var transcript = DictationTranscriptProjection()
        for try await segment in stream {
            try Task.checkCancellation()
            guard activeSessionID == sessionID else { throw CancellationError() }
            measurement?.record(.firstCaptionHandled)
            if transcript.apply(segment) {
                confirmedText = transcript.confirmedText
                updateIncrementalPolish(rawConfirmed: confirmedText)
            }
            if partialText != transcript.partialText {
                partialText = transcript.partialText
            }
        }
        // A cancelled AsyncStream can finish normally, without throwing.
        try Task.checkCancellation()
        guard activeSessionID == sessionID else { throw CancellationError() }
        measurement?.record(.transcriptionEnded)
        confirmedText = transcript.finalText
        partialText = ""
    }

    func failCapture(id: UUID) {
        // Once delivery relinquishes capture, a late report cannot promise
        // to undo an already-dispatched edit.
        guard activeSessionID == id, microphone != nil else { return }
        microphoneReadiness?.failCapture()
    }

    func verifyCaptureIntegrity(source: any AudioCaptureSource, id: UUID) throws {
        if (source as? any CaptureReportingSource)?.captureReport.failure != nil {
            throw rejectDelivery(id: id)
        }
        // EOF without our actual Stop call can be device teardown, even
        // when the source omits a failure report.
        guard stopIssuedSessionID == id else { throw rejectDelivery(id: id) }
    }

    func markRelayEnded(_ id: UUID) {
        guard activeSessionID == id else { return }
        relayEndedSessionID = id
    }

    /// Fails the session even when readiness no longer accepts a rejection.
    func rejectDelivery(id: UUID) -> CancellationError {
        failCapture(id: id)
        if activeSessionID == id {
            measurement?.finish(.pipelineFailed)
            failSession(
                id: id, message: DictationMicrophoneReadiness.Failure.interrupted.message, autoDismiss: false,
                keepsWords: true)
        }
        return CancellationError()
    }
}
