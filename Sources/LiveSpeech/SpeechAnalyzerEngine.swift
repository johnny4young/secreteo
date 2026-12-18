import AVFoundation
import Foundation
import os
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
        isFinalizing: @Sendable () -> Bool = { false },
        consuming results: () async throws -> Void
    ) async throws -> FeederResult? {
        try await withThrowingTaskGroup(of: FeederResult.self) { group in
            group.addTask(operation: feeder)
            defer { group.cancelAll() }

            try await results()
            // Once EOF already reached finalize, cancelling the feeder races with normal shutdown.
            if !isFinalizing() { group.cancelAll() }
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
        endInput: () -> Void,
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
        // The analyzer's finish waits for its input sequence to end.
        endInput()
        do {
            try await finalize()
            return .completed
        } catch is CancellationError where Task.isCancelled {
            return .cancelled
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

/// `SpeechTranscriber` ignores `AnalysisContext.contextualStrings`, so personal vocabulary
/// needs `DictationTranscriber`, whose model is a separate download per locale.
enum SpeechAnalyzerVocabularyModel: Equatable, Sendable {
    case unsupported
    case needsDownload(Locale)
    case installed(Locale)

    /// Only the same region counts: another one would change spelling and accent silently.
    static func resolve(supported: Locale?, installed: [Locale]) -> Self {
        guard let supported else { return .unsupported }
        let identifier = supported.identifier(.bcp47)
        let isInstalled = installed.contains { $0.identifier(.bcp47) == identifier }
        return isInstalled ? .installed(supported) : .needsDownload(supported)
    }

    @available(macOS 26, *)
    static func current(for speechLocale: Locale) async -> Self {
        guard let supported = await DictationTranscriber.supportedLocale(equivalentTo: speechLocale)
        else { return .unsupported }
        return resolve(supported: supported, installed: await DictationTranscriber.installedLocales)
    }
}

/// Apple Speech for live dictation: `SpeechTranscriber`, or `DictationTranscriber` when the caller
/// passes its locale and vocabulary. Append-versus-replace admission is left to `SpeechAnalyzerLiveEngine`.
public struct SpeechAnalyzerEngine: Sendable {
    public init() {}

    @available(macOS 26, *)
    static func makeDictationTranscriber(locale: Locale) -> DictationTranscriber {
        DictationTranscriber(
            locale: locale,
            contentHints: [],
            transcriptionOptions: [.punctuation],
            reportingOptions: [.volatileResults, .frequentFinalization],
            attributeOptions: [.audioTimeRange])
    }

    @available(macOS 26, *)
    static func makeSpeechTranscriber(locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults, .fastResults],
            attributeOptions: [.audioTimeRange])
    }

    /// Downloads whatever `readiness` reports missing for the language (one-time, Apple-hosted):
    /// the speech model, and the vocabulary model only when the person asked for it.
    public static func installAssets(language: String, includesVocabulary: Bool) async throws {
        guard #available(macOS 26, *) else {
            throw SpeechAnalyzerLiveReadiness.unavailable
        }
        let speechLocale: Locale
        switch try await SpeechAnalyzerLiveEngine.readiness(language: language) {
        case .ready(let identifier):
            speechLocale = Locale(identifier: identifier)
        case .needsDownload(let identifier):
            speechLocale = Locale(identifier: identifier)
            try await install(SpeechTranscriber(locale: speechLocale, preset: .progressiveTranscription))
        case let state:
            throw state
        }
        guard includesVocabulary,
              case .needsDownload(let locale) = await SpeechAnalyzerVocabularyModel.current(for: speechLocale)
        else { return }
        try await install(makeDictationTranscriber(locale: locale))
    }

    @available(macOS 26, *)
    private static func install(_ module: any SpeechModule) async throws {
        try await AssetInventory.assetInstallationRequest(supporting: [module])?.downloadAndInstall()
    }

    // Live transcription loop (analyzer setup + stream consumption + result
    // mapping); the body is legitimately long.
    /// Live transcription with the same shape as `ParakeetEngine.transcribe`
    /// so both engines can be driven (and benchmarked) identically.
    public func transcribe( // swiftlint:disable:this function_body_length
        _ audio: AsyncStream<AudioChunk>,
        hints: TranscriptionHints,
        locale: Locale,
        vocabularyLocale: Locale? = nil
    ) -> AsyncThrowingStream<TranscriptSegment, Error> {
        let meetingID = hints.meetingID ?? MeetingID()
        let vocabulary = hints.vocabulary
        let language = hints.language

        return AsyncThrowingStream { continuation in
            guard #available(macOS 26, *) else {
                continuation.finish(throwing: SpeechAnalyzerLiveReadiness.unavailable)
                return
            }
            let job = Task {
                do {
                    let (activeTranscriber, context, analyzerFormat) = try await Self.prepareActiveTranscriber(
                        locale: locale, vocabularyLocale: vocabularyLocale, vocabulary: vocabulary)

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
                    let inputEnded = OSAllocatedUnfairLock(initialState: false)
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
                                        cancellationGate: cancellationGate,
                                        onEndInput: { inputEnded.withLock { $0 = true } })
                                },
                                isFinalizing: { inputEnded.withLock { $0 } },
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

    @available(macOS 26, *)
    private static func prepareActiveTranscriber(
        locale: Locale, vocabularyLocale: Locale?, vocabulary: [String]
    ) async throws -> (ActiveTranscriber, AnalysisContext, AVAudioFormat) {
        if let vocabularyLocale, !vocabulary.isEmpty {
            let dictation = makeDictationTranscriber(locale: vocabularyLocale)
            if let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [dictation]) {
                let context = AnalysisContext()
                context.contextualStrings[.general] = vocabulary
                return (.dictation(dictation), context, format)
            }
        }
        let speech = makeSpeechTranscriber(locale: locale)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [speech]) else {
            throw TranscriptionError.engineUnavailable("Apple Speech offered no compatible audio format")
        }
        return (.speech(speech), AnalysisContext(), format)
    }

    @available(macOS 26, *)
    private static func feed(
        _ audio: AsyncStream<AudioChunk>,
        to analyzer: SpeechAnalyzer,
        format: AVAudioFormat,
        continuation: AsyncStream<AnalyzerInput>.Continuation,
        cancellationGate: SpeechAnalyzerCancellationGate,
        onEndInput: () -> Void
    ) async -> SpeechAnalyzerAudioFeedOutcome {
        var converter: AVAudioConverter?
        defer { continuation.finish() }
        return await SpeechAnalyzerAudioFeed.run(
            audio,
            convert: { chunk in
                pcmBuffer(from: chunk, to: format, converter: &converter)
            },
            yield: { buffer in continuation.yield(AnalyzerInput(buffer: buffer)) },
            endInput: {
                onEndInput()
                continuation.finish()
            },
            finalize: {
                // The result stream resumes from this same analyzer finish.
                try await analyzer.finalizeAndFinishThroughEndOfInput()
            },
            abort: { await cancellationGate.cancel() })
    }

    @available(macOS 26, *)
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

    @available(macOS 26, *)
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
