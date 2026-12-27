import Foundation
import NaturalLanguage

/// Answers whether a word is in a language's dictionary, or nil when that dictionary is missing.
public struct DictationLexicon: Sendable {
    let contains: @Sendable (_ word: String, _ spanish: Bool) -> Bool?

    public init(contains: @escaping @Sendable (_ word: String, _ spanish: Bool) -> Bool?) {
        self.contains = contains
    }

    /// Apple's on-device word embeddings, which some Macs do not have for every language.
    public static let system = Self { word, spanish in
        NLEmbedding.wordEmbedding(for: spanish ? .spanish : .english)?.contains(word)
    }
}

/// Spoken web addresses: "x dot com" and "x punto com" become "x.com".
enum DictationSpokenDomains {
    // No "es": "el punto es que" is everyday Spanish.
    static let topLevelDomains = ["com", "org", "net", "io", "dev", "co", "ai", "app", "edu", "gov", "mx"]
    // "The dot com bubble" and "a polka dot app" name things, not addresses.
    // Per language: Spanish "a" is "to" ("entra a amazon punto com").
    static let englishDeterminers: Set<String> = ["the", "a", "an"]
    static let spanishDeterminers: Set<String> = ["el", "la", "los", "las", "un", "una", "unos", "unas"]

    private static let tldAlternation = topLevelDomains.joined(separator: "|")
    // "dot.com" is a recognizer artifact; "dot. AI" ends a sentence.
    private static let separator = "[ \\t]+(dot|punto)(?:[ \\t]+|\\.)"
    // The recognizer spells "www" as letters: "W W W", "w. w. w.", "W.W.W.".
    private static let spelledWeb = "w(?:[.,]?[ \\t]+|\\.)w(?:[.,]?[ \\t]+|\\.)w\\.?"
    private static let expression = try? NSRegularExpression(
        pattern: "(?<![\\p{L}\\p{N}.])((?:" + spelledWeb + "[ \\t]+(?:dot|punto)(?:[ \\t]+|\\.))?"
            + "(?:[\\p{L}\\p{N}][\\p{L}\\p{N}-]*" + separator + ")+)("
            + tldAlternation + ")(?![\\p{L}\\p{N}])",
        options: [.caseInsensitive])
    private static let spelledLabel = try? NSRegularExpression(
        pattern: "^" + spelledWeb + "$", options: [.caseInsensitive])
    // It may also write the address after the letters: "W W www.apple.com".
    private static let lettersBeforeWeb = try? NSRegularExpression(
        pattern: "(?<![\\p{L}\\p{N}.])((?:w[.,]?[ \\t]+){1,3})www(?:\\.[\\p{L}\\p{N}-]+)+", options: [.caseInsensitive])
    private static let slashWord = "(?:slash|barra|diagonal)"
    private static let domainToken = "(?:[\\p{L}\\p{N}][\\p{L}\\p{N}-]*\\.)+(?:" + tldAlternation + ")"
    private static let schemeExpression = try? NSRegularExpression(
        pattern: "(?<![\\p{L}\\p{N}:/])(https?)(?:(?::\\/\\/[ \\t]+)|(?:[.,]?[ \\t]*"
            + "(?::|colon|dos[ \\t]+puntos)?[.,]?[ \\t]*(?:"
            + slashWord + "(?:[.,]?[ \\t]+" + slashWord + ")?"
            + "|double[ \\t]+slash|doble[ \\t]+(?:barra|diagonal))[.,]?[ \\t]+))("
            + domainToken + ")(?![\\p{L}\\p{N}])",
        options: [.caseInsensitive])
    private static let pathSegment =
        "(?:[\\p{L}\\p{N}_%~]+(?:-[\\p{L}\\p{N}_%~]+)*)(?:\\.[\\p{L}\\p{N}_%~]+(?:-[\\p{L}\\p{N}_%~]+)*)*"
    private static let pathExpression = try? NSRegularExpression(
        pattern: "(?<![\\p{L}\\p{N}.@])((?:https?:\\/\\/)?" + domainToken
            + "(?:\\/" + pathSegment + ")*)((?:,?[ \\t]+" + slashWord + ",?[ \\t]+" + pathSegment + ")+)",
        options: [.caseInsensitive])
    private static let pathSplitExpression = try? NSRegularExpression(
        pattern: ",?[ \\t]+" + slashWord + ",?[ \\t]+", options: [.caseInsensitive])
    private static let schemePrefixExpression = try? NSRegularExpression(
        pattern: "(?<![\\p{L}\\p{N}:/])https?(?:(?::\\/\\/[ \\t]+)|(?:[.,]?[ \\t]*"
            + "(?::|colon|dos[ \\t]+puntos)?[.,]?[ \\t]*(?:"
            + slashWord + "(?:[.,]?[ \\t]+" + slashWord + ")?"
            + "|double[ \\t]+slash|doble[ \\t]+(?:barra|diagonal))[.,]?[ \\t]+))$",
        options: [.caseInsensitive])

