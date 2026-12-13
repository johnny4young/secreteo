import AVFoundation
import Foundation
import SpeechCore

public enum TranscriptionError: Error, LocalizedError, Sendable {
    case engineUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .engineUnavailable(let reason): return reason
        }
    }
}

#if canImport(Speech)
import Speech

/// Gives the SpeechAnalyzer input feeder lexical ownership beneath the result
/// consumer. Leaving the scope cancels and drains the feeder before returning,
/// including when the consumer throws or its parent task is cancelled.
enum SpeechAnalyzerFeedScope {
    static func run<FeederResult: Sendable>(
        feeder: @escaping @Sendable () async -> FeederResult,
        consuming results: () async throws -> Void
    ) async throws -> FeederResult? {
        try await withThrowingTaskGroup(of: FeederResult.self) { group in
            group.addTask(operation: feeder)
            defer { group.cancelAll() }

            try await results()
            group.cancelAll()
            return try await group.next()
        }
    }
}

actor SpeechAnalyzerCancellationGate {
    private let operation: @Sendable () async -> Void
    private var cancellationStarted = false
    private var cancellationFinished = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(operation: @escaping @Sendable () async -> Void) {
        self.operation = operation
    }

    func cancel() async {
        if cancellationFinished { return }
        if cancellationStarted {
            await withCheckedContinuation { continuation in
                waiters.append(continuation)
            }
            return
        }

        cancellationStarted = true
        await operation()
        cancellationFinished = true
        let pending = waiters
        waiters.removeAll(keepingCapacity: false)
        for continuation in pending {
            continuation.resume()
        }
    }
}

enum SpeechAnalyzerAudioFeedOutcome: Equatable, Sendable {
    case completed
    case cancelled
    case invalidInput
    case finalizationFailed
}

/// The feeder owns every nonempty chunk. Conversion failure must terminate
/// analysis, not make a shorter transcript look complete.
enum SpeechAnalyzerAudioFeed {
    static func run<Converted>(
        _ audio: AsyncStream<AudioChunk>,
        convert: (AudioChunk) -> Converted?,
        yield: (Converted) -> Void,
        finalize: () async throws -> Void,
        abort: () async -> Void
    ) async -> SpeechAnalyzerAudioFeedOutcome {
        for await chunk in audio {
            guard !Task.isCancelled else { return .cancelled }
            if chunk.samples.isEmpty { continue }
            guard let converted = convert(chunk) else {
                await abort()
                return .invalidInput
            }
            yield(converted)
        }
        guard !Task.isCancelled else { return .cancelled }
        do {
            try await finalize()
            return .completed
        } catch {
            return .finalizationFailed
        }
    }
}

/// Bridges AVFoundation's non-Sendable audio buffer into the converter's
/// `@Sendable` input callback. The buffer is fully initialized before entering
/// this box and is never mutated afterward; the lock serializes the callback's
/// one-shot state. The unchecked conformance is intentionally limited to this
/// SDK boundary rather than weakening the whole AVFoundation import.
private final class AudioConverterInputBox: @unchecked Sendable {
    private let lock = NSLock()
    private let source: AVAudioPCMBuffer
    private var delivered = false

    init(source: AVAudioPCMBuffer) {
        self.source = source
    }

    func nextBuffer(
        status: UnsafeMutablePointer<AVAudioConverterInputStatus>
    ) -> AVAudioBuffer? {
        lock.lock()
        defer { lock.unlock() }
        guard !delivered else {
            status.pointee = .noDataNow
            return nil
        }
        delivered = true
        status.pointee = .haveData
        return source
    }
}

enum SpeechAnalyzerTranscriberSelection: Equatable, Sendable {
    case speechTranscriber(Locale)
    case dictationTranscriber(Locale)
}

enum SpeechAnalyzerTranscriberSelector {
    struct Probe: Sendable {
        let supportedDictationLocale: @Sendable (Locale) async -> Locale?
        let installedDictationLocales: @Sendable () async -> [Locale]

        static let live = Self(
            supportedDictationLocale: { await DictationTranscriber.supportedLocale(equivalentTo: $0) },
            installedDictationLocales: { await DictationTranscriber.installedLocales }
        )
    }

