import AppKit
import MicCapture
import Foundation
import LiveSpeech
import SpeechCore
import DictationKit

@MainActor
final class DictationUITestFixture {
    let text: String
    /// The second dictation is a spoken correction of the first, into an in-memory receiver.
    let correctsByVoice: Bool
    /// Return submitted the first dictation, so the correction has no insertion to change.
    let submitsInsertion: Bool
    /// The field still holds the first dictation but refuses to change it.
    let rejectsCorrection: Bool
    let receiver = DictationFixtureReceiver()
    private var sessions = 0
    let recoversDestination: Bool
    let refusesClipboard: Bool
    let interruptsTyping: Bool
    let deliveryOutcome: DictationDeliveryOutcome?
    /// Real clipboard borrowing on a named board, with inert native effects.
    let exerciseClipboard: Bool
    let sourceEOF: Bool
    var presentsRecoveryControls: Bool {
        recoversDestination || refusesClipboard || deliveryOutcome == .dispatched || sourceEOF
    }
    let streamsDeltas: Bool
    let deniesMicrophoneOnce: Bool
    let missesAudioOnce: Bool
    let holdsPermission: Bool
    /// Listening starts but the model never arrives, so the strip stays in its loading state.
    let holdsModel: Bool
    let captureFailure: Bool
    let spaceMuted: Bool
    let omitsWords: Bool
    /// A deterministic voice detector that never hears speech; no model is loaded.
    let simulatesNoSpeech: Bool
    /// The polish rewrite: a punctuation-only change, one that never answers, one that drops the negation,
    /// or one that drops it only from a text too long for one request.
    enum PolishBehavior { case polishes, holds, changesMeaning, changesPart }
    let polish: PolishBehavior
    /// Translation swaps the two seed sentences, never answers, or reports Apple's languages as not downloaded.
    let translationIsMissing: Bool
    let translationHolds: Bool
    private var finishesNextCapture: Bool
    private var permissionRequests = 0
    private var sourceCreations = 0
    private var microphone: DictationFixtureMicrophone?

    init?(arguments: [String], usesTemporaryStore: Bool) {
        guard usesTemporaryStore, arguments.contains("-seed-dictation") else { return nil }
        recoversDestination = arguments.contains("-seed-dictation-recovery")
        refusesClipboard = arguments.contains("-seed-dictation-clipboard-unavailable")
        interruptsTyping = arguments.contains("-seed-dictation-typing-interrupted")
        deliveryOutcome = arguments.contains("-seed-dictation-delivery")
            ? (arguments.contains("-seed-dictation-verified") ? .verified : .dispatched) : nil
        finishesNextCapture = arguments.contains("-seed-dictation-source-eof")
        sourceEOF = finishesNextCapture
        streamsDeltas = arguments.contains("-seed-dictation-streaming")
        deniesMicrophoneOnce = arguments.contains("-seed-dictation-microphone-denied")
        missesAudioOnce = arguments.contains("-seed-dictation-microphone-no-audio")
        holdsPermission = arguments.contains("-seed-dictation-preparation-held")
        holdsModel = arguments.contains("-seed-dictation-model-loading")
        captureFailure = arguments.contains("-seed-dictation-capture-failure")
        spaceMuted = arguments.contains("-seed-dictation-space-muted")
        omitsWords = arguments.contains("-seed-dictation-no-words")
        exerciseClipboard = arguments.contains("-seed-dictation-clipboard")
        simulatesNoSpeech = arguments.contains("-seed-dictation-no-speech")
        polish = arguments.contains("-seed-dictation-polish-held") ? .holds
            : arguments.contains("-seed-dictation-polish-unfaithful") ? .changesMeaning
            : arguments.contains("-seed-dictation-polish-partial") ? .changesPart : .polishes
        translationIsMissing = arguments.contains("-seed-dictation-translate-missing")
        translationHolds = arguments.contains("-seed-dictation-translate-held")
        let sentence = arguments.contains("-seed-dictation-english")
            ? "Don't delete these notes."
            : "No borres estas notas."
        text = polish == .changesPart
            ? sentence + String(repeating: " The team reads this plan again on Monday.", count: 50) : sentence
        correctsByVoice = arguments.contains("-seed-dictation-correction")
        submitsInsertion = arguments.contains("-seed-dictation-correction-submitted")
        rejectsCorrection = arguments.contains("-seed-dictation-correction-rejected")
    }

    func nextSessionText() -> String {
        sessions += 1
        guard correctsByVoice, sessions > 1 else { return text }
        return text.hasPrefix("Don't") ? "change notes to files" : "cambia notas por archivos"
    }