    struct Options {
        var claimed: (String) -> Bool = { _ in false }
        var excludedRanges: (String) -> [Range<String.Index>] = { _ in [] }
        var vocabulary: [String] = []
        var preservesCodeTokens: Bool = false
        var lexicon: DictationLexicon = .system
    }

    /// `claimed` keeps a phrase holding a user's trigger literal; `excludedRanges`
    /// protects spans owned by longer replacement triggers before they run.
    static func applying(
        to rawText: String,
        claimed: @escaping (String) -> Bool,
        excludedRanges: @escaping (String) -> [Range<String.Index>] = { _ in [] },
        lexicon: DictationLexicon
    ) -> String {
        var unusedLiterals: [Range<String.Index>] = []
        let options = Options(claimed: claimed, excludedRanges: excludedRanges, lexicon: lexicon)
        return applying(to: rawText, options: options, shifting: &unusedLiterals)
    }

    static func applying(
        to rawText: String,
        options: Options,
        shifting literalRanges: inout [Range<String.Index>]
    ) -> String {
        let text = rawText.precomposedStringWithCanonicalMapping
        var shiftedLiterals = DictationCleanCommands.mapRanges(literalRanges, from: rawText, to: text)
        let withDomains = applyingSpokenDots(
            to: text, options: options, shifting: &shiftedLiterals)
        let withSchemes = attachingSchemes(
            to: withDomains, options: options, shifting: &shiftedLiterals)
        let withPaths = attachingPaths(
            to: withSchemes, options: options, shifting: &shiftedLiterals)
        let result = applyingCodeMentions(
            to: withPaths, options: options, shifting: &shiftedLiterals)
        // Text without an address or mention keeps its original Unicode form.
        guard result != text else { return rawText }
        literalRanges = shiftedLiterals
        return result
    }

    /// Returns the end index of a spoken web address or code mention anchored at `start`.
    static func anchoredDomainOrMentionEnd(
        at start: String.Index, in text: String, options: Options
    ) -> String.Index? {
        let domainEnd = anchoredDomainEnd(at: start, in: text, options: options)
        let mentionEnd = anchoredCodeMentionEnd(at: start, in: text, options: options)
        switch (domainEnd, mentionEnd) {
        case (let lhs?, let rhs?): return max(lhs, rhs)
        case (let lhs?, nil): return lhs
        case (nil, let rhs?): return rhs
        case (nil, nil): return nil
        }
    }

    private static let anchoredWindowBytes = 256

    private static func anchoredDomainEnd(
        at start: String.Index, in text: String, options: Options
    ) -> String.Index? {
        let windowEnd = boundedWindowEnd(from: start, in: text, maxUTF8: anchoredWindowBytes)
        let tail = String(text[start..<windowEnd])
        let fullRange = NSRange(tail.startIndex..., in: tail)
        let droppedWebMatch = lettersBeforeWeb?.firstMatch(in: tail, options: [.anchored], range: fullRange)
        let anchoredDotMatch = expression?.firstMatch(in: tail, options: [.anchored], range: fullRange)
        let startsWithHTTP = tail.prefix(4).lowercased() == "http"
        guard droppedWebMatch != nil || anchoredDotMatch != nil || startsWithHTTP else { return nil }

        let probeOptions = Options(
            claimed: options.claimed,
            excludedRanges: { _ in [] },
            vocabulary: [],
            preservesCodeTokens: false,
            lexicon: options.lexicon)
        var passEdits: [[(start: Int, end: Int, replacementLength: Int)]] = []
        var unused: [Range<String.Index>] = []
        var anchoredEndInCurrent: Int?

        let withDomains = applyingSpokenDots(
            to: tail, options: probeOptions, shifting: &unused, recordedEdits: &passEdits)
        if let dropZero = passEdits.first?.first(where: { $0.start == 0 }),
           let fullMatch = droppedWebMatch {
            anchoredEndInCurrent = fullMatch.range.length - (dropZero.end - dropZero.start)
        }
        if let zeroEdit = passEdits.last?.first(where: { $0.start == 0 }) {
            anchoredEndInCurrent = zeroEdit.replacementLength
        }
        let withSchemes = attachingSchemes(
            to: withDomains, options: probeOptions, shifting: &unused, recordedEdits: &passEdits)
        if let zeroEdit = passEdits.last?.first(where: { $0.start == 0 }) {
            anchoredEndInCurrent = zeroEdit.replacementLength
        }
        _ = attachingPaths(
            to: withSchemes, options: probeOptions, shifting: &unused, recordedEdits: &passEdits)
        if let zeroEdit = passEdits.last?.first(where: { $0.start == 0 }) {
            anchoredEndInCurrent = zeroEdit.replacementLength
        }
        guard var offset = anchoredEndInCurrent else { return nil }
        for edits in passEdits.reversed() {
            offset = mapBackUTF16Offset(offset, before: edits)
        }
        guard offset > 0 else { return nil }
        let startUTF16 = start.utf16Offset(in: text)
        let targetUTF16 = startUTF16 + offset
        guard targetUTF16 <= text.utf16.count else { return nil }
        return String.Index(utf16Offset: targetUTF16, in: text)
    }

