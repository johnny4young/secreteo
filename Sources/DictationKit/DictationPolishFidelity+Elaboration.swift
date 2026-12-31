import Foundation
import NaturalLanguage

extension DictationPolishFidelity {
    private static let trailingClosers: Set<Character> = ["\"", "'", "\u{201D}", "\u{2019}", "\u{00BB}", ")", "]"]
    private static let leadingOpeners: Set<Character> = ["\u{00BF}", "\"", "'", "\u{201C}", "\u{2018}", "\u{00AB}", "("]

    private static let interrogativeOpeners: Set<String> = [
        "what", "when", "where", "who", "why", "how", "which", "whose",
        "is", "are", "do", "does", "did", "can", "could", "will", "would", "should",
        "que", "cuando", "donde", "quien", "como", "cual", "cuanto"
    ]

    private static let elaborationStopwords: Set<String> = [
        // English function words, fillers, and contraction fragments.
        "a", "an", "the", "and", "or", "but", "if", "so", "as", "at", "by", "for", "in", "of", "on", "to", "up",
        "with", "from", "into", "about", "than", "then", "that", "this", "these", "those", "it", "its",
        "i", "me", "my", "we", "us", "our", "you", "your", "he", "him", "his", "she", "her", "they", "them", "their",
        "be", "am", "is", "are", "was", "were", "been", "being", "have", "has", "had", "do", "does", "did",
        "will", "would", "shall", "should", "can", "could", "may", "might", "must",
        "um", "uh", "erm", "ah", "oh", "well", "like", "just",
        "s", "t", "m", "d", "ve", "ll", "re", "n", "don", "didn", "doesn", "won", "isn", "aren",
        "wasn", "weren", "hasn", "haven", "hadn", "couldn", "wouldn", "shouldn", "let",
        // Spanish function words and fillers.
        "el", "la", "los", "las", "un", "una", "unos", "unas", "y", "e", "o", "u", "pero", "si", "como",
        "de", "del", "al", "en", "con", "por", "para", "sobre", "entre", "hasta", "desde", "hacia", "se", "su", "sus",
        "yo", "tu", "mi", "mis", "nos", "le", "les", "lo", "me", "te", "que", "es", "son", "fue", "eran",
        "esta", "este", "estos", "estas", "ese", "esa", "esos", "esas", "estar", "ser", "haber", "hay",
        "eh", "pues", "bueno", "entonces", "o sea"
    ]

    private static let currencyWords: Set<String> = [
        "dollar", "dollars", "buck", "bucks", "dolar", "dolares", "cent", "cents", "centavo", "centavos",
        "peso", "pesos", "euro", "euros", "pound", "pounds", "libra", "libras", "percent", "ciento",
        "million", "millions", "billion", "billions", "thousand", "millon", "millones", "mil"
    ]

    private struct SentenceInfo {
        let text: String
        let terminator: Character?
        var isQuestion: Bool { terminator == "?" }
        var isDeclarative: Bool { terminator == "." }
    }

    private static let contextTagPattern = #"</?context\b[^>]*>"#

    static func elaborationViolation(
        original: String,
        candidate: String,
        protectedTerms: [String],
        literalPhrases: [String]
    ) -> Violation? {
        let origSentences = splitSentences(original)
        let candSentences = splitSentences(candidate)
        let termRegex = compileTermsRegex(protectedTerms + literalPhrases)
        let candTokens = contentTokens(of: candidate, termRegex: termRegex)
        let added = addedWords(
            in: candTokens, comparedTo: contentTokens(of: original, termRegex: termRegex))
        if isAnsweredQuestion(
            original: original, origSentences: origSentences,
            candSentences: candSentences, candTokens: candTokens,
            added: added, termRegex: termRegex) {
            return .answeredQuestion
        }
        if hasAddedContent(
            candTokens: candTokens,
            sentenceDelta: candSentences.count - origSentences.count,
            added: added) {
            return .addedContent
        }
        return nil
    }

    /// Rejects echoed context prefixes or leaked `<context>` tags when `previousContext` was supplied.
    public static func repeatsContextPrefix(
        original: String, candidate: String, context: String
    ) -> Bool {
        let trimmedContext = context.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedContext.isEmpty else { return false }
        let candHasTag = candidate.range(
            of: contextTagPattern, options: [.regularExpression, .caseInsensitive]) != nil
        let origHasTag = original.range(
            of: contextTagPattern, options: [.regularExpression, .caseInsensitive]) != nil
        if candHasTag && !origHasTag {
            return true
        }
        let contextWords = words(in: trimmedContext).map(foldToken)
        let candidateWords = words(in: candidate).map(foldToken)
        let originalWords = words(in: original).map(foldToken)
        guard contextWords.count >= 3, candidateWords.count >= 3 else { return false }
        if candidateWords.starts(with: contextWords), !opens(originalWords, with: contextWords) {
            return true
        }
        if candidateWords.count >= 4, contextWords.count >= 4 {
            let prefix = Array(candidateWords.prefix(4))
            if opens(originalWords, with: prefix) { return false }
            for start in 0...(contextWords.count - 4) where Array(contextWords[start..<(start + 4)]) == prefix {
                return true
            }
        }
        return false
    }