    /// Fixture audio has no trailing words to wait for. Still honors cancellation, as the sleep does.
    static let immediateStopTail: @MainActor (Duration) async throws -> Void = { _ in
        await Task.yield()
        try Task.checkCancellation()
    }

    /// UI journeys inspect notices, and a loaded runner can miss the verified
    /// confirmation's real window; unit tests own both expiries.
    static func waitHoldingFeedback(_ delay: Duration) async throws {
        try await Task.sleep(for: heldFeedback(delay))
    }

    static func heldFeedback(_ delay: Duration) -> Duration {
        switch delay {
        case DictationController.noticeFeedbackDuration: .seconds(3_600)
        case DictationController.resultFeedbackDuration: .seconds(3)
        default: delay
        }
    }

    /// False once a held load is cancelled.
    func modelArrives() async -> Bool {
        guard holdsModel else { return true }
        do { try await Task.sleep(for: .seconds(3_600)) } catch { return false }
        return true
    }

    @MainActor
    static func spaceMuteAction(for controller: DictationController) -> @MainActor () async -> Void {
        { [weak controller] in
            guard let controller else { return }
            while controller.phase == .preparing { await Task.yield() }
            controller.applySpaceMute(.enterVisualMute)
        }
    }

    @MainActor
    static func dependencies(
        fixture: DictationUITestFixture?, admission: DictationAdmission,
        beginCapture: @escaping () -> () -> Void,
        onSpaceMute: @escaping @MainActor () async -> Void = {},
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> DictationSessionDependencies {
        let boardName = DictationNativeUITestFixture.validPasteboardName(
            environment[DictationNativeUITestFixture.environmentKey])
        var deliveryAttempts = 0
        var copyAttempts = 0
        return DictationSessionDependencies(
            authorizeMicrophone: {
                guard let fixture else { return false }
                fixture.permissionRequests += 1
                if fixture.holdsPermission {
                    do { try await Task.sleep(for: .seconds(3_600)) } catch { return false }
                }
                return !(fixture.deniesMicrophoneOnce && fixture.permissionRequests == 1)
            },
            makeMicrophone: {
                if let fixture { fixture.sourceCreations += 1 }
                let finishesImmediately = fixture?.finishesNextCapture ?? false
                fixture?.finishesNextCapture = false
                let microphone = DictationFixtureMicrophone(
                    emitsAudio: !(fixture?.missesAudioOnce == true && fixture?.sourceCreations == 1),
                    finishesImmediately: finishesImmediately)
                fixture?.microphone = microphone
                return .init(
                    source: microphone,
                    warmUp: {},
                    usesSystemFallback: fixture?.missesAudioOnce == true)
            },
            acquireRuntime: {
                guard let fixture, await fixture.modelArrives() else { throw CancellationError() }
                return LiveTranscriptionRuntime(
                    engine: DictationFixtureEngine(
                        text: fixture.nextSessionText(), streamsDeltas: fixture.streamsDeltas,
                        yieldsCaption: !fixture.captureFailure && !fixture.omitsWords,
                        onFirstCaption: {
                            await fixture.triggerCaptureFailure()
                            if fixture.spaceMuted { await onSpaceMute() }
                        }),
                    completion: {})
            },
            canInsert: { fixture != nil },
            captureDestination: {
                makeDestination(fixture: fixture, boardName: boardName, nextAttempt: {
                    deliveryAttempts += 1
                    return deliveryAttempts
                })
            },
            copyText: { text in
                copyAttempts += 1
                // Deliberate first failure; later attempts use only a named board.
                guard fixture?.presentsRecoveryControls == true, copyAttempts > 1, let boardName else { return false }
                return TextInserter.copy(text, to: NSPasteboard(name: .init(boardName)))
            },
            defaults: .standard,
            now: fixtureClock(fixture), waitForStopTail: immediateStopTail,
            admission: admission, beginCapture: beginCapture, makeSpeechGate: { noSpeechGate(fixture) })
    }

    @MainActor
    private static func makeDestination(
        fixture: DictationUITestFixture?, boardName: String?, nextAttempt: @escaping () -> Int
    ) -> CapturedDictationDestination {
        if fixture?.exerciseClipboard == true {
            return CapturedDictationDestination(name: "Dictation test receiver", canRetry: true) { text in
                await clipboardInsertion(text, boardName: boardName)
            }
        }
        // No native events. The separate receiver journey owns those.
        let name = fixture?.recoversDestination == true
            ? String(repeating: "Dictation receiver — / ", count: 12)
            : "Dictation test receiver"
        var destination = CapturedDictationDestination(
            name: name, bundleIdentifier: "com.johnny4young.secreteo.fixture.receiver", canRetry: true
        ) { _ in
            let attempt = nextAttempt()
            if let outcome = fixture?.deliveryOutcome { return outcome }
            if fixture?.refusesClipboard == true { return .refused(.clipboardUnavailable) }
            if fixture?.interruptsTyping == true { return .refused(.typingInterrupted) }
            guard fixture?.recoversDestination == true else { return .refused(.focusUnavailable) }
            return attempt == 1 ? .refused(.targetChanged) : .dispatched
        }
        if fixture?.refusesClipboard == true {
            destination.insertWithoutRestoringClipboard = { _ in .dispatched }
        }
        return destination
    }

    static func polishing(
        _ fixture: DictationUITestFixture?
    ) -> (String, [DictationReplacement], [String], String?, [String]) async -> DictationPolishOutcome {
        { text, replacements, vocabulary, recipe, literalPhrases in
            await PolishDictation(polisher: FixturePolisher(behavior: fixture?.polish ?? .polishes))(
                text,
                protectedTerms: replacements.map(\.replacement),
                vocabulary: vocabulary,
                literalPhrases: literalPhrases,
                recipe: recipe,
                accentCorrections: replacements)
        }
    }

    /// No engine: the fixture edits punctuation, holds, or drops the first word.
    private struct FixturePolisher: DictationTextPolishing {
        let behavior: PolishBehavior

        func polish(_ text: String, recipe: String?, vocabulary _: [String]) async throws -> String {
            switch behavior {
            case .changesPart where text.hasPrefix("Don't"), .changesMeaning:
                return text.split(separator: " ").dropFirst().joined(separator: " ")
            case .polishes, .changesPart:
                // A recipe turns the sentence into a one-item list.
                let body = text
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: .punctuationCharacters)
                return (recipe == nil ? "" : "- ") + body + "!"
            case .holds:
                try await Task.sleep(for: .seconds(3_600))
                return text
            }
        }
    }

