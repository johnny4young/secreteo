import Foundation
import SpeechCore

#if canImport(Speech)
import Speech

/// Only a ready, already installed locale may start an Apple live session.
/// Preparing a missing asset is a separate explicit user action.
public enum SpeechAnalyzerLiveReadiness: Equatable, Error, Sendable {
    case unavailable
    case languageRequired
    case unsupported(String)
    case needsDownload(String)
    case ready(String)

    /// Apple's live lane serves only these fixed languages; Auto is refused.
    static func admittedLanguage(_ language: String?) -> String? {
        guard let language, language == "en" || language == "es" else { return nil }
        return language
    }

    /// Asked for a region it lacks, the system answers with an unrelated one, such as en_NZ for
    /// en_CO. The Mac's own region wins, then the one most people of that language expect.
    static func requestedLocale(
        language: String, supported: [Locale], current: Locale = .current
    ) -> Locale {
        let fallback = language == "es" ? "MX" : "US"
        return [current.region?.identifier, fallback].compactMap { region in
            supported.first {
                $0.language.languageCode?.identifier == language && $0.region?.identifier == region
            }
        }.first ?? Locale(identifier: language)
    }

    /// Settings needs the exact region so it can offer it; with `acceptsOtherRegion`, dictation
    /// keeps working on another installed one meanwhile.
    static func resolve(
        requested: String?,
        available: Bool,
        supported: String?,
        installed: [String],
        acceptsOtherRegion: Bool = false,
        current: Locale = .current
    ) -> Self {
        guard let requested = admittedLanguage(requested) else { return .languageRequired }
        guard available else { return .unavailable }
        guard let supported,
              Locale(identifier: supported).language.languageCode?.identifier == requested
        else { return .unsupported(requested) }
        let locales = installed.sorted().map(Locale.init(identifier:))
            .filter { $0.language.languageCode?.identifier == requested }
        let wanted = Locale(identifier: supported).identifier(.bcp47)
        if locales.contains(where: { $0.identifier(.bcp47) == wanted }) { return .ready(supported) }
        guard acceptsOtherRegion, let first = locales.first else { return .needsDownload(supported) }
        let preferred = requestedLocale(language: requested, supported: locales, current: current)
        return .ready((locales.contains(preferred) ? preferred : first).identifier)
    }
}

/// Adapts Apple's range-based results to the append-only live transcript
/// contract. Volatile range revisions cannot enter CaptionCoalescer: joining
/// them as deltas would turn a corrected phrase into a false duplicate.
public struct SpeechAnalyzerLiveEngine: TranscriptionEngine {
    /// UI tests simulate a Mac before macOS 26 on any host.
    public static let simulatedUnsupportedOSArgument = "-simulate-macos-before-26"

    public static var isSupportedOS: Bool {
        guard !ProcessInfo.processInfo.arguments.contains(simulatedUnsupportedOSArgument) else { return false }
        return if #available(macOS 26, *) { true } else { false }
    }

    public let descriptor: EngineDescriptor
    public let locale: Locale

    private let source: @Sendable (
        AsyncStream<AudioChunk>, TranscriptionHints
    ) -> AsyncThrowingStream<TranscriptSegment, Error>

    /// Read-only capability probe. It never calls AssetInventory or starts a
    /// download; the app runs it in a bundle with Speech authorization.
    /// With `includesVocabulary`, a missing vocabulary model also counts as a needed download.
    public static func readiness(
        language: String?, includesVocabulary: Bool
    ) async throws -> SpeechAnalyzerLiveReadiness {
        let state = try await readiness(language: language)
        guard #available(macOS 26, *),
              includesVocabulary, case .ready(let localeID) = state,
              case .needsDownload(let locale) = await SpeechAnalyzerVocabularyModel
                  .current(for: Locale(identifier: localeID))
        else { return state }
        return .needsDownload(locale.identifier)
    }

    static func readiness(
        language: String?, acceptsOtherRegion: Bool = false
    ) async throws -> SpeechAnalyzerLiveReadiness {
        guard let language = SpeechAnalyzerLiveReadiness.admittedLanguage(language) else {
            return .languageRequired
        }
        guard #available(macOS 26, *), SpeechTranscriber.isAvailable else { return .unavailable }
        try Task.checkCancellation()
        let requested = SpeechAnalyzerLiveReadiness.requestedLocale(
            language: language, supported: await SpeechTranscriber.supportedLocales)
        let supported = await SpeechTranscriber.supportedLocale(equivalentTo: requested)
        try Task.checkCancellation()
        let installed = await SpeechTranscriber.installedLocales
        try Task.checkCancellation()
        return SpeechAnalyzerLiveReadiness.resolve(
            requested: language,
            available: true,
            supported: supported?.identifier,
            installed: installed.map(\.identifier),
            acceptsOtherRegion: acceptsOtherRegion)
    }