    /// True when `opening` is what `original` starts with once repeats and fillers are gone.
    private static func opens(_ original: [String], with opening: [String]) -> Bool {
        var rest = opening[...]
        for word in original.prefix(opening.count + 4) where word == rest.first { rest.removeFirst() }
        return rest.isEmpty
    }

    private static func isAnsweredQuestion(
        original: String,
        origSentences: [SentenceInfo],
        candSentences: [SentenceInfo],
        candTokens: [ContentToken],
        added: Set<String>,
        termRegex: NSRegularExpression?
    ) -> Bool {
        let origQuestions = origSentences.filter(\.isQuestion)
        let candQuestions = candSentences.filter(\.isQuestion).count
        let origStatements = origSentences.count - origQuestions.count
        let candStatements = candSentences.count - candQuestions
        if candQuestions < origQuestions.count {
            // A repeated question may be merged, but not turned into a statement or lost.
            let kept = knowledge(from: candTokens)
            let asked = origQuestions.flatMap { contentTokens(of: $0.text, termRegex: termRegex) }
            if candQuestions == 0 || candStatements > origStatements
                || asked.contains(where: { !isKnown($0, in: kept) }) {
                return true
            }
        }
        if let firstQuestion = candSentences.firstIndex(where: \.isQuestion) {
            guard candStatements > origStatements || origSentences.last?.isQuestion == true
                || startsWithInterrogative(original) else { return false }
            return candSentences[(firstQuestion + 1)...].contains { sentence in
                !sentence.isQuestion && contentTokens(of: sentence.text, termRegex: termRegex)
                    .contains { added.contains($0.folded) }
            }
        }
        guard startsWithInterrogative(original), candSentences.last?.isDeclarative == true else { return false }
        // "When the build passes, run the tests" opens like a question without being one.
        if candSentences.count <= origSentences.count, startsWithInterrogative(candSentences[0].text) { return false }
        return !added.isEmpty
    }

    private static func hasAddedContent(
        candTokens: [ContentToken],
        sentenceDelta: Int,
        added: Set<String>
    ) -> Bool {
        guard !candTokens.isEmpty else { return false }
        let newCount = candTokens.filter { added.contains($0.folded) }.count
        guard newCount >= 2 else { return false }
        let ratio = Double(newCount) / Double(candTokens.count)
        return ratio > 0.35 || (sentenceDelta >= 1 && ratio > 0.25)
    }

    private static func startsWithInterrogative(_ text: String) -> Bool {
        let trimmed = text.drop { $0.isWhitespace || leadingOpeners.contains($0) }
        let openerWords = words(in: String(trimmed)).prefix(2).map(foldToken)
        guard let first = openerWords.first else { return false }
        if interrogativeOpeners.contains(first) { return true }
        return openerWords.count == 2 && first == "por" && openerWords[1] == "que"
    }

    private struct ContentToken {
        let folded: String
        let lemma: String?
    }

    private static func isKnown(_ token: ContentToken, in knowledge: Set<String>) -> Bool {
        if knowledge.contains(token.folded) { return true }
        if let lemma = token.lemma, knowledge.contains(lemma) { return true }
        return false
    }

    private static func knowledge(from tokens: [ContentToken]) -> Set<String> {
        Set(tokens.flatMap { [$0.folded, $0.lemma].compactMap(\.self) })
    }

    /// Content words the original lacks. One spelled like a word it lost is a correction, not an addition.
    private static func addedWords(
        in candidate: [ContentToken], comparedTo original: [ContentToken]
    ) -> Set<String> {
        let said = knowledge(from: original)
        let kept = knowledge(from: candidate)
        var lost = Set(original.filter { !isKnown($0, in: kept) }.map(\.folded)).sorted()
        var added = Set<String>()
        for word in Set(candidate.filter { !isKnown($0, in: said) }.map(\.folded)).sorted() {
            if let match = lost.firstIndex(where: { isSpelledLike(word, $0) }) {
                lost.remove(at: match)
            } else {
                added.insert(word)
            }
        }
        return added
    }