    static func translating(
        _ fixture: DictationUITestFixture?
    ) -> (String, String?, String) async -> DictationTranslationOutcome {
        let translator = FixtureTranslator(
            isMissing: fixture?.translationIsMissing ?? false, holds: fixture?.translationHolds ?? false)
        let translate = TranslateDictation(translator: translator)
        return { text, source, target in await translate(text, source: source, target: target) }
    }

    /// No Apple languages: the two seed sentences translate into each other.
    private struct FixtureTranslator: DictationTextTranslating {
        let isMissing: Bool
        let holds: Bool

        func translate(_ text: String, from source: String, to target: String) async throws -> String {
            guard !isMissing else { throw DictationTranslationUnavailable(.notInstalled) }
            if holds { try await Task.sleep(for: .seconds(3_600)) }
            let pairs = ["No borres estas notas.": "Don't delete these notes."]
            return pairs[text] ?? pairs.first { $0.value == text }?.key ?? "[\(target)] \(text)"
        }
    }

    static func correctionDestination(_ fixture: DictationUITestFixture) -> CapturedDictationDestination {
        var destination = CapturedDictationDestination(name: "Dictation test receiver", canRetry: true) {
            fixture.receiver.insert($0)
        }
        destination.lastInsertion = {
            guard !fixture.submitsInsertion, let last = fixture.receiver.last else { return nil }
            guard fixture.rejectsCorrection else { return last }
            return DictationInsertion(
                text: last.text, insertedAt: last.insertedAt, isIntact: last.isIntact, edit: { _, _ in nil })
        }
        return destination
    }

    private static func noSpeechGate(_ fixture: DictationUITestFixture?) -> DictationSpeechGate? {
        fixture?.simulatesNoSpeech == true ? DictationSpeechGate { { _ in false } } : nil
    }

    /// Recovery and delivery journeys use a deterministic clock; others use real time.
    private static func fixtureClock(_ fixture: DictationUITestFixture?) -> () -> Date {
        var clockTick = Date().timeIntervalSince1970
        return {
            guard fixture?.recoversDestination == true || fixture?.deliveryOutcome != nil else { return Date() }
            defer { clockTick += 1 }
            return Date(timeIntervalSince1970: clockTick)
        }
    }