    /// The serving constructor never prepares assets implicitly. A caller
    /// may offer the explicit Settings preparation action after this typed
    /// readiness failure, but must not start capture as if Apple Speech worked.
    /// A missing vocabulary model never blocks dictation: the session runs without the bias.
    public static func acquireInstalled(
        language: String?, prefersVocabulary: Bool = false
    ) async throws -> Self {
        let state = try await readiness(language: language, acceptsOtherRegion: true)
        guard case .ready(let localeID) = state else { throw state }
        let locale = Locale(identifier: localeID)
        guard #available(macOS 26, *), prefersVocabulary,
              case .installed(let vocabularyLocale) = await SpeechAnalyzerVocabularyModel.current(for: locale)
        else { return Self(installedLocale: locale) }
        return Self(installedLocale: locale, vocabularyLocale: vocabularyLocale)
    }

    init(installedLocale locale: Locale, vocabularyLocale: Locale? = nil) {
        self.init(locale: locale) { audio, hints in
            SpeechAnalyzerEngine().transcribe(
                audio, hints: hints, locale: locale, vocabularyLocale: vocabularyLocale)
        }
    }

    init(
        locale: Locale,
        source: @escaping @Sendable (
            AsyncStream<AudioChunk>, TranscriptionHints
        ) -> AsyncThrowingStream<TranscriptSegment, Error>
    ) {
        self.locale = locale
        self.source = source
        descriptor = EngineDescriptor(
            id: "apple-speech-analyzer-\(locale.identifier)",
            displayName: "Apple Speech (\(locale.identifier))",
            languages: [locale.identifier],
            realTimeFactor: nil,
            runsOnDevice: true,
            approximateMemoryMB: nil)
    }

