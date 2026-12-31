import Foundation
import NaturalLanguage

extension DictationPolishFidelity {
    private static let trailingClosers: Set<Character> = ["\"", "'", "\u{201D}", "\u{2019}", "\u{00BB}", ")", "]"]
    private static let invertedVerbs: Set<String> = [
        "is", "are", "do", "does", "did", "can", "could", "will", "would", "should"
    ]
    private static let questionWords: Set<String> = [
        "what", "when", "where", "who", "why", "how", "which", "whose",
        "que", "cuando", "donde", "quien", "como", "cual", "cuanto"
    ]
    private static let leadingFillers: Set<String> = [
        "hey", "hi", "ok", "okay", "so", "and", "well", "um", "uh", "please",
        "oye", "hola", "y", "eh", "bueno", "pues", "entonces"
    ]
    private static let affirmations: Set<String> = ["yes", "yeah", "yep", "s\u{ED}"]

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
    }

    private static let contextTagPattern = #"</?context\b[^>]*>"#

    static func elaborationViolation(
        original: String,
        candidate: String,
        protectedTerms: [String],
        literalPhrases: [String]
    ) -> Violation? {
        let termRegex = compileTermsRegex(protectedTerms + literalPhrases)
        let said = contentTokens(of: original, termRegex: termRegex)
        let written = contentTokens(of: candidate, termRegex: termRegex)
        let added = addedWords(in: written, comparedTo: said)
        if isAnsweredQuestion(original: original, candidate: candidate, added: added, termRegex: termRegex) {
            return .answeredQuestion
        }
        let sentenceDelta = splitSentences(candidate).count - splitSentences(original).count
        return hasAddedContent(original: said, candidate: written, added: added, sentenceDelta: sentenceDelta)
            ? .addedContent : nil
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
        // The whole context, or a run of it too long to be chance.
        let echoed = contextWords.indices.map { start -> Int in
            let run = zip(contextWords[start...], candidateWords).prefix { $0 == $1 }.count
            return run == contextWords.count || run >= 4 ? run : 0
        }.max() ?? 0
        guard echoed > 0 else { return false }
        // Words the speaker said are not an echo: without them the rewrite would lose part of the original.
        return sharedWords(originalWords, Array(candidateWords.dropFirst(echoed)))
            == sharedWords(originalWords, candidateWords)
    }

    /// The length of the longest common subsequence.
    private static func sharedWords(_ lhs: [String], _ rhs: [String]) -> Int {
        var row = Array(repeating: 0, count: rhs.count + 1)
        for word in lhs {
            var diagonal = 0
            for index in rhs.indices {
                let above = row[index + 1]
                row[index + 1] = word == rhs[index] ? diagonal + 1 : max(above, row[index])
                diagonal = above
            }
        }
        return row[rhs.count]
    }

    /// True when the rewrite says yes, or states what the original only asked.
    /// It looks for the answer in the rewrite, so a question merged, corrected or left unmarked is no violation.
    private static func isAnsweredQuestion(
        original: String,
        candidate: String,
        added: Set<String>,
        termRegex: NSRegularExpression?
    ) -> Bool {
        func affirms(_ text: String) -> Bool {
            words(in: text).contains { affirmations.contains($0.precomposedStringWithCanonicalMapping) }
        }
        if affirms(candidate), !affirms(original), !words(in: original).contains("si") { return true }
        func content(_ text: String) -> Set<String> {
            Set(contentTokens(of: text, termRegex: termRegex).map { $0.lemma ?? $0.folded })
        }
        let said = splitSentences(original)
        let written = splitSentences(candidate)
        let questions = said.filter { $0.isQuestion || opensQuestion($0.text) }
        guard !questions.isEmpty else { return false }
        let stated = said.filter { !$0.isQuestion && !opensQuestion($0.text) }.map { content($0.text) }
        let kept = written.compactMap { inversion(in: $0.text) }
        let dropped = questions.compactMap { inversion(in: $0.text) }.filter { !kept.contains($0) }
        return written.contains { sentence in
            guard !sentence.isQuestion, !opensQuestion(sentence.text) else { return false }
            let meaning = content(sentence.text)
            let rewritesStatement = stated.contains {
                !meaning.isEmpty && 2 * $0.intersection(meaning).count >= meaning.count
            }
            guard !rewritesStatement else { return false }
            if contentTokens(of: sentence.text, termRegex: termRegex).contains(where: { added.contains($0.folded) }) {
                return true
            }
            // "Is the build ready?" turned into "The build is ready." adds no word.
            let order = words(in: sentence.text).map(foldToken)
            return dropped.contains { question in
                guard let subject = order.firstIndex(of: question.subject),
                      let verb = order.firstIndex(of: question.verb) else { return false }
                return subject < verb
            }
        }
    }

    /// Counts words the rewrite adds beyond those it replaces, so fixing misheard words is not adding,
    /// unless most of the rewrite is new.
    private static func hasAddedContent(
        original: [ContentToken], candidate: [ContentToken], added: Set<String>, sentenceDelta: Int
    ) -> Bool {
        let said = knowledge(from: original)
        let kept = knowledge(from: candidate)
        let new = candidate.filter { !isKnown($0, in: said) }.count
        let net = new - original.filter { !isKnown($0, in: kept) }.count
        if added.count >= 3, 2 * added.count > candidate.count { return true }
        guard net >= 2 else { return false }
        let ratio = Double(net) / Double(candidate.count)
        return ratio > 0.35 || (sentenceDelta >= 1 && ratio >= 0.25)
    }

    private static func openingWords(of text: String) -> [String] {
        Array(words(in: text).map(foldToken).drop { leadingFillers.contains($0) })
    }

    private static func opensQuestion(_ text: String) -> Bool {
        let opener = openingWords(of: text).prefix(2)
        guard let first = opener.first else { return false }
        return invertedVerbs.contains(first) || questionWords.contains(first)
            || (first == "por" && opener.last == "que")
    }

    private struct Inversion: Equatable {
        let verb: String
        let subject: String
    }

    /// "Is the build ready" puts the verb before its subject; an answer puts it after.
    private static func inversion(in text: String) -> Inversion? {
        let opener = openingWords(of: text)
        guard let verb = opener.first, invertedVerbs.contains(verb),
              let subject = opener.dropFirst().first(where: { !["the", "a", "an"].contains($0) }) else { return nil }
        return Inversion(verb: verb, subject: subject)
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
