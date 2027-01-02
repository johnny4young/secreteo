import AppKit
import MicCapture
import Carbon.HIToolbox
import Foundation
import DictationKit
import LiveSpeech
import SpeechCore

/// Session-scoped side effects. The controller still owns the production
/// lifecycle; disposable tests replace audio and model work, and skip the stop tail's wait.
@MainActor
struct DictationSessionDependencies {
    struct Microphone: Sendable {
        let source: any AudioCaptureSource
        let warmUp: @Sendable () async -> Void
        var usesSystemFallback = false
        var replacesBluetooth = false
        var transport: AudioInputTransport?

        var notice: String? {
            guard usesSystemFallback else { return nil }
            return replacesBluetooth
                ? L10n.text("Your preferred microphone is unavailable. Using the Mac's microphone for this dictation.")
                : L10n.text("Your preferred microphone is unavailable. Using the system default for this dictation.")
        }
    }

    var authorizeMicrophone: () async -> Bool
    var makeMicrophone: () -> Microphone
    var acquireRuntime: () async throws -> LiveTranscriptionRuntime
    /// When set, receives the session's resolved language so fixed-locale engines load the right asset.
    var acquireRuntimeForLanguage: ((String?) async throws -> LiveTranscriptionRuntime)?
    var canInsert: () -> Bool
    var captureDestination: () -> CapturedDictationDestination
    var copyText: (String) -> Bool
    var defaults: UserDefaults
    /// Some Macs lack a dictionary, and misspelled vocabulary then stays as heard, so a test brings its own.
    var lexicon = DictationLexicon.system
    /// The disposable app writes learned preferences to its volatile domain only.
    var storesPreferencesTemporarily = false
    var now: () -> Date = Date.init
    /// How long a microphone frame waited for the main actor; a test clock pins it to zero.
    var frameLag: (ContinuousClock.Instant) -> Duration = { $0.duration(to: .now) }
    var waitForFeedbackDismissal: @MainActor (Duration) async throws -> Void = {
        try await Task.sleep(for: $0)
    }
    var waitForStopTail: @MainActor (Duration) async throws -> Void = {
        try await Task.sleep(for: $0)
    }
    var admission: DictationAdmission
    var admissionKind = DictationAdmissionKind.global
    /// How long a listening session may run once another app asks for ownership.
    var handoffGrace: Duration = .seconds(5)
    /// A refused start must not reach this, so nothing downstream moves on a refusal.
    var sessionAdmitted: () -> Void = {}
    /// Triggered when admission refuses because a permission or readiness gap just appeared.
    var onReadinessRefusal: (String) -> Void = { _ in }
    /// Capture admission is independent of the model's active-use lease.
    /// Its completion belongs to this session, never the controller's next one.
    var beginCapture: () -> () -> Void
    var waitForFirstBufferDeadline: @Sendable () async throws -> Void = {
        try await Task.sleep(for: .seconds(5))
    }
    /// Where the strip first appears; nil keeps it bottom-center (disposable launches).
    var locatePanelAnchor: @MainActor () -> DictationPanelAnchor? = { nil }
    /// Claims Escape system-wide while capture runs; nil leaves cancel to the panel.
    var registerCancelKey: (@escaping () -> Void) -> (any GlobalHotkeyRegistration)? = { _ in nil }
    /// Whether global triggers may arm for this session.
    var triggersMayArm: () -> Bool = { true }
    /// Arms Hold Space to Mute while a hands-free session listens; nil in disposable tests.
    var makeSpaceMuteMonitor: (@escaping @MainActor (SpaceMuteEvent) -> Void) -> (any SpaceMuteMonitoring)? = { _ in
        nil
    }

    func authorizedMicrophone() async throws -> Microphone {
        guard await authorizeMicrophone() else { throw DictationMicrophoneReadiness.Failure.permissionRequired }
        try Task.checkCancellation()
        return makeMicrophone()
    }

    static func liveMicrophone(
        defaults: UserDefaults,
        isAvailable: (String) -> Bool = { (try? AudioDeviceCatalog.inputDevice(matching: $0)) != nil },
        systemInput: () -> SystemInput = SystemInput.live,
        makeSource: (String?) -> Microphone = { identifier in
            let source = MicrophoneSource(deviceIdentifier: identifier)
            return Microphone(source: source, warmUp: { await source.warmUp() })
        }
    ) -> Microphone {
        let system = systemInput()
        let selection = MicrophoneInputSelection.resolve(
            MicrophoneInputSelection.preferredIdentifier(defaults: defaults), isAvailable: isAvailable
        ).avoidingBluetoothDefault(system)
        var microphone = makeSource(selection.deviceIdentifier)
        microphone.usesSystemFallback = selection.usesSystemFallback
        microphone.replacesBluetooth = selection.replacesBluetooth
        microphone.transport = system.transport(selection.deviceIdentifier)
        return microphone
    }

