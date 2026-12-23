import Foundation

/// One user-defined deterministic correction: whenever the ASR hears the
/// trigger as a standalone word, type the replacement instead. The
/// replacement is the user's spelling authority — applied verbatim,
/// including its casing.
public struct DictationReplacement: Codable, Equatable, Sendable {
    public let trigger: String
    public let replacement: String

    public init(trigger: String, replacement: String) {
        self.trigger = trigger
        self.replacement = replacement
    }
}

/// The deterministic tier of the dictation dictionary: explicit trigger rules,
/// filler removal, spoken layout/domain commands, and personal vocabulary
/// normalization. Runs AFTER transcription, on the final text only.
public enum DictationTextRules {
    /// Non-lexical hesitation fillers in the two supported dictation
    /// languages. Deliberately conservative: every entry is meaningless in
    /// BOTH languages as a standalone token, so real words ("este", "pues",
    /// "well") are never touched.
    static let fillers: Set<String> = [
        "um", "uh", "uhm", "uhh", "er", "erm", "hmm", "mhm", "mmm",
        "eh", "ehm"
    ]

    // Spoken layout commands; a phrase holding a user's trigger stays literal.
    // Escaped so the English-source guard does not read them as Spanish prose.
    static let lineBreakCommands = ["new line", "nueva l\u{ED}nea", "nueva linea"]
    static let paragraphCommands = ["new paragraph", "nuevo p\u{E1}rrafo", "nuevo parrafo", "punto y aparte"]

    /// Determiners and quantifiers that turn a spoken layout phrase into prose.
    /// Demonstratives ("that", "this") stay excluded so clause-final pronouns still trigger breaks.
    private static let layoutCommandDeterminers: Set<String> = [
        "a", "an", "the", "my", "your", "his", "her", "its", "our", "their",
        "each", "every", "another",
        "un", "una", "el", "la", "del", "al", "mi", "tu", "su",
        "nuestro", "nuestra", "cada", "otro", "otra"
    ]

    /// Prepositions that keep an immediately preceding layout phrase literal when unpunctuated.
    private static let layoutCommandFollowers: Set<String> = [
        "de", "del", "of", "sobre", "for", "para"
    ]

    public static func apply(
        _ text: String,
        replacements: [DictationReplacement],
        removeFillers: Bool,
        spokenCommands: Bool = false,
        vocabulary: [String] = [],
        preservesCodeTokens: Bool = false,
        lexicon: DictationLexicon = .system
    ) -> String {
        var result = text
        if removeFillers {
            result = strippingFillers(result)
        }
        let ordered = canonical(replacements)
        let triggers = ordered.map(\.trigger)
        let claimed = claims(triggers)
        var keepsBreaks = false
        if spokenCommands {
            result = result.precomposedStringWithCanonicalMapping
            let commandExcluded = replacementRanges(for: ordered, in: result)
            let commanded = applyingSpokenCommands(
                to: result, except: triggers, excludedRanges: commandExcluded)
            keepsBreaks = commanded != result
            let punctExcluded = replacementRanges(for: ordered, in: commanded)
            result = DictationCleanCommands.applyingSpokenPunctuation(
                to: commanded, claimed: claimed, excludedRanges: punctExcluded)
            let correctionExcluded = replacementRanges(for: ordered, in: result)
            result = DictationCleanCommands.applyingSelfCorrections(
                to: result, claimed: claimed, excludedRanges: correctionExcluded)
            let parallelExcluded = replacementRanges(for: ordered, in: result)
            result = DictationCleanCommands.applyingParallelRepairs(
                to: result, claimed: claimed, excludedRanges: parallelExcluded,
                heard: removeFillers ? droppingFillerWords(text) : nil)
            result = DictationSpokenDomains.applying(
                to: result,
                claimed: claimed,
                excludedRanges: { replacementRanges(for: ordered, in: $0) },
                lexicon: lexicon)
            let questionExcluded = replacementRanges(for: ordered, in: result)
            result = DictationCleanCommands.applyingImplicitQuestions(
                to: result, claimed: claimed, excludedRanges: questionExcluded,
                preservesCodeTokens: preservesCodeTokens)
        }
        if !vocabulary.isEmpty {
            let excluded = replacementRanges(for: ordered, in: result)
            result = DictationVocabularyNormalizer.applying(
                vocabulary, to: result, claimed: claimed, excludedRanges: excluded,
                preservesCodeTokens: preservesCodeTokens, lexicon: lexicon)
        }
        result = applying(ordered, to: result)
        // A break the user asked for at either end is part of the text.
        return result.trimmingCharacters(in: keepsBreaks ? .whitespaces : .whitespacesAndNewlines)
    }

