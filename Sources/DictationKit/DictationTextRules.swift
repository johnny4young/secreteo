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
/// filler removal, spoken layout/domain/quantity commands, and personal vocabulary
/// normalization. Runs AFTER transcription, on the final text only.
public enum DictationTextRules {
    /// Output of deterministic Clean rules alongside any inline `literal`-escaped
    /// phrases that survived all Clean passes (for downstream Polish fidelity).
    public struct CleanResult: Equatable, Sendable {
        public let text: String
        public let literalProtectedTerms: [String]

        public init(text: String, literalProtectedTerms: [String] = []) {
            self.text = text
            self.literalProtectedTerms = literalProtectedTerms
        }
    }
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
    /// Words that often end a clause ("that", "another", "otro") stay out so they still break.
    private static let layoutCommandDeterminers: Set<String> = [
        "a", "an", "the", "my", "your", "his", "her", "its", "our", "their", "each", "every",
        "un", "una", "el", "la", "del", "al", "mi", "tu", "su", "nuestro", "nuestra", "cada"
    ]

    /// Prepositions that keep an unpunctuated layout phrase literal; after a pause only
    /// the partitive ones do, since "para" or "for" may start the next line.
    private static let partitiveFollowers: Set<String> = ["de", "del", "of"]
    private static let layoutCommandFollowers = partitiveFollowers.union(["sobre", "for", "para"])

    public static func apply(
        _ text: String,
        replacements: [DictationReplacement],
        removeFillers: Bool,
        spokenCommands: Bool = false,
        vocabulary: [String] = [],
        preservesCodeTokens: Bool = false,
        lexicon: DictationLexicon = .system
    ) -> String {
        applyWithMetadata(
            text,
            replacements: replacements,
            removeFillers: removeFillers,
            spokenCommands: spokenCommands,
            vocabulary: vocabulary,
            preservesCodeTokens: preservesCodeTokens,
            lexicon: lexicon
        ).text
    }

    public static func applyWithMetadata(
        _ text: String,
        replacements: [DictationReplacement],
        removeFillers: Bool,
        spokenCommands: Bool = false,
        vocabulary: [String] = [],
        preservesCodeTokens: Bool = false,
        lexicon: DictationLexicon = .system
    ) -> CleanResult {
        var result = text
        if removeFillers {
            result = strippingFillers(result)
        }
        let ordered = canonical(replacements)
        let triggers = ordered.map(\.trigger)
        let claimed = claims(triggers)
        var keepsBreaks = false
        var literalRanges: [Range<String.Index>] = []
        var survivingLiterals: [String] = []
        if spokenCommands {
            let escaped = DictationLiteralEscape.applying(
                to: result,
                options: .init(
                    claimed: claimed,
                    userReplacementRanges: replacementRanges(for: ordered, in: result),
                    vocabulary: vocabulary,
                    preservesCodeTokens: preservesCodeTokens,
                    lexicon: lexicon))
            result = escaped.text
            literalRanges = escaped.literalRanges
            let commanded = applyingSpokenCommands(to: result, except: triggers, shifting: &literalRanges)
            keepsBreaks = commanded != result
            let punctExcluded = replacementRanges(for: ordered, in: commanded)
            result = DictationCleanCommands.applyingSpokenPunctuation(
                to: commanded, claimed: claimed, excludedRanges: punctExcluded, shifting: &literalRanges)
            let correctionExcluded = replacementRanges(for: ordered, in: result)
            result = DictationCleanCommands.applyingSelfCorrections(
                to: result, claimed: claimed, excludedRanges: correctionExcluded, shifting: &literalRanges)
            let parallelExcluded = replacementRanges(for: ordered, in: result)
            result = DictationCleanCommands.applyingParallelRepairs(
                to: result, claimed: claimed, excludedRanges: parallelExcluded,
                heard: removeFillers ? droppingFillerWords(text) : nil, shifting: &literalRanges)
            result = DictationSpokenDomains.applying(
                to: result,
                options: .init(
                    claimed: claimed,
                    excludedRanges: { replacementRanges(for: ordered, in: $0) },
                    vocabulary: vocabulary,
                    preservesCodeTokens: preservesCodeTokens,
                    lexicon: lexicon),
                shifting: &literalRanges)
            let quantityExcluded = replacementRanges(for: ordered, in: result)
            result = DictationSpokenQuantities.applying(
                to: result, claimed: claimed, excludedRanges: quantityExcluded, shifting: &literalRanges)
            let questionExcluded = replacementRanges(for: ordered, in: result)
            result = DictationCleanCommands.applyingImplicitQuestions(
                to: result, claimed: claimed, excludedRanges: questionExcluded,
                preservesCodeTokens: preservesCodeTokens, shifting: &literalRanges)
            survivingLiterals = literalRanges.map { String(result[$0]) }
        }
        if !vocabulary.isEmpty {
            let excluded = replacementRanges(for: ordered, in: result) + literalRanges
            result = DictationVocabularyNormalizer.applying(
                vocabulary, to: result, claimed: claimed, excludedRanges: excluded,
                preservesCodeTokens: preservesCodeTokens, lexicon: lexicon)
        }
        result = applying(ordered, to: result)
        // A break the user asked for at either end is part of the text.
        let trimmed = result.trimmingCharacters(in: keepsBreaks ? .whitespaces : .whitespacesAndNewlines)
        return CleanResult(text: trimmed, literalProtectedTerms: survivingLiterals)
    }