    /// Trims and removes blank entries so whitespace-only hints never force `DictationTranscriber`.
    static func normalizedVocabulary(_ vocabulary: [String]) -> [String] {
        vocabulary
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Selects `DictationTranscriber` when personal vocabulary is present and an installed
    /// equivalent locale exists, because `SpeechTranscriber` ignores `AnalysisContext.contextualStrings`.
    /// Falls back to `SpeechTranscriber` without blocking dictation when the asset is absent.
    static func select(
        locale: Locale,
        vocabulary: [String],
        probe: Probe = .live
    ) async -> SpeechAnalyzerTranscriberSelection {
        guard !normalizedVocabulary(vocabulary).isEmpty else { return .speechTranscriber(locale) }
        guard let supported = await probe.supportedDictationLocale(locale) else {
            return .speechTranscriber(locale)
        }
        let installed = await probe.installedDictationLocales()
        let supportedBCP47 = supported.identifier(.bcp47)
        if let exact = installed.first(where: {
            $0.identifier(.bcp47).caseInsensitiveCompare(supportedBCP47) == .orderedSame
        }) {
            return .dictationTranscriber(exact)
        }
        if let equivalent = compatibleVariant(for: supported, in: installed) {
            return .dictationTranscriber(equivalent)
        }
        return .speechTranscriber(locale)
    }

    private static func compatibleVariant(for target: Locale, in installed: [Locale]) -> Locale? {
        guard let targetLanguage = target.language.languageCode?.identifier else { return nil }
        let targetScript = Locale.Language(identifier: target.language.maximalIdentifier).script
        let targetRegion = target.region?.identifier.uppercased()
        let targetIsCantonese = targetLanguage == "zh" && (targetRegion == "HK" || targetRegion == "MO")

        return installed
            .sorted(by: { $0.identifier < $1.identifier })
            .first { candidate in
                guard candidate.language.languageCode?.identifier == targetLanguage else { return false }
                let candidateScript = Locale.Language(identifier: candidate.language.maximalIdentifier).script
                guard candidateScript == targetScript else { return false }
                if targetLanguage == "zh" {
                    let candidateRegion = candidate.region?.identifier.uppercased()
                    let candidateIsCantonese = candidateRegion == "HK" || candidateRegion == "MO"
                    guard candidateIsCantonese == targetIsCantonese else { return false }
                }
                return true
            }
    }
}

/// Apple Speech for live dictation. Uses `DictationTranscriber` when personal vocabulary is present
/// (and its locale asset is installed) so `AnalysisContext.contextualStrings` takes effect; otherwise
/// uses `SpeechTranscriber`. Append-versus-replace admission is left to `SpeechAnalyzerLiveEngine`.
public struct SpeechAnalyzerEngine: Sendable {
    public init() {}

    static func makeDictationTranscriber(locale: Locale) -> DictationTranscriber {
        DictationTranscriber(
            locale: locale,
            contentHints: [],
            transcriptionOptions: [.punctuation],
            reportingOptions: [.volatileResults, .frequentFinalization],
            attributeOptions: [.audioTimeRange])
    }