    private static func boundedWindowEnd(from start: String.Index, in text: String, maxUTF8: Int) -> String.Index {
        var cursor = start
        var bytes = 0
        while cursor < text.endIndex, !text[cursor].isNewline, bytes < maxUTF8 {
            bytes += text[cursor].utf8.count
            cursor = text.index(after: cursor)
        }
        while cursor < text.endIndex, !text[cursor].isWhitespace {
            cursor = text.index(after: cursor)
        }
        return cursor
    }

    private static func mapBackUTF16Offset(
        _ offset: Int, before edits: [(start: Int, end: Int, replacementLength: Int)]
    ) -> Int {
        var current = offset
        // Edits were recorded in reverse document order; invert in forward order.
        for edit in edits.reversed() {
            let delta = edit.replacementLength - (edit.end - edit.start)
            let newEnd = edit.start + edit.replacementLength
            if current >= newEnd {
                current -= delta
            } else if current > edit.start {
                current = edit.end
            }
        }
        return current
    }

    private static func applyingSpokenDots(
        to text: String, options: Options, shifting literalRanges: inout [Range<String.Index>]
    ) -> String {
        var ignored: [[(start: Int, end: Int, replacementLength: Int)]] = []
        return applyingSpokenDots(to: text, options: options, shifting: &literalRanges, recordedEdits: &ignored)
    }

    private static func applyingSpokenDots(
        to text: String,
        options: Options,
        shifting literalRanges: inout [Range<String.Index>],
        recordedEdits: inout [[(start: Int, end: Int, replacementLength: Int)]]
    ) -> String {
        guard let expression else {
            recordedEdits.append([])
            return text
        }
        var dropEdits: [(start: Int, end: Int, replacementLength: Int)] = []
        var output = droppingLettersBeforeWeb(
            text, options: options, shifting: &literalRanges, recordedEdits: &dropEdits)
        recordedEdits.append(dropEdits)
        var dotEdits: [(start: Int, end: Int, replacementLength: Int)] = []
        let excluded = (options.excludedRanges(output) + literalRanges).map { NSRange($0, in: output) }
        let source = output as NSString
        let matches = expression.matches(in: output, range: NSRange(location: 0, length: source.length))
        for match in matches.reversed() {
            guard !excluded.contains(where: { NSIntersectionRange($0, match.range).length > 0 }),
                  let matchRange = Range(match.range, in: output) else {
                continue
            }
            let labels = source.substring(with: match.range(at: 1))
                .replacingOccurrences(of: separator, with: "\n", options: [.regularExpression, .caseInsensitive])
                .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                .map { isSpelledWeb($0) ? "www" : $0 }
            let spanish = source.substring(with: match.range(at: 2)).lowercased() == "punto"
            let determiners = spanish ? spanishDeterminers : englishDeterminers
            let precededByScheme = hasSchemePrefix(before: match.range.location, in: source)
            let followedByPath = startsWithPathWord(
                after: NSMaxRange(match.range), in: source, lexicon: options.lexicon)
            guard let first = labels.first?.lowercased(), !determiners.contains(first),
                  !determiners.contains(word(before: match.range.location, in: source)),
                  !options.claimed(source.substring(with: match.range)),
                  precededByScheme || followedByPath
                      || !isProse(first, spanish: spanish, lexicon: options.lexicon,
                                  followedByWord: startsWithWord(after: NSMaxRange(match.range), in: source))
            else { continue }
            let domain = (labels + [source.substring(with: match.range(at: 3))]).joined(separator: ".").lowercased()
            dotEdits.append((match.range.location, NSMaxRange(match.range), domain.utf16.count))
            DictationCleanCommands.replace(
                matchRange, with: domain, in: &output, shifting: &literalRanges)
        }
        recordedEdits.append(dotEdits)
        return output
    }