    /// The production inserter and clipboard loan on a UUID-named board only;
    /// the paste event is never posted, so the borrowed clipboard is restored.
    @MainActor
    private static func clipboardInsertion(_ text: String, boardName: String?) async -> DictationDeliveryOutcome {
        guard let boardName else { return .refused(.clipboardUnavailable) }
        let target = TextInserter.Target(processID: ProcessInfo.processInfo.processIdentifier, validate: { nil })
        return await TextInserter.insert(
            text, into: target, pasteboard: NSPasteboard(name: .init(boardName)),
            effects: .init(waitForModifiers: { true }, post: { _ in false }))
    }

    private func triggerCaptureFailure() async {
        guard captureFailure else { return }
        await microphone?.fail()
    }
}

private actor DictationFixtureMicrophone: AudioCaptureSource {
    nonisolated let channel = AudioChannel.microphone
    private var continuation: AsyncThrowingStream<AudioChunk, Error>.Continuation?
    private let emitsAudio: Bool

    private let finishesImmediately: Bool

    init(emitsAudio: Bool, finishesImmediately: Bool) {
        self.emitsAudio = emitsAudio
        self.finishesImmediately = finishesImmediately
    }

    nonisolated func setMuted(_ value: Bool) {}

    func start() async throws -> AsyncThrowingStream<AudioChunk, Error> {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: AudioChunk.self)
        self.continuation = continuation
        if emitsAudio {
            continuation.yield(AudioChunk(
                channel: .microphone, samples: [0.1, -0.1], sampleRate: 16_000, timestamp: 0))
        }
        if finishesImmediately { continuation.finish() }
        return stream
    }

    func stop() async {
        continuation?.finish()
        continuation = nil
    }

    func fail() {
        continuation?.finish(throwing: FixtureFailure.interrupted)
        continuation = nil
    }

    private enum FixtureFailure: Error { case interrupted }
}

private struct DictationFixtureEngine: TranscriptionEngine {
    let text: String
    let streamsDeltas: Bool
    let yieldsCaption: Bool
    let onFirstCaption: @Sendable () async -> Void
    let descriptor = EngineDescriptor(
        id: "dictation-ui-fixture", displayName: "Dictation fixture",
        realTimeFactor: 0, runsOnDevice: true, approximateMemoryMB: 0)

    func transcribe(
        _ audio: AsyncStream<AudioChunk>, hints: TranscriptionHints
    ) -> AsyncThrowingStream<TranscriptSegment, Error> {
        let (stream, continuation) = AsyncThrowingStream.makeStream(
            of: TranscriptSegment.self, bufferingPolicy: .bufferingOldest(16))
        let task = Task {
            var emitted = false
            for await _ in audio {
                guard !Task.isCancelled else { break }
                if !emitted {
                    emitted = true
                    if yieldsCaption {
                        continuation.yield(TranscriptSegment(
                            meetingID: hints.meetingID ?? MeetingID(),
                            channel: .microphone, text: text, startTime: 0, endTime: 1))
                        if streamsDeltas {
                            for (delta, time) in [("Café", 8.0), ("C++", 8.2), (".", 8.4), ("Final", 16.0)] {
                                continuation.yield(TranscriptSegment(
                                    meetingID: hints.meetingID ?? MeetingID(), channel: .microphone,
                                    text: delta, startTime: time, endTime: time + 0.1))
                            }
                        }
                    }
                    await onFirstCaption()
                }
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }
}

/// An in-memory field that verifies every paste, so a spoken correction can edit it.
@MainActor
final class DictationFixtureReceiver {
    private(set) var text = ""
    private(set) var last: DictationInsertion?

    func insert(_ value: String) -> DictationDeliveryOutcome {
        let range = NSRange(location: text.utf16.count, length: value.utf16.count)
        text += value
        last = insertion(at: range, value)
        return .verified
    }

    private func insertion(at range: NSRange, _ value: String) -> DictationInsertion {
        DictationInsertion(
            text: value, insertedAt: Date(),
            isIntact: { [weak self] in
                guard let self, NSMaxRange(range) <= self.text.utf16.count else { return false }
                return (self.text as NSString).substring(with: range) == value
            },
            edit: { [weak self] subrange, replacement in
                guard let self else { return nil }
                let absolute = NSRange(location: range.location + subrange.location, length: subrange.length)
                self.text = (self.text as NSString).replacingCharacters(in: absolute, with: replacement)
                let edited = (value as NSString).replacingCharacters(in: subrange, with: replacement)
                let updated = self.insertion(at: NSRange(location: range.location, length: edited.utf16.count), edited)
                self.last = updated
                return updated
            })
    }
}
