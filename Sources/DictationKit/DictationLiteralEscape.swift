import Foundation

/// Inline `"literal <phrase>"` escape hatch: prevents spoken commands, domains,
/// code mentions, and quantities from firing and records surviving literal spans
/// so downstream vocabulary and Polish fidelity preserve them.
enum DictationLiteralEscape {
    static let maxUTF8Bytes = 65_536

    struct Options {
        var claimed: (String) -> Bool = { _ in false }
        var userReplacementRanges: [Range<String.Index>] = []
        var vocabulary: [String] = []
        var preservesCodeTokens: Bool = false
        var lexicon: DictationLexicon = .system
    }

    struct Result {
        let text: String
        let literalRanges: [Range<String.Index>]
    }

    private struct EscapeEdit {
        let removeRange: Range<String.Index>
        let phraseRange: Range<String.Index>
    }

    private static let literalWordExpression = try? NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}])literal(?![\p{L}\p{N}])"#,
        options: [.caseInsensitive])

    private static let codeSpanExpression = try? NSRegularExpression(
        pattern: #"```[\s\S]*?```|`[^`\n]+`"#)

    private static let determiners: Set<String> = [
        "a", "an", "the", "un", "una", "el", "la"
    ]

    private static let allCommandPhrases: [String] = (
        DictationTextRules.paragraphCommands
            + DictationTextRules.lineBreakCommands
            + DictationCleanCommands.spokenPunctuationPhrases
            + DictationCleanCommands.selfCorrectionCues
    ).sorted { $0.count > $1.count }

    private static let defaultCommandExpression: NSRegularExpression? = {
        buildCommandExpression(phrases: allCommandPhrases)
    }()

    private static let defaultParallelCueExpression: NSRegularExpression? = {
        buildParallelCueExpression(cues: DictationCleanCommands.parallelRepairCues)
    }()

    static func applying(to rawText: String, options: Options = .init()) -> Result {
        guard !rawText.isEmpty, rawText.utf8.count <= maxUTF8Bytes,
              !options.claimed("literal"),
              let literalWordExpression else {
            return Result(text: rawText, literalRanges: [])
        }
        let precomposed = rawText.precomposedStringWithCanonicalMapping
        let userRanges = DictationCleanCommands.mapRanges(
            options.userReplacementRanges, from: rawText, to: precomposed)
        let codeSpans = codeSpanRanges(in: precomposed)
        let blocked = userRanges + codeSpans

        let matches = literalWordExpression.matches(
            in: precomposed, range: NSRange(precomposed.startIndex..., in: precomposed))
        guard !matches.isEmpty else { return Result(text: rawText, literalRanges: []) }

        let edits = collectEdits(matches: matches, in: precomposed, blocked: blocked, options: options)
        guard !edits.isEmpty else { return Result(text: rawText, literalRanges: []) }

        return applyEdits(edits, to: precomposed)
    }

    private static func collectEdits(
        matches: [NSTextCheckingResult], in text: String,
        blocked: [Range<String.Index>], options: Options
    ) -> [EscapeEdit] {
        var edits: [EscapeEdit] = []
        var cursorFloor = text.startIndex
        for match in matches {
            guard let literalRange = Range(match.range, in: text),
                  literalRange.lowerBound >= cursorFloor,
                  !blocked.contains(where: { $0.overlaps(literalRange) }) else { continue }
            guard let phraseStart = phraseStartAfter(literalRange.upperBound, in: text) else { continue }
            guard let phraseEnd = longestEscapableEnd(at: phraseStart, in: text, options: options) else { continue }
            let phraseRange = phraseStart..<phraseEnd
            guard !blocked.contains(where: { $0.overlaps(phraseRange) }) else { continue }

            let keepWord = hasDeterminerBefore(literalRange.lowerBound, in: text)
            let removeRange = keepWord
                ? literalRange.lowerBound..<literalRange.lowerBound
                : literalRange.lowerBound..<phraseStart
            edits.append(EscapeEdit(removeRange: removeRange, phraseRange: phraseRange))
            cursorFloor = phraseEnd
        }
        return edits
    }

    private static func applyEdits(_ edits: [EscapeEdit], to precomposed: String) -> Result {
        var output = ""
        var recordedUTF16: [(Int, Int)] = []
        var readPos = precomposed.startIndex

        for edit in edits {
            output += precomposed[readPos..<edit.removeRange.lowerBound]
            output += precomposed[edit.removeRange.upperBound..<edit.phraseRange.lowerBound]
            let phraseStartUTF16 = output.utf16.count
            output += precomposed[edit.phraseRange]
            let phraseEndUTF16 = output.utf16.count
            recordedUTF16.append((phraseStartUTF16, phraseEndUTF16))
            readPos = edit.phraseRange.upperBound
        }
        output += precomposed[readPos...]

        let ranges = recordedUTF16.map { lower, upper in
            String.Index(utf16Offset: lower, in: output)..<String.Index(utf16Offset: upper, in: output)
        }
        return Result(text: output, literalRanges: ranges)
    }

    private static func phraseStartAfter(_ index: String.Index, in text: String) -> String.Index? {
        var cursor = index
        if cursor < text.endIndex, text[cursor] == "," || text[cursor] == ":" {
            cursor = text.index(after: cursor)
        }
        let spaceStart = cursor
        while cursor < text.endIndex, text[cursor] == " " || text[cursor] == "\t" {
            cursor = text.index(after: cursor)
        }
        return cursor > spaceStart && cursor < text.endIndex ? cursor : nil
    }

    private static func hasDeterminerBefore(_ index: String.Index, in text: String) -> Bool {
        guard let word = DictationCleanCommands.previousWord(before: index, in: text) else { return false }
        return determiners.contains(word)
    }

    private static func longestEscapableEnd(
        at start: String.Index, in text: String, options: Options
    ) -> String.Index? {
        let domainOptions = DictationSpokenDomains.Options(
            claimed: options.claimed,
            excludedRanges: { _ in [] },
            vocabulary: options.vocabulary,
            preservesCodeTokens: options.preservesCodeTokens,
            lexicon: options.lexicon)
        let candidates: [String.Index?] = [
            anchoredCommandEnd(at: start, in: text, claimed: options.claimed),
            anchoredParallelCueEnd(at: start, in: text, claimed: options.claimed),
            DictationSpokenDomains.anchoredDomainOrMentionEnd(at: start, in: text, options: domainOptions),
            DictationSpokenQuantities.anchoredMatchEnd(at: start, in: text, claimed: options.claimed)
        ]
        return candidates.compactMap { $0 }.max()
    }

    private static func anchoredCommandEnd(
        at start: String.Index, in text: String, claimed: (String) -> Bool
    ) -> String.Index? {
        let searchRange = NSRange(start..<text.endIndex, in: text)
        if let regex = defaultCommandExpression,
           let match = regex.firstMatch(in: text, options: [.anchored], range: searchRange),
           let range = Range(match.range, in: text) {
            if !claimed(String(text[range])) { return range.upperBound }
            let active = allCommandPhrases.filter { !claimed($0) }
            guard !active.isEmpty, let filtered = buildCommandExpression(phrases: active),
                  let retry = filtered.firstMatch(in: text, options: [.anchored], range: searchRange),
                  let retryRange = Range(retry.range, in: text) else { return nil }
            return retryRange.upperBound
        }
        return nil
    }

    private static func anchoredParallelCueEnd(
        at start: String.Index, in text: String, claimed: (String) -> Bool
    ) -> String.Index? {
        let searchRange = NSRange(start..<text.endIndex, in: text)
        if let regex = defaultParallelCueExpression,
           let match = regex.firstMatch(in: text, options: [.anchored], range: searchRange),
           let range = Range(match.range, in: text) {
            if !claimed(String(text[range])) { return range.upperBound }
            let active = DictationCleanCommands.parallelRepairCues.filter { !claimed($0.canonical) }
            guard !active.isEmpty, let filtered = buildParallelCueExpression(cues: active),
                  let retry = filtered.firstMatch(in: text, options: [.anchored], range: searchRange),
                  let retryRange = Range(retry.range, in: text) else { return nil }
            return retryRange.upperBound
        }
        return nil
    }

    private static func buildCommandExpression(phrases: [String]) -> NSRegularExpression? {
        guard !phrases.isEmpty else { return nil }
        let alternatives = phrases.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        return try? NSRegularExpression(pattern: "(?:\(alternatives))(?![\\p{L}\\p{N}])", options: [.caseInsensitive])
    }

    private static func buildParallelCueExpression(
        cues: [(canonical: String, first: String, second: String)]
    ) -> NSRegularExpression? {
        guard !cues.isEmpty else { return nil }
        let alternatives = cues.map {
            NSRegularExpression.escapedPattern(for: $0.first) + "[ \\t]*,?[ \\t]+"
                + NSRegularExpression.escapedPattern(for: $0.second)
        }.joined(separator: "|")
        return try? NSRegularExpression(pattern: "(?:\(alternatives))(?![\\p{L}\\p{N}])", options: [.caseInsensitive])
    }

    static func codeSpanRanges(in text: String) -> [Range<String.Index>] {
        guard let codeSpanExpression else { return [] }
        return codeSpanExpression.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text) }
    }
}