    /// The phrase becomes a line or paragraph break when not framed as prose.
    /// Recognizer commas and closing punctuation around a command are dropped;
    /// sentence punctuation before it stays ("Hi. New line. World" → "Hi.\nWorld").
    static func applyingSpokenCommands(
        to text: String,
        except triggers: [String],
        excludedRanges: [Range<String.Index>] = []
    ) -> String {
        let claimed = claims(triggers)
        // Decomposed accents (i + U+0301) must match the precomposed phrases.
        var result = text.precomposedStringWithCanonicalMapping
        var exclusions = DictationCleanCommands.mapRanges(excludedRanges, from: text, to: result)
        for (phrases, replacement) in [(paragraphCommands, "\n\n"), (lineBreakCommands, "\n")] {
            let active = phrases.filter { !claimed($0) }.sorted { $0.count > $1.count }
            guard let expression = wholeWordExpression(for: active) else { continue }
            let matches = expression.matches(in: result, range: NSRange(result.startIndex..., in: result))
            for match in matches.reversed() {
                guard let phraseRange = Range(match.range, in: result),
                      !shouldKeepSpokenLayoutPhrase(phraseRange, in: result, exclusions: exclusions) else { continue }
                let fullRange = layoutCommandSpan(for: phraseRange, in: result)
                DictationCleanCommands.replace(fullRange, with: replacement, in: &result, shifting: &exclusions)
            }
        }
        return result
    }

    private static func shouldKeepSpokenLayoutPhrase(
        _ phraseRange: Range<String.Index>,
        in text: String,
        exclusions: [Range<String.Index>]
    ) -> Bool {
        if exclusions.contains(where: { $0.overlaps(phraseRange) }) { return true }
        if phraseRange.lowerBound > text.startIndex,
           DictationCleanCommands.openingQuotes.contains(text[text.index(before: phraseRange.lowerBound)]) {
            return true
        }
        if let before = DictationCleanCommands.previousWord(before: phraseRange.lowerBound, in: text),
           layoutCommandDeterminers.contains(before) {
            return true
        }
        if let after = nextWord(after: phraseRange.upperBound, in: text),
           layoutCommandFollowers.contains(after) {
            return true
        }
        return false
    }

    private static func nextWord(after index: String.Index, in text: String) -> String? {
        var cursor = index
        while cursor < text.endIndex, text[cursor] == " " || text[cursor] == "\t" {
            cursor = text.index(after: cursor)
        }
        let start = cursor
        while cursor < text.endIndex {
            let char = text[cursor]
            if char.isLetter || char.isNumber || char == "'" || char == "\u{2019}" {
                cursor = text.index(after: cursor)
            } else {
                break
            }
        }
        guard start < cursor else { return nil }
        return text[start..<cursor].lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
    }

    private static func layoutCommandSpan(
        for phraseRange: Range<String.Index>, in text: String
    ) -> Range<String.Index> {
        var start = phraseRange.lowerBound
        while start > text.startIndex {
            let prev = text.index(before: start)
            if text[prev] == " " || text[prev] == "\t" { start = prev } else { break }
        }
        if start > text.startIndex {
            let prev = text.index(before: start)
            if text[prev] == "," || text[prev] == ";" {
                start = prev
                while start > text.startIndex {
                    let beforePunct = text.index(before: start)
                    if text[beforePunct] == " " || text[beforePunct] == "\t" { start = beforePunct } else { break }
                }
            }
        }
        var end = phraseRange.upperBound
        while end < text.endIndex, ".,;:!?".contains(text[end]) {
            end = text.index(after: end)
        }
        while end < text.endIndex, text[end] == " " || text[end] == "\t" {
            end = text.index(after: end)
        }
        return start..<end
    }

    /// Any user trigger inside a phrase, as whole words, keeps that phrase literal.
    static func claims(_ triggers: [String]) -> (String) -> Bool {
        let trimmed = triggers.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        // One expression for every trigger: compiling one per trigger and phrase overflows the regex cache.
        guard let expression = wholeWordExpression(for: trimmed) else { return { _ in false } }
        return { phrase in
            expression.firstMatch(in: phrase, range: NSRange(phrase.startIndex..., in: phrase)) != nil
        }
    }

    /// Any of `phrases` as whole words, case-insensitive; nil when there are none.
    static func wholeWordExpression(for phrases: [String]) -> NSRegularExpression? {
        guard !phrases.isEmpty else { return nil }
        let alternatives = phrases.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        return try? NSRegularExpression(
            pattern: "(?<![\\p{L}\\p{N}])(?:\(alternatives))(?![\\p{L}\\p{N}])", options: [.caseInsensitive])
    }