    private static func attachingSchemes(
        to text: String, options: Options, shifting literalRanges: inout [Range<String.Index>]
    ) -> String {
        var ignored: [[(start: Int, end: Int, replacementLength: Int)]] = []
        return attachingSchemes(to: text, options: options, shifting: &literalRanges, recordedEdits: &ignored)
    }

    private static func attachingSchemes(
        to text: String,
        options: Options,
        shifting literalRanges: inout [Range<String.Index>],
        recordedEdits: inout [[(start: Int, end: Int, replacementLength: Int)]]
    ) -> String {
        guard let schemeExpression else {
            recordedEdits.append([])
            return text
        }
        var edits: [(start: Int, end: Int, replacementLength: Int)] = []
        var output = text
        let excluded = (options.excludedRanges(output) + literalRanges).map { NSRange($0, in: output) }
        let source = output as NSString
        let matches = schemeExpression.matches(in: output, range: NSRange(location: 0, length: source.length))
        for match in matches.reversed() {
            guard !excluded.contains(where: { NSIntersectionRange($0, match.range).length > 0 }),
                  let matchRange = Range(match.range, in: output) else {
                continue
            }
            guard !options.claimed(source.substring(with: match.range)) else { continue }
            let scheme = source.substring(with: match.range(at: 1)).lowercased()
            let domain = source.substring(with: match.range(at: 2)).lowercased()
            let replacement = "\(scheme)://\(domain)"
            edits.append((match.range.location, NSMaxRange(match.range), replacement.utf16.count))
            DictationCleanCommands.replace(
                matchRange, with: replacement, in: &output, shifting: &literalRanges)
        }
        recordedEdits.append(edits)
        return output
    }

    private static func attachingPaths(
        to text: String, options: Options, shifting literalRanges: inout [Range<String.Index>]
    ) -> String {
        var ignored: [[(start: Int, end: Int, replacementLength: Int)]] = []
        return attachingPaths(to: text, options: options, shifting: &literalRanges, recordedEdits: &ignored)
    }

