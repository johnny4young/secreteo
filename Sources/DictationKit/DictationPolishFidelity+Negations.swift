import Foundation

extension DictationPolishFidelity {
    private static let negationSpellings = [
        (#"(do|does|did|is|are|was|were|has|have|had|could|should|would|must|need|might|ai)nt"#, "$1n't"),
        ("idk", "I don't know"), ("jamas", "jam\u{E1}s"), ("ningun", "ning\u{FA}n")
    ]
    /// Also ordinary words, so they count as contractions only when the rewrite replaced them with one of these.
    private static let ambiguousContractions = [
        (word: "cant", contraction: "can't", rewrites: #"\bcan(?:['\x{2019}]t|not)?\b"#),
        (word: "wont", contraction: "won't", rewrites: #"\b(?:will|won['\x{2019}]t)\b|['\x{2019}]ll\b"#)
    ]
    /// What a doubled negation becomes once the clause keeps only the first one.
    private static let positiveForms = [
        "nothing": "anything", "nobody": "any(?:body|one)", "no one": "any(?:body|one)", "none": "any",
        "no": "any", "never": "ever", "ning\u{FA}n": ""
    ]
    /// Negations of the words right after them, unlike "nothing" or "nadie".
    private static let phraseNegations: Set<String> = [
        "no", "not", "never", "without", "nunca", "jam\u{E1}s", "sin"
    ]
    private static let phraseConnectors: Set<String> = [
        "a", "an", "the", "to", "al", "el", "la", "los", "las", "un", "una", "de"
    ]

    /// Contractions without their apostrophe, "idk" and unaccented Spanish negations, in their full spelling.
    static func spellingOutNegations(in text: String, rewrite: String? = nil) -> String {
        var spelled = negationSpellings.reduce(text) { text, spelling in
            replacingWord(spelling.0, with: spelling.1, in: text)
        }
        guard let rewrite else { return spelled }
        for form in ambiguousContractions
        where !containsWord(form.word, in: rewrite, caseSensitive: false)
            && rewrite.range(of: form.rewrites, options: [.regularExpression, .caseInsensitive]) != nil {
            spelled = replacingWord(form.word, with: form.contraction, in: spelled)
        }
        return spelled
    }

    private static func replacingWord(_ pattern: String, with replacement: String, in text: String) -> String {
        text.replacingOccurrences(
            of: #"(?<![\p{L}\p{N}'\x{2019}])"# + "(?:\(pattern))" + #"(?![\p{L}\p{N}'\x{2019}])"#,
            with: replacement, options: [.regularExpression, .caseInsensitive])
    }

    /// Drops the negation a doubled one no longer needs, when the rewrite still negates the same verb:
    /// "don't know nothing" as "doesn't know anything", or "no vino nadie" as "nadie vino".
    static func collapsingDoubledNegations(in text: String, candidate: String) -> String {
        let text = text.replacingOccurrences(of: "\u{2019}", with: "'")
        let candidate = candidate.replacingOccurrences(of: "\u{2019}", with: "'")
        func isWritten(_ pattern: String) -> Bool {
            candidate.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
        let negated = #"(?:n't|\b(?:not|cannot|never|no))[ \t]+"#
        let between = #"(?:[ \t]+\p{L}+){0,2}?[ \t]+"#
        let doubled = negated + #"(\p{L}+)"# + between + #"(nothing|nobody|no one|none|no|never|ning\x{FA}n)\b"#
        let collapsed = removing(group: 2, of: doubled, in: text) { groups in
            guard let positive = positiveForms[groups[2].lowercased()] else { return false }
            return isWritten(negated + groups[1] + between + positive + #"\b"#)
        }
        let trailing = #"\b(no)[ \t]+(\p{L}+)[ \t]+(nadie|nada|nunca|jam\x{E1}s|ninguno|ninguna)\b"#
        return removing(group: 1, of: trailing, in: collapsed) { groups in
            isWritten(#"\b"# + groups[3] + #"[ \t]+"# + groups[2] + #"\b"#)
        }
    }

    private static func removing(
        group: Int, of pattern: String, in text: String, when isCollapsed: ([String]) -> Bool
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
        var result = text
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            let groups = (0..<match.numberOfRanges).compactMap { index in
                Range(match.range(at: index), in: text).map { String(text[$0]) }
            }
            if isCollapsed(groups), let range = Range(match.range(at: group), in: result) {
                result.replaceSubrange(range, with: "")
            }
        }
        return result
    }

    /// Whether a phrase that was only negated is now only affirmed, or the reverse: "don't call Ana, call Luis"
    /// as "call Ana, don't call Luis". Negations near a phrase, but not next to it, decide nothing.
    static func movesNegation(from original: String, to candidate: String) -> Bool {
        let after = phrasePolarities(in: candidate)
        return phrasePolarities(in: original).contains { phrase, polarity in
            guard let rewritten = after[phrase] else { return false }
            return (polarity == [true] && rewritten == [false]) || (polarity == [false] && rewritten == [true])
        }
    }

    /// Each word with the next one, skipping connectors: true where negated, false where affirmed, nil where
    /// unclear. Only the first word is a stem, so "llames a Ana" and "llama a Ana" are one phrase.
    private static func phrasePolarities(in text: String) -> [String: Set<Bool?>] {
        let clauses = text.split { ",.;:!?\u{2026}\u{2014}\n".contains($0) }.map { clause in
            words(in: String(clause)).filter { !phraseConnectors.contains($0) }
        }
        let all = clauses.flatMap { clause in
            clause.enumerated().map { (word: $1, marker: negationMarker(for: $1), startsClause: $0 == 0) }
        }
        var polarities: [String: Set<Bool?>] = [:]
        for (index, item) in all.enumerated() where item.marker == nil {
            let next = index + 1 < all.count ? all[index + 1].word : ""
            let previous = all[max(0, index - 4)..<index]
            let isNegated = !item.startsClause && previous.last?.marker.map(phraseNegations.contains) == true
            let isNearNegation = previous.contains { $0.marker != nil }
            polarities["\(item.word.prefix(4)) \(next)", default: []]
                .insert(isNegated ? true : isNearNegation ? nil : false)
        }
        return polarities
    }
}