    private static func isSpelledLike(_ lhs: String, _ rhs: String) -> Bool {
        let limit = max(lhs.count, rhs.count) / 2
        return DictationVocabularyNormalizer.damerauLevenshteinDistance(lhs, rhs, limit: limit) <= limit
    }

    private static func contentTokens(of text: String, termRegex: NSRegularExpression?) -> [ContentToken] {
        let cleaned = strippingTerms(using: termRegex, from: strippingIdentifiers(from: text))
        // Fresh tagger per call: NLTagger is not thread-safe.
        let tagger = NLTagger(tagSchemes: [.lemma])
        tagger.string = cleaned
        var result: [ContentToken] = []
        tagger.enumerateTags(
            in: cleaned.startIndex..<cleaned.endIndex,
            unit: .word,
            scheme: .lemma,
            options: [.omitPunctuation, .omitWhitespace, .omitOther]
        ) { tag, range in
            let raw = String(cleaned[range])
            let rawLower = raw.lowercased().precomposedStringWithCanonicalMapping
            // Preserve accented affirmative "sí" so it does not collide with conjunction "si" ("if").
            if rawLower == "s\u{00ED}" {
                result.append(ContentToken(folded: "s\u{00ED}", lemma: "s\u{00ED}"))
                return true
            }
            let folded = foldToken(raw)
            let isCurrencyPrefix = isCurrencyCodePrefix(raw: raw, upperBound: range.upperBound, in: cleaned)
            guard !folded.isEmpty,
                  folded.contains(where: \.isLetter),
                  !folded.contains(where: \.isNumber),
                  !isCurrencyPrefix,
                  !folded.split(separator: "'").allSatisfy({ elaborationStopwords.contains(String($0)) }),
                  !currencyWords.contains(folded),
                  NumberWords.values[folded] == nil,
                  !NumberWords.connectors.contains(folded) else { return true }
            let lemma = tag.map { foldToken($0.rawValue) }.flatMap { $0.isEmpty ? nil : $0 }
            if let lemma, elaborationStopwords.contains(lemma) { return true }
            result.append(ContentToken(folded: folded, lemma: lemma))
            return true
        }
        return result
    }

    private static func isCurrencyCodePrefix(raw: String, upperBound: String.Index, in text: String) -> Bool {
        guard raw.count <= 3,
              raw.allSatisfy({ $0.isASCII && $0.isLetter }),
              upperBound < text.endIndex,
              ["$", "\u{20AC}", "\u{00A3}"].contains(text[upperBound]) else { return false }
        let afterSymbol = text.index(after: upperBound)
        return afterSymbol < text.endIndex && text[afterSymbol].isASCII && text[afterSymbol].isNumber
    }

    private static func compileTermsRegex(_ terms: [String]) -> NSRegularExpression? {
        let escaped = terms
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .sorted { $0.count > $1.count }
            .map(NSRegularExpression.escapedPattern(for:))
        guard !escaped.isEmpty else { return nil }
        let pattern = "(?<![\\p{L}\\p{N}])(?:" + escaped.joined(separator: "|") + ")(?![\\p{L}\\p{N}])"
        return try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    private static func strippingTerms(using regex: NSRegularExpression?, from text: String) -> String {
        guard let regex else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: " ")
    }

    private static func splitSentences(_ text: String) -> [SentenceInfo] {
        var sentences: [SentenceInfo] = []
        var current = ""
        let chars = Array(text)
        var index = 0
        while index < chars.count {
            let ch = chars[index]
            current.append(ch)
            let isTerminator = ch == "." || ch == "!" || ch == "?" || ch == "\u{2026}"
            if isTerminator {
                var lookahead = index + 1
                while lookahead < chars.count, trailingClosers.contains(chars[lookahead]) {
                    current.append(chars[lookahead])
                    lookahead += 1
                }
                let atBoundary = lookahead == chars.count || chars[lookahead].isWhitespace
                if atBoundary {
                    let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        sentences.append(SentenceInfo(text: trimmed, terminator: ch))
                    }
                    current = ""
                    index = lookahead
                    continue
                }
            } else if ch == "\n", index + 1 < chars.count, chars[index + 1] == "\n" {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    sentences.append(SentenceInfo(text: trimmed, terminator: nil))
                }
                current = ""
            }
            index += 1
        }
        let remainder = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !remainder.isEmpty {
            let lastNonCloser = remainder.reversed().first { !trailingClosers.contains($0) }
            let terminator: Character? = lastNonCloser.flatMap {
                ($0 == "." || $0 == "!" || $0 == "?" || $0 == "\u{2026}") ? $0 : nil
            }
            sentences.append(SentenceInfo(text: remainder, terminator: terminator))
        }
        return sentences
    }

    private static func foldToken(_ token: String) -> String {
        token.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