    public func transcribe(
        _ audio: AsyncStream<AudioChunk>, hints: TranscriptionHints
    ) -> AsyncThrowingStream<TranscriptSegment, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var gate = SpeechAnalyzerFinalResultGate()
                do {
                    for try await segment in source(audio, hints) {
                        try Task.checkCancellation()
                        if try gate.accept(segment) {
                            var revision = segment
                            revision.liveUpdateMode = .rangeRevision
                            continuation.yield(revision)
                        }
                    }
                    try Task.checkCancellation()
                    try gate.finish()
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Final SpeechTranscriber ranges must not rewrite an already emitted range.
/// Rejecting an overlap is safer than delivering a false fact or inserting it.
struct SpeechAnalyzerFinalResultGate {
    /// A volatile result, the audio no final has covered yet, and what finals said within it.
    private struct Pending {
        let range: Range<TimeInterval>
        let words: [String]
        var uncovered: [Range<TimeInterval>]
        var finalWords: [String] = []
        var finalDuration: TimeInterval = 0
        var firstFinalStart: TimeInterval?

        /// Ranges are rounded into the silence around a phrase, so the words decide what is left.
        var isConfirmed: Bool {
            if uncovered.isEmpty { return true }
            guard let firstFinalStart else { return false }
            if words == finalWords { return true }
            // Only finals over most of what follows their start can be a rewording and not a fragment.
            return finalDuration * 2 >= range.upperBound - firstFinalStart
                && SpeechAnalyzerWordAlignment.keepsEveryWord(of: words, in: finalWords)
        }
    }

    private var lastEnd: TimeInterval?
    private var pending: [Pending] = []

    mutating func accept(_ segment: TranscriptSegment) throws -> Bool {
        guard !segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        guard segment.startTime.isFinite,
              segment.endTime.isFinite,
              segment.startTime >= 0,
              segment.endTime >= segment.startTime
        else {
            throw TranscriptionError.engineUnavailable(
                "Apple Speech returned an invalid live range")
        }
        if !segment.isFinal {
            guard lastEnd.map({ segment.startTime >= $0 }) ?? true else { return false }
            // A newer volatile result can replace an earlier range rather
            // than append to it. Keep only its still-unconfirmed coverage.
            pending.removeAll { $0.range.lowerBound == segment.startTime }
            let range = segment.startTime..<segment.endTime
            let words = Self.words(in: segment.text)
            // Late punctuation has no words a final could still lose.
            if !words.isEmpty { pending.append(Pending(range: range, words: words, uncovered: [range])) }
            return true
        }
        guard lastEnd.map({ segment.startTime >= $0 }) ?? true else {
            throw TranscriptionError.engineUnavailable(
                "Apple Speech returned a non-monotonic final result")
        }
        lastEnd = segment.endTime
        let final = segment.startTime..<segment.endTime
        let words = Self.words(in: segment.text)
        let overlapped = pending.map(\.range).filter { $0.overlaps(final) }
        pending = pending.compactMap { item in
            var item = item
            item.uncovered = item.uncovered.flatMap { Self.subtract(final, from: $0) }
            let overlap = min(final.upperBound, item.range.upperBound)
                - max(final.lowerBound, item.range.lowerBound)
            // `DictationTranscriber` stretches a short final far into the silence after it.
            if overlap > 0, final.lowerBound >= item.range.lowerBound, item.finalWords + words == item.words {
                return nil
            }
            // A final that only grazes the range speaks for its neighbour. One stretched into the
            // silence after it covers half the range, meets no later phrase and adds no words.
            let itemDuration = item.range.upperBound - item.range.lowerBound
            let stretchesIntoSilence = final.lowerBound >= item.range.lowerBound
                && final.upperBound >= item.range.upperBound
                && overlap * 2 >= itemDuration
                && words.count <= item.words.count
                && !overlapped.contains { $0.lowerBound > item.range.lowerBound }
            if overlap > 0, overlap * 2 >= final.upperBound - final.lowerBound || stretchesIntoSilence {
                item.finalWords += words
                item.finalDuration += overlap
                item.firstFinalStart = item.firstFinalStart ?? max(final.lowerBound, item.range.lowerBound)
            }
            return item.isConfirmed ? nil : item
        }
        return true
    }

    func finish() throws {
        guard pending.isEmpty else {
            throw TranscriptionError.engineUnavailable(
                "Apple Speech ended with unconfirmed live text")
        }
    }

    private static func subtract(
        _ final: Range<TimeInterval>, from range: Range<TimeInterval>
    ) -> [Range<TimeInterval>] {
        guard range.overlaps(final) else { return [range] }
        return [
            range.lowerBound..<max(range.lowerBound, final.lowerBound),
            min(range.upperBound, final.upperBound)..<range.upperBound
        ].filter { !$0.isEmpty }
    }

    private static func words(in text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}

enum SpeechAnalyzerWordAlignment {
    /// True when every spoken word is in the final text or was reworded there. Between the words
    /// both share, a stretch that ends up with fewer words and fewer letters lost something.
    static func keepsEveryWord(of spoken: [String], in final: [String]) -> Bool {
        var spokenStart = 0
        var finalStart = 0
        for (spokenIndex, finalIndex) in commonWords(spoken, final) + [(spoken.count, final.count)] {
            let heard = spoken[spokenStart..<spokenIndex]
            let written = final[finalStart..<finalIndex]
            guard covers(Array(heard), with: Array(written)) else { return false }
            spokenStart = spokenIndex + 1
            finalStart = finalIndex + 1
        }
        return true
    }

    private static func covers(_ heard: [String], with written: [String]) -> Bool {
        if written.count >= heard.count || written.joined().count >= heard.joined().count { return true }
        // "$25" is shorter than "twenty five dollars", but digits stand only for the words of a number.
        let digitless = written.filter { !$0.contains(where: \.isNumber) }
        guard digitless.count < written.count else { return false }
        let others = heard.filter { !numberWords.contains($0) }
        return digitless.count >= others.count || digitless.joined().count >= others.joined().count
    }

    /// Spelled numbers in English and Spanish, and the units a symbol replaces.
    private static let numberWords: Set<String> = {
        var words: Set = [
            "percent", "por", "dollar", "dollars", "cent", "cents", "euro", "euros", "pound", "pounds",
            "dólar", "dólares", "peso", "pesos", "centavo", "centavos", "un", "una", "point", "punto", "coma"
        ]
        let formatter = NumberFormatter()
        formatter.numberStyle = .spellOut
        for identifier in ["en_US", "es_MX"] {
            formatter.locale = Locale(identifier: identifier)
            let hundreds = Array(stride(from: 101, through: 901, by: 100))
            for number in Array(0...100) + hundreds + [1_000, 1_000_000, 2_000_000] {
                let spelled = formatter.string(from: NSNumber(value: number)) ?? ""
                words.formUnion(spelled.lowercased().split { !$0.isLetter }.map(String.init))
            }
        }
        return words
    }()

    /// Index pairs of the longest common subsequence.
    private static func commonWords(_ left: [String], _ right: [String]) -> [(Int, Int)] {
        var lengths = Array(repeating: Array(repeating: 0, count: right.count + 1), count: left.count + 1)
        for row in left.indices.reversed() {
            for column in right.indices.reversed() {
                lengths[row][column] = left[row] == right[column]
                    ? lengths[row + 1][column + 1] + 1
                    : max(lengths[row + 1][column], lengths[row][column + 1])
            }
        }
        var pairs: [(Int, Int)] = []
        var (row, column) = (0, 0)
        while row < left.count, column < right.count {
            if left[row] == right[column] {
                pairs.append((row, column))
                row += 1
                column += 1
            } else if lengths[row + 1][column] >= lengths[row][column + 1] {
                row += 1
            } else {
                column += 1
            }
        }
        return pairs
    }
}
#endif