    private static func attachingPaths(
        to text: String,
        options: Options,
        shifting literalRanges: inout [Range<String.Index>],
        recordedEdits: inout [[(start: Int, end: Int, replacementLength: Int)]]
    ) -> String {
        guard let pathExpression, let pathSplitExpression else {
            recordedEdits.append([])
            return text
        }
        var edits: [(start: Int, end: Int, replacementLength: Int)] = []
        var output = text
        let excluded = (options.excludedRanges(output) + literalRanges).map { NSRange($0, in: output) }
        let source = output as NSString
        let matches = pathExpression.matches(in: output, range: NSRange(location: 0, length: source.length))
        for match in matches.reversed() {
            guard !excluded.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) else {
                continue
            }
            guard !options.claimed(source.substring(with: match.range)) else { continue }
            let base = source.substring(with: match.range(at: 1))
            let tail = source.substring(with: match.range(at: 2)) as NSString
            let separators = pathSplitExpression.matches(
                in: tail as String, range: NSRange(location: 0, length: tail.length))
            var segments = separators.indices.map { index in
                let start = NSMaxRange(separators[index].range)
                let end = index + 1 < separators.count ? separators[index + 1].range.location : tail.length
                let spanish = !tail.substring(with: separators[index].range).lowercased().contains("slash")
                return (word: tail.substring(with: NSRange(location: start, length: end - start)), spanish: spanish)
            }
            // Without a scheme or www, "slash is a guitarist" and "barra libre" stay prose.
            let lowered = base.lowercased()
            if !lowered.hasPrefix("http"), !lowered.hasPrefix("www.") {
                var followedByWord = startsWithWord(after: NSMaxRange(match.range), in: source)
                while let last = segments.last, isProseSegment(
                    last.word, spanish: last.spanish, lexicon: options.lexicon, followedByWord: followedByWord) {
                    segments.removeLast()
                    followedByWord = true
                }
            }
            guard !segments.isEmpty else { continue }
            let keptTail = segments.count == separators.count ? tail.length : separators[segments.count].range.location
            let replaced = NSRange(location: match.range.location, length: (base as NSString).length + keptTail)
            guard let replacedRange = Range(replaced, in: output) else { continue }
            let replacement = base + segments.map { "/" + $0.word }.joined()
            edits.append((replaced.location, NSMaxRange(replaced), replacement.utf16.count))
            DictationCleanCommands.replace(
                replacedRange, with: replacement, in: &output, shifting: &literalRanges)
        }
        recordedEdits.append(edits)
        return output
    }

    private static func hasSchemePrefix(before location: Int, in source: NSString) -> Bool {
        guard let schemePrefixExpression, location > 0 else { return false }
        let prefix = source.substring(to: location)
        return schemePrefixExpression.firstMatch(
            in: prefix, range: NSRange(location: 0, length: (prefix as NSString).length)) != nil
    }

    private static func startsWithPathWord(
        after location: Int, in source: NSString, lexicon: DictationLexicon
    ) -> Bool {
        let rest = source.substring(from: location) as NSString
        let range = rest.range(
            of: "^,?[ \\t]+" + slashWord + ",?[ \\t]+" + pathSegment,
            options: [.regularExpression, .caseInsensitive])
        guard range.location != NSNotFound else { return false }
        let spoken = rest.substring(with: range)
        let segment = spoken.split(whereSeparator: { $0 == " " || $0 == "\t" }).last.map(String.init) ?? ""
        return !isProseSegment(
            segment, spanish: !spoken.lowercased().contains("slash"), lexicon: lexicon,
            followedByWord: startsWithWord(after: location + range.length, in: source))
    }

    private static func isProseSegment(
        _ segment: String, spanish: Bool, lexicon: DictationLexicon, followedByWord: Bool
    ) -> Bool {
        segment.allSatisfy(\.isLetter)
            && isProse(segment.lowercased(), spanish: spanish, lexicon: lexicon, followedByWord: followedByWord)
    }

    /// A dictionary word before "punto com" is Spanish prose ("las empresas punto com"); before
    /// "dot com" it is prose only when a word follows ("many dot com companies"), since English
    /// knows brands such as "apple". Without the dictionary the words stay as spoken.
    private static func isProse(
        _ label: String, spanish: Bool, lexicon: DictationLexicon, followedByWord: Bool
    ) -> Bool {
        guard label != "www", spanish || followedByWord else { return false }
        return lexicon.contains(label, spanish) ?? true
    }

    private static func isSpelledWeb(_ label: String) -> Bool {
        spelledLabel?.firstMatch(in: label, range: NSRange(location: 0, length: (label as NSString).length)) != nil
    }

    private static func droppingLettersBeforeWeb(
        _ text: String,
        options: Options,
        shifting literalRanges: inout [Range<String.Index>],
        recordedEdits: inout [(start: Int, end: Int, replacementLength: Int)]
    ) -> String {
        guard let lettersBeforeWeb else { return text }
        var output = text
        let excluded = (options.excludedRanges(output) + literalRanges).map { NSRange($0, in: output) }
        let source = output as NSString
        for match in lettersBeforeWeb.matches(
            in: output, range: NSRange(location: 0, length: source.length)).reversed() {
            guard !excluded.contains(where: { NSIntersectionRange($0, match.range).length > 0 }),
                  !options.claimed(source.substring(with: match.range)),
                  let dropRange = Range(match.range(at: 1), in: output) else {
                continue
            }
            let dropNS = match.range(at: 1)
            recordedEdits.append((dropNS.location, NSMaxRange(dropNS), 0))
            DictationCleanCommands.replace(dropRange, with: "", in: &output, shifting: &literalRanges)
        }
        return output
    }

    private static func word(before location: Int, in source: NSString) -> String {
        let prefix = source.substring(to: location) as NSString
        let range = prefix.range(of: "\\p{L}+[ \\t]+$", options: .regularExpression)
        guard range.location != NSNotFound else { return "" }
        return prefix.substring(with: range).trimmingCharacters(in: .whitespaces).lowercased()
    }

    private static func startsWithWord(after location: Int, in source: NSString) -> Bool {
        let rest = source.substring(from: location) as NSString
        return rest.range(of: "^[ \\t]+\\p{L}", options: .regularExpression).location != NSNotFound
    }
}