    /// A standalone filler, lowercase or capitalized only, so "ER" stays; a hyphen or a
    /// question keeps the word too ("uh-huh", "\u{BF}eh?").
    private static let fillerPattern: String = {
        let alternation = fillers.sorted { $0.count > $1.count }
            .map { "[\($0.prefix(1).uppercased())\($0.prefix(1))]\($0.dropFirst())" }
            .joined(separator: "|")
        return "(?<![\\p{L}\\p{N}\u{BF}-])(?:\(alternation))(?![\\p{L}\\p{N}-]|[ \\t]*\\?)"
    }()

    /// Removes standalone fillers plus one trailing comma/semicolon each
    /// ("um, hello" → "hello"), then repairs the seams: collapsed spaces
    /// and no space left hanging before closing punctuation ("hello um."
    /// → "hello.").
    static func strippingFillers(_ text: String) -> String {
        var result = text.replacingOccurrences(
            of: fillerPattern + "[,;]?\\s*", with: "", options: [.regularExpression])
        result = result.replacingOccurrences(
            of: "\\s+(?=[.,;:!?…])", with: "", options: [.regularExpression])
        return result.replacingOccurrences(
            of: "\\s{2,}", with: " ", options: [.regularExpression])
    }

    /// Removes only the filler words; their punctuation stays and still reads as a pause.
    static func droppingFillerWords(_ text: String) -> String {
        text.replacingOccurrences(of: fillerPattern, with: "", options: [.regularExpression])
    }

    /// One regex pass prevents replacements from cascading into later rules:
    /// when "alpha" → "beta" and "beta" → "gamma", dictated "alpha" remains
    /// "beta" — the first matching rule is the user's spelling authority.
    /// Longest trigger first makes "pull request" win over "pull"; matches
    /// remain case-insensitive whole words with punctuation-aware boundaries.
    static func applying(
        _ replacements: [DictationReplacement], to text: String
    ) -> String {
        let ordered = canonical(replacements)
            .sorted { $0.trigger.count > $1.trigger.count }
        guard let expression = wholeWordExpression(for: ordered.map(\.trigger)) else { return text }

        let source = text as NSString
        let result = NSMutableString(string: text)
        let matches = expression.matches(
            in: text, range: NSRange(location: 0, length: source.length))
        for match in matches.reversed() {
            let heard = source.substring(with: match.range)
            guard let rule = ordered.first(where: {
                $0.trigger.compare(
                    heard, options: [.caseInsensitive]) == .orderedSame
            }) else { continue }
            // Replace exact ranges rather than regex templates: "$1" and "\"
            // in a user's preferred spelling must remain literal.
            result.replaceCharacters(in: match.range, with: rule.replacement)
        }
        return result as String
    }

    /// Ranges in `text` that explicit replacement rules will claim, so earlier
    /// passes (such as personal vocabulary) leave multi-word triggers intact.
    static func replacementRanges(
        for replacements: [DictationReplacement], in text: String
    ) -> [Range<String.Index>] {
        let ordered = canonical(replacements).sorted { $0.trigger.count > $1.trigger.count }
        guard !text.isEmpty, let expression = wholeWordExpression(for: ordered.map(\.trigger)) else { return [] }
        return expression.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text) }
    }

    // MARK: - Storage codec (UserDefaults carries the rules as one JSON string)

    public static func decode(replacements json: String) -> [DictationReplacement] {
        guard let data = json.data(using: .utf8),
            let rules = try? JSONDecoder().decode(
                [DictationReplacement].self, from: data)
        else { return [] }
        return canonical(rules)
    }

    public static func encode(_ replacements: [DictationReplacement]) -> String {
        guard let data = try? JSONEncoder().encode(canonical(replacements)),
            let json = String(bytes: data, encoding: .utf8)
        else { return "[]" }
        return json
    }

    /// Settings normally writes clean rules, but defaults can be edited or
    /// inherited from older builds. Keep the newest case-insensitive trigger,
    /// trim trigger edges, and reject deletion-shaped empty values so the UI
    /// never receives duplicate ForEach identities or dead matchers.
    /// The ordered semantic value shared by matching, storage and import review.
    public static func canonical(
        _ replacements: [DictationReplacement]
    ) -> [DictationReplacement] {
        var newestFirst: [DictationReplacement] = []
        var seenTriggers = Set<String>()
        for rule in replacements.reversed() {
            let trigger = rule.trigger.precomposedStringWithCanonicalMapping
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trigger.isEmpty,
                !rule.replacement.trimmingCharacters(
                    in: .whitespacesAndNewlines).isEmpty,
                seenTriggers.insert(
                    trigger.folding(options: [.caseInsensitive], locale: nil)).inserted
            else { continue }
            newestFirst.append(DictationReplacement(
                trigger: trigger, replacement: rule.replacement))
        }
        return newestFirst.reversed()
    }
}