    /// Nil in ordinary composition: no observation, file, timer or telemetry.
    var measurementSink: DictationSessionMeasurementRecorder.Sink?
    var measurementClock: DictationSessionMeasurementRecorder.Clock = { .now }
    /// Nil unless the launch asked for the timing log.
    var timingLog: DictationSessionMeasurementRecorder.RecordSink?
    var playCue: (DictationSoundCue) -> Void = { _ in }
    /// Nil leaves delivery to the lexical check alone (the gate is opt-in).
    var makeSpeechGate: () -> DictationSpeechGate? = { nil }
    var makePauseDetector: (@escaping @Sendable () -> Void) -> DictationPauseDetector? = { _ in nil }
    /// Nil when history is off: read once when the session starts.
    var beginHistory: () -> DictationHistoryWriter? = { nil }
    var pendingWrites: DictationPendingWrites?
    /// Counts a finished dictation when statistics are on; the store checks consent.
    var recordStats: (DictationStatsSample) -> Void = { _ in }
    /// A rewrite's spoken instruction: a fixed mode, and the text goes to its own destination
    /// with no Paste last, history, statistics or delivery notice.
    var textModeOverride: DictationTextMode?
    var deliversInternally = false
    /// Called once the recognizer is bound and pause detection is armed.
    var onListeningReady: @MainActor () -> Void = {}
    /// Called when the session stops listening to finish, whoever asked for it.
    var onStopRequested: @MainActor () -> Void = {}
    /// Called after teardown on every way a session ends. A session with it answers its caller,
    /// so a failure with no words to keep stays off the panel, and its mode is locked.
    var onInternalSessionEnded: (@MainActor (DictationInternalSessionEnd) -> Void)?
    /// Called last, when another session can start.
    var onLeaseReleased: @MainActor () -> Void = {}
    var answersCaller: Bool { deliversInternally && onInternalSessionEnded != nil }
    /// Delay before a one-shot readback checks whether the user manually fixed the last insertion.
    var waitForEditLearning: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    /// Translation only: the text, its language when known, and the target language.
    var translateDictation: (String, String?, String) async -> DictationTranslationOutcome = { _, _, _ in
        .kept(.unsupported)
    }
    /// Polish mode only: the clean text, replacement rules (for protection and accent hints),
    /// personal vocabulary, an optional recipe, and the phrases kept by "literal".
    var polishDictation: (String, [DictationReplacement], [String], String?, [String]) async -> DictationPolishOutcome =
        { _, _, _, _, _ in .kept(.failed) }
    /// Whether confirmed sentences may go to Polish before capture ends.
    var mayPolishLive: @MainActor () -> Bool = { false }
    /// Off-main-thread ephemeral vocabulary extraction for the captured target process.
    var readScreenVocabulary: @Sendable (pid_t) async -> [String] = { pid in
        await DictationScreenVocabularyReader.detached {
            DictationScreenVocabularyReader.readTerms(processID: pid)
        }
    }
    /// Off-main-thread cursor-adjacent spelling hint extraction for Polish mode only.
    var readCursorContext: @Sendable (pid_t, DictationBrowserURLReader.AXElementBox) async -> [String] = { pid, box in
        await DictationCursorContextReader.detached {
            DictationCursorContextReader.readTerms(processID: pid, element: box.element)
        }
    }
    /// Main-actor check for macOS Secure Event Input (Carbon marks `IsSecureEventInputEnabled` non-thread-safe).
    var isSecureEventInputEnabled: @MainActor () -> Bool = { IsSecureEventInputEnabled() }

    func runtimeAcquirer(language: String?) -> () async throws -> LiveTranscriptionRuntime {
        if let acquireRuntimeForLanguage {
            return { try await acquireRuntimeForLanguage(language) }
        }
        return acquireRuntime
    }

    func resolvedLanguage(languageOverride: DictationLanguageChoice? = nil) -> String? {
        let global = defaults.string(forKey: DictationController.languageKey)
        let validGlobal = global.flatMap { LiveSpeechSelection.dictationLanguages.contains($0) ? $0 : nil }
        switch languageOverride {
        case .english:
            return "en"
        case .spanish:
            return "es"
        case .automatic:
            return LiveSpeechPurpose.dictation.selectedEngine(in: defaults) == .appleSpeech ? validGlobal : nil
        case nil:
            return validGlobal
        }
    }