    /// Normalizes a spoken correction target using only non-destructive token formatting
    /// (domains, code mentions, quantities, vocabulary, and replacements), never layout breaks,
    /// punctuation commands, self-corrections, parallel repairs, or implicit questions.
    public static func normalizeCorrectionTarget(
        _ target: String,
        replacements: [DictationReplacement],
        vocabulary: [String] = [],
        preservesCodeTokens: Bool = false,
        lexicon: DictationLexicon = .system
    ) -> String {
        let ordered = canonical(replacements)
        let claimed = claims(ordered.map(\.trigger))
        var unusedLiterals: [Range<String.Index>] = []
        var result = DictationSpokenDomains.applying(
            to: target,
            options: .init(
                claimed: claimed,
                excludedRanges: { replacementRanges(for: ordered, in: $0) },
                vocabulary: vocabulary,
                preservesCodeTokens: preservesCodeTokens,
                lexicon: lexicon),
            shifting: &unusedLiterals)
        let quantityExcluded = replacementRanges(for: ordered, in: result)
        result = DictationSpokenQuantities.applying(
            to: result, claimed: claimed, excludedRanges: quantityExcluded)
        if !vocabulary.isEmpty {
            let excluded = replacementRanges(for: ordered, in: result)
            result = DictationVocabularyNormalizer.applying(
                vocabulary, to: result, claimed: claimed, excludedRanges: excluded,
                preservesCodeTokens: preservesCodeTokens, lexicon: lexicon)
        }
        result = applying(ordered, to: result)
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The phrase becomes a line or paragraph break when not framed as prose.
    /// Recognizer commas and closing punctuation around a command are dropped;
    /// sentence punctuation before it stays ("Hi. New line. World" → "Hi.\nWorld").
    static func applyingSpokenCommands(to text: String, except triggers: [String]) -> String {
        var unusedLiterals: [Range<String.Index>] = []
        return applyingSpokenCommands(to: text, except: triggers, shifting: &unusedLiterals)
    }

    static func applyingSpokenCommands(
        to text: String, except triggers: [String], shifting literalRanges: inout [Range<String.Index>]
    ) -> String {
        let claimed = claims(triggers)
        let longestFirst = wholeWordExpression(for: triggers.sorted { $0.count > $1.count })
        // Decomposed accents (i + U+0301) must match the precomposed phrases.
        var result = text.precomposedStringWithCanonicalMapping
        var shiftedLiterals = DictationCleanCommands.mapRanges(literalRanges, from: text, to: result)
        var didMutate = false
        for (phrases, replacement) in [(paragraphCommands, "\n\n"), (lineBreakCommands, "\n")] {
            let active = phrases.filter { !claimed($0) }.sorted { $0.count > $1.count }
            guard let expression = wholeWordExpression(for: active) else { continue }
            // A longer user trigger keeps the command inside it; found anew after each pass's edits.
            let userNSRanges = longestFirst?.matches(in: result, range: NSRange(result.startIndex..., in: result))
                .map(\.range) ?? []
            let codeNSRanges = DictationLiteralEscape.codeSpanRanges(in: result)
                .map { NSRange($0, in: result) }
            let matches = expression.matches(in: result, range: NSRange(result.startIndex..., in: result))
            for match in matches.reversed() {
                guard let phrase = Range(match.range, in: result),
                      !userNSRanges.contains(where: { NSIntersectionRange($0, match.range) == match.range }),
                      !codeNSRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }),
                      !shiftedLiterals.contains(where: { $0.overlaps(phrase) }),
                      !readsAsProse(phrase, in: result) else { continue }
                let span = layoutCommandSpan(for: phrase, in: result)
                DictationCleanCommands.replace(span, with: replacement, in: &result, shifting: &shiftedLiterals)
                didMutate = true
            }
        }
        if didMutate { literalRanges = shiftedLiterals }
        return didMutate ? result : text
    }

    private static func readsAsProse(_ phrase: Range<String.Index>, in text: String) -> Bool {
        if phrase.lowerBound > text.startIndex,
           DictationCleanCommands.openingQuotes.contains(text[text.index(before: phrase.lowerBound)]) {
            return true
        }
        if followsDeterminer(phrase, in: text) { return true }
        // "punto y aparte para..." is a command; only a determiner makes it prose.
        guard text[phrase].lowercased() != "punto y aparte" else { return false }
        let next = text[phrase.upperBound...].drop { $0 == " " || $0 == "\t" }.prefix(while: \.isLetter)
        let followers = followsPause(phrase, in: text) ? partitiveFollowers : layoutCommandFollowers
        return followers.contains(next.lowercased())
    }

    private static func followsDeterminer(_ phrase: Range<String.Index>, in text: String) -> Bool {
        let head = text[..<phrase.lowerBound]
        guard let word = DictationCleanCommands.previousWord(before: phrase.lowerBound, in: text),
              layoutCommandDeterminers.contains(word),
              let start = head.range(of: word, options: [.backwards, .caseInsensitive])?.lowerBound
        else { return false }
        switch word {
        case "una": // "a la una" is a time.
            return DictationCleanCommands.previousWord(before: start, in: text) != "la"
        case "a": // English only, and a capital one inside a sentence is a label ("Plan A").
            let previous = text[..<start].last { $0 != " " && $0 != "\t" }
            let isLabel = text[start] == "A" && (previous?.isLetter == true || previous?.isNumber == true)
            return !isLabel && text[phrase].lowercased().hasPrefix("new")
        default:
            return true
        }
    }

    /// True after punctuation, a line break or another layout phrase.
    private static func followsPause(_ phrase: Range<String.Index>, in text: String) -> Bool {
        var head = text[..<phrase.lowerBound]
        while head.last == " " || head.last == "\t" { head = head.dropLast() }
        guard let last = head.last else { return false }
        if ",;".contains(last) || DictationCleanCommands.sentenceEnders.contains(last) { return true }
        let words = head.lowercased()
        return (paragraphCommands + lineBreakCommands).contains { words.hasSuffix($0) }
    }

    /// The phrase plus the spaces and recognizer punctuation that belong to the command.
    private static func layoutCommandSpan(
        for phrase: Range<String.Index>, in text: String
    ) -> Range<String.Index> {
        let leading = text[..<phrase.lowerBound].range(
            of: "[ \\t]*[,;]?[ \\t]*\\z", options: .regularExpression)
        let trailing = text.range(
            of: "[.,;:!?]*[ \\t]*", options: [.regularExpression, .anchored],
            range: phrase.upperBound..<text.endIndex)
        return (leading?.lowerBound ?? phrase.lowerBound)..<(trailing?.upperBound ?? phrase.upperBound)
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