    static func makeSpeechTranscriber(locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults, .fastResults],
            attributeOptions: [.audioTimeRange])
    }

    /// Resolves the closest supported locale and downloads its model asset
    /// if missing (one-time, Apple-hosted — the "zero download" claim only
    /// holds once the OS has the locale installed).
    public static func ensureAssets(
        language: String?,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> Locale {
        let requested = Locale(identifier: language ?? Locale.current.identifier)
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: requested)
        else {
            throw TranscriptionError.engineUnavailable(
                "Apple Speech does not support the language '\(requested.identifier)'")
        }
        let speechModule = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [speechModule]) {
            progress?("Downloading macOS speech model for \(locale.identifier)…")
            try await request.downloadAndInstall()
        }
        // Best-effort prefetch for DictationTranscriber so vocabulary bias works without blocking core setup.
        if let dictationLocale = await DictationTranscriber.supportedLocale(equivalentTo: locale) {
            let dictationModule = makeDictationTranscriber(locale: dictationLocale)
            if let request = try? await AssetInventory.assetInstallationRequest(supporting: [dictationModule]) {
                try? await request.downloadAndInstall()
            }
        }
        return locale
    }

    // Live transcription loop (analyzer setup + stream consumption + result
    // mapping); the body is legitimately long.
    /// Live transcription with the same shape as `ParakeetEngine.transcribe`
    /// so both engines can be driven (and benchmarked) identically.
    public func transcribe( // swiftlint:disable:this function_body_length
        _ audio: AsyncStream<AudioChunk>,
        hints: TranscriptionHints,
        locale: Locale
    ) -> AsyncThrowingStream<TranscriptSegment, Error> {
        let meetingID = hints.meetingID ?? MeetingID()
        let vocabulary = SpeechAnalyzerTranscriberSelector.normalizedVocabulary(hints.vocabulary)
        let language = hints.language

        return AsyncThrowingStream { continuation in
            let job = Task {
                do {
                    let selection = await SpeechAnalyzerTranscriberSelector.select(
                        locale: locale, vocabulary: vocabulary)
                    let (activeTranscriber, context, analyzerFormat) = try await Self.prepareActiveTranscriber(
                        selection: selection, fallbackLocale: locale, vocabulary: vocabulary)

                    // Bridge AudioChunk → AnalyzerInput, converting to the
                    // analyzer's format (typically ≠ the capture rate).
                    let (inputSequence, inputContinuation) =
                        AsyncStream.makeStream(of: AnalyzerInput.self)

                    let analyzer = SpeechAnalyzer(
                        inputSequence: inputSequence,
                        modules: [activeTranscriber.module],
                        analysisContext: context)
                    let cancellationGate = SpeechAnalyzerCancellationGate {
                        await analyzer.cancelAndFinishNow()
                    }

                    // The feeder ALSO finalizes when the input ends: the
                    // results loop below only terminates when someone
                    // finalizes the analysis — sequencing the finalize
                    // after the loop deadlocked the first bench run
                    // (results parked forever once the audio ran out).
                    let feedOutcome: SpeechAnalyzerAudioFeedOutcome
                    do {
                        feedOutcome = try await withTaskCancellationHandler {
                            try await SpeechAnalyzerFeedScope.run(
                                feeder: {
                                    await Self.feed(
                                        audio,
                                        to: analyzer,
                                        format: analyzerFormat,
                                        continuation: inputContinuation,
                                        cancellationGate: cancellationGate)
                                },
                                consuming: {
                                    try await Self.consume(
                                        activeTranscriber,
                                        meetingID: meetingID,
                                        language: language
                                            ?? locale.language.languageCode?.identifier,
                                        continuation: continuation,
                                        cancellationGate: cancellationGate)
                                }) ?? .cancelled
                        } onCancel: {
                            Task { await cancellationGate.cancel() }
                        }
                    } catch {
                        await cancellationGate.cancel()
                        throw error
                    }
                    guard !Task.isCancelled else {
                        await cancellationGate.cancel()
                        throw CancellationError()
                    }
                    switch feedOutcome {
                    case .completed:
                        break
                    case .cancelled:
                        throw CancellationError()
                    case .invalidInput:
                        throw TranscriptionError.engineUnavailable(
                            "Apple Speech could not convert the live audio")
                    case .finalizationFailed:
                        throw TranscriptionError.engineUnavailable(
                            "Apple Speech could not finish the live audio")
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in job.cancel() }
        }
    }

    private static func prepareActiveTranscriber(
        selection: SpeechAnalyzerTranscriberSelection,
        fallbackLocale: Locale,
        vocabulary: [String]
    ) async throws -> (ActiveTranscriber, AnalysisContext, AVAudioFormat) {
        if case .dictationTranscriber(let dictationLocale) = selection {
            let dictation = makeDictationTranscriber(locale: dictationLocale)
            if let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [dictation]) {
                let context = AnalysisContext()
                context.contextualStrings[.general] = vocabulary
                return (.dictation(dictation), context, format)
            }
        }
        let speechLocale: Locale = if case .speechTranscriber(let selectedLocale) = selection {
            selectedLocale
        } else {
            fallbackLocale
        }
        let speech = makeSpeechTranscriber(locale: speechLocale)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [speech]) else {
            throw TranscriptionError.engineUnavailable("Apple Speech offered no compatible audio format")
        }
        return (.speech(speech), AnalysisContext(), format)
    }

    private static func feed(
        _ audio: AsyncStream<AudioChunk>,
        to analyzer: SpeechAnalyzer,
        format: AVAudioFormat,
        continuation: AsyncStream<AnalyzerInput>.Continuation,
        cancellationGate: SpeechAnalyzerCancellationGate
    ) async -> SpeechAnalyzerAudioFeedOutcome {
        var converter: AVAudioConverter?
        defer { continuation.finish() }
        return await SpeechAnalyzerAudioFeed.run(
            audio,
            convert: { chunk in
                pcmBuffer(from: chunk, to: format, converter: &converter)
            },
            yield: { buffer in continuation.yield(AnalyzerInput(buffer: buffer)) },
            finalize: {
                // The result stream resumes from this same analyzer finish.
                try await analyzer.finalizeAndFinishThroughEndOfInput()
            },
            abort: { await cancellationGate.cancel() })
    }

    private enum ActiveTranscriber {
        case speech(SpeechTranscriber)
        case dictation(DictationTranscriber)

        var module: any SpeechModule {
            switch self {
            case .speech(let transcriber): transcriber
            case .dictation(let transcriber): transcriber
            }
        }
    }

    private static func consume(
        _ transcriber: ActiveTranscriber,
        meetingID: MeetingID,
        language: String?,
        continuation: AsyncThrowingStream<TranscriptSegment, Error>.Continuation,
        cancellationGate: SpeechAnalyzerCancellationGate
    ) async throws {
        do {
            switch transcriber {
            case .speech(let speechTranscriber):
                for try await result in speechTranscriber.results {
                    emitResult(
                        text: result.text, range: result.range, isFinal: result.isFinal,
                        meetingID: meetingID, language: language, continuation: continuation)
                }
            case .dictation(let dictationTranscriber):
                for try await result in dictationTranscriber.results {
                    emitResult(
                        text: result.text, range: result.range, isFinal: result.isFinal,
                        meetingID: meetingID, language: language, continuation: continuation)
                }
            }
        } catch {
            // Cancel the analyzer before this error leaves the structured
            // scope: its feeder may currently be awaiting finalization.
            await cancellationGate.cancel()
            throw error
        }
    }

    private static func emitResult(
        text attributed: AttributedString,
        range: CMTimeRange,
        isFinal: Bool,
        meetingID: MeetingID,
        language: String?,
        continuation: AsyncThrowingStream<TranscriptSegment, Error>.Continuation
    ) {
        let text = String(attributed.characters)
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        continuation.yield(
            TranscriptSegment(
                meetingID: meetingID,
                channel: .microphone,
                text: text,
                language: language,
                startTime: range.start.seconds,
                endTime: range.end.seconds,
                isFinal: isFinal
            ))
    }

    /// Float-mono `AudioChunk` → `AVAudioPCMBuffer` in the analyzer's
    /// format, reusing one `AVAudioConverter` across chunks.
    private static func pcmBuffer(
        from chunk: AudioChunk,
        to format: AVAudioFormat,
        converter: inout AVAudioConverter?
    ) -> AVAudioPCMBuffer? {
        guard
            !chunk.samples.isEmpty,
            let sourceFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: chunk.sampleRate,
                channels: 1,
                interleaved: false),
            let source = AVAudioPCMBuffer(
                pcmFormat: sourceFormat,
                frameCapacity: AVAudioFrameCount(chunk.samples.count)),
            let channelData = source.floatChannelData
        else { return nil }
        source.frameLength = AVAudioFrameCount(chunk.samples.count)
        chunk.samples.withUnsafeBufferPointer { pointer in
            guard let baseAddress = pointer.baseAddress else { return }
            channelData[0].update(from: baseAddress, count: chunk.samples.count)
        }

        if sourceFormat == format { return source }

        if converter == nil || converter?.inputFormat != sourceFormat
            || converter?.outputFormat != format {
            converter = AVAudioConverter(from: sourceFormat, to: format)
        }
        guard let converter else { return nil }

        let ratio = format.sampleRate / sourceFormat.sampleRate
        let capacity = AVAudioFrameCount(
            (Double(chunk.samples.count) * ratio).rounded(.up) + 16)
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity)
        else { return nil }

        let input = AudioConverterInputBox(source: source)
        var conversionError: NSError?
        converter.convert(to: output, error: &conversionError) { _, status in
            input.nextBuffer(status: status)
        }
        guard conversionError == nil, output.frameLength > 0 else { return nil }
        return output
    }
}
#endif