    func transcriptionHints(language: String?) -> TranscriptionHints {
        TranscriptionHints(
            language: language,
            vocabulary: DictationVocabularyNormalizer.recognitionTerms(
                defaults.string(forKey: DictationController.vocabularyKey) ?? ""),
            meetingID: MeetingID(),
            allowedLanguages: LiveSpeechSelection.dictationLanguages)
    }

    private static func liveCaptureDestination(defaults: UserDefaults) -> CapturedDictationDestination {
        TextInserter.captureDestination(
            caretCase: .live(defaults),
            capturesEditAnchors: DictationEditLearning.isEnabled(in: defaults),
            startDomainResolution: { pid, bundleID, focused in
                DictationBrowserURLReader.startResolution(
                    processID: pid, bundleIdentifier: bundleID, focusedElement: focused, defaults: defaults)
            },
            deliveryPolicy: { bundleID, host in
                let policy = DictationTextPreferences.snapshot(
                    in: defaults, bundleIdentifier: bundleID, activeDomain: host)
                return (policy.insertMethod, policy.pressReturnAfterInsert)
            })
    }

    static func live(
        services: AppServices, beginCapture: @escaping () -> () -> Void
    ) -> Self {
        Self(
            authorizeMicrophone: { [weak services] in
                guard let services else { return false }
                return await services.microphonePermissions.authorizeIfNeeded()
            },
            makeMicrophone: { [defaults = services.defaults] in liveMicrophone(defaults: defaults) },
            acquireRuntime: { [weak services] in
                guard let services else { throw CancellationError() }
                return try await services.acquireLiveTranscriptionRuntime(for: .dictation)
            },
            acquireRuntimeForLanguage: LiveSpeechPurpose.dictation.selectedEngine(in: services.defaults) == .appleSpeech
                ? { [weak services] language in
                    guard let services else { throw CancellationError() }
                    return try await services.acquireLiveTranscriptionRuntime(
                        for: .dictation, languageOverride: language)
                }
                : nil,
            canInsert: { TextInserter.canInsert(promptIfNeeded: true) },
            captureDestination: { [defaults = services.defaults] in liveCaptureDestination(defaults: defaults) },
            copyText: { TextInserter.copy($0) },
            defaults: services.defaults,
            admission: services.dictationAdmission,
            beginCapture: beginCapture,
            locatePanelAnchor: { DictationPanelAnchor.current() },
            registerCancelKey: { GlobalHotkey(keyCode: UInt32(kVK_Escape), modifiers: 0, onPress: $0) },
            triggersMayArm: { [weak services] in services?.dictationTriggersMayArm == true },
            makeSpaceMuteMonitor: { [weak services] handler in
                guard let services, !services.usesTemporaryMeetingStore else { return nil }
                return SpaceMuteMonitor(onEvent: handler)
            },
            playCue: DictationSoundCue.player(defaults: services.defaults),
            makeSpeechGate: { [weak services, defaults = services.defaults] in
                guard DictationSpeechGate.isEnabled(in: defaults), services != nil else { return nil }
                return .silero { [weak services] in
                    guard let services else { throw CancellationError() }
                    return try await services.acquireSpeechDetector(channel: .microphone)
                }
            },
            makePauseDetector: { [weak services, defaults = services.defaults] onPause in
                guard DictationAutoStop.isEnabled(in: defaults), services != nil else { return nil }
                let pause = DictationAutoStop.pause(in: defaults)
                return DictationAutoStop.silero(
                    acquire: { [weak services] in
                        guard let services else { throw CancellationError() }
                        return try await services.acquireSpeechDetector(channel: .microphone)
                    },
                    pause: pause, onPause: onPause)
            },
            translateDictation: { text, source, target in
                await TranslateDictation(translator: AppleDictationTranslator())(text, source: source, target: target)
            },
            polishDictation: { [polisher = services.dictationPolisher] text, replacements, vocabulary, recipe, kept in
                await PolishDictation(polisher: polisher)(
                    text,
                    protectedTerms: replacements.map(\.replacement),
                    vocabulary: vocabulary, literalPhrases: kept,
                    recipe: recipe,
                    accentCorrections: replacements)
            },
            mayPolishLive: { [weak services] in services?.mayPolishLive == true })
    }
}

extension DictationSessionDependencies {
    /// Redirects one session to the app itself: Clean mode, and the text goes only to `receive`.
    func deliveringInternally(
        named name: String, receive: @escaping @MainActor (String) -> Void
    ) -> DictationSessionDependencies {
        var result = self
        result.captureDestination = {
            CapturedDictationDestination(name: name, canRetry: false) { text in
                receive(text)
                return .verified
            }
        }
        result.locatePanelAnchor = { nil }
        result.beginHistory = { nil }
        result.recordStats = { _ in }
        result.textModeOverride = .clean
        result.deliversInternally = true
        return result
    }
}
