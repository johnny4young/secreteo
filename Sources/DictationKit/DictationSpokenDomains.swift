import Foundation
import NaturalLanguage

/// Answers whether a word is in a language's dictionary, or nil when that dictionary is missing.
public struct DictationLexicon: Sendable {
    let contains: @Sendable (_ word: String, _ spanish: Bool) -> Bool?

    public init(contains: @escaping @Sendable (_ word: String, _ spanish: Bool) -> Bool?) {
        self.contains = contains
    }

    // Safe: all access to the non-Sendable NLEmbedding instances is serialized by `lock`.
    private final class SystemEmbeddingCache: @unchecked Sendable {
        private let lock = NSLock()
        private var english: NLEmbedding?
        private var spanish: NLEmbedding?

        func contains(_ word: String, spanish isSpanish: Bool) -> Bool? {
            lock.lock()
            defer { lock.unlock() }
            if isSpanish {
                let embedding = spanish ?? NLEmbedding.wordEmbedding(for: .spanish)
                spanish = embedding
                return embedding?.contains(word)
            } else {
                let embedding = english ?? NLEmbedding.wordEmbedding(for: .english)
                english = embedding
                return embedding?.contains(word)
            }
        }
    }

    private static let systemCache = SystemEmbeddingCache()

    /// Apple's on-device word embeddings, which some Macs do not have for every language.
    public static let system = Self { word, spanish in
        systemCache.contains(word, spanish: spanish)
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

    /// `claimed` keeps a phrase holding a user's trigger literal; `excludedRanges`
    /// protects spans owned by longer replacement triggers before they run.
    static func applying(
        to rawText: String,
        claimed: (String) -> Bool,
        excludedRanges: (String) -> [Range<String.Index>] = { _ in [] },
        lexicon: DictationLexicon
    ) -> String {
        let text = rawText.precomposedStringWithCanonicalMapping
        let withDomains = applyingSpokenDots(
            to: text, claimed: claimed, excludedRanges: excludedRanges, lexicon: lexicon)
        let withSchemes = attachingSchemes(to: withDomains, claimed: claimed, excluded: excludedRanges(withDomains))
        let result = attachingPaths(
            to: withSchemes, claimed: claimed, excluded: excludedRanges(withSchemes), lexicon: lexicon)
        // Text without an address keeps its original Unicode form.
        return result == text ? rawText : result
    }

    private static func applyingSpokenDots(
        to text: String, claimed: (String) -> Bool,
        excludedRanges: (String) -> [Range<String.Index>], lexicon: DictationLexicon
    ) -> String {
        guard let expression else { return text }
        let text = droppingLettersBeforeWeb(text, claimed: claimed, excluded: excludedRanges(text))
        let excluded = excludedRanges(text)
        let source = text as NSString
        let result = NSMutableString(string: text)
        let matches = expression.matches(in: text, range: NSRange(location: 0, length: source.length))
        for match in matches.reversed() {
            if let matchRange = Range(match.range, in: text),
               excluded.contains(where: { $0.overlaps(matchRange) }) {
                continue
            }
            let labels = source.substring(with: match.range(at: 1))
                .replacingOccurrences(of: separator, with: "\n", options: [.regularExpression, .caseInsensitive])
                .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                .map { isSpelledWeb($0) ? "www" : $0 }
            let spanish = source.substring(with: match.range(at: 2)).lowercased() == "punto"
            let determiners = spanish ? spanishDeterminers : englishDeterminers
            let precededByScheme = hasSchemePrefix(before: match.range.location, in: source)
            let followedByPath = startsWithPathWord(after: NSMaxRange(match.range), in: source, lexicon: lexicon)
            guard let first = labels.first?.lowercased(), !determiners.contains(first),
                  !determiners.contains(word(before: match.range.location, in: source)),
                  !claimed(source.substring(with: match.range)),
                  precededByScheme || followedByPath
                      || !isProse(first, spanish: spanish, lexicon: lexicon,
                                  followedByWord: startsWithWord(after: NSMaxRange(match.range), in: source))
            else { continue }
            let domain = (labels + [source.substring(with: match.range(at: 3))]).joined(separator: ".")
            result.replaceCharacters(in: match.range, with: domain.lowercased())
        }
        return result as String
    }

    private static func attachingSchemes(
        to text: String, claimed: (String) -> Bool, excluded: [Range<String.Index>]
    ) -> String {
        guard let schemeExpression else { return text }
        let source = text as NSString
        let result = NSMutableString(string: text)
        let matches = schemeExpression.matches(in: text, range: NSRange(location: 0, length: source.length))
        for match in matches.reversed() {
            if let matchRange = Range(match.range, in: text),
               excluded.contains(where: { $0.overlaps(matchRange) }) {
                continue
            }
            guard !claimed(source.substring(with: match.range)) else { continue }
            let scheme = source.substring(with: match.range(at: 1)).lowercased()
            let domain = source.substring(with: match.range(at: 2)).lowercased()
            result.replaceCharacters(in: match.range, with: "\(scheme)://\(domain)")
        }
        return result as String
    }

    private static func attachingPaths(
        to text: String, claimed: (String) -> Bool, excluded: [Range<String.Index>], lexicon: DictationLexicon
    ) -> String {
        guard let pathExpression, let pathSplitExpression else { return text }
        let source = text as NSString
        let result = NSMutableString(string: text)
        let matches = pathExpression.matches(in: text, range: NSRange(location: 0, length: source.length))
        for match in matches.reversed() {
            if let matchRange = Range(match.range, in: text),
               excluded.contains(where: { $0.overlaps(matchRange) }) {
                continue
            }
            guard !claimed(source.substring(with: match.range)) else { continue }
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
                    last.word, spanish: last.spanish, lexicon: lexicon, followedByWord: followedByWord) {
                    segments.removeLast()
                    followedByWord = true
                }
            }
            guard !segments.isEmpty else { continue }
            let keptTail = segments.count == separators.count ? tail.length : separators[segments.count].range.location
            let replaced = NSRange(location: match.range.location, length: (base as NSString).length + keptTail)
            result.replaceCharacters(in: replaced, with: base + segments.map { "/" + $0.word }.joined())
        }
        return result as String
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
        _ text: String, claimed: (String) -> Bool, excluded: [Range<String.Index>]
    ) -> String {
        guard let lettersBeforeWeb else { return text }
        let source = text as NSString
        let result = NSMutableString(string: text)
        for match in lettersBeforeWeb.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
            if let matchRange = Range(match.range, in: text),
               excluded.contains(where: { $0.overlaps(matchRange) }) {
                continue
            }
            guard !claimed(source.substring(with: match.range)) else { continue }
            result.replaceCharacters(in: match.range(at: 1), with: "")
        }
        return result as String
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
