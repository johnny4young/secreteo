import Foundation

extension DictationPolishFidelity {
    private typealias Spelling = (said: String, written: String)

    private static let negationSpellings: [Spelling] = [
        (#"(do|does|did|is|are|was|were|has|have|had|could|should|would|must|need|might|ai)nt"#, "$1n't"),
        ("idk", "I don't know"), ("ningun", "ning\u{FA}n")
    ]
    /// Words that may mean something else, read as a negation only when the rewrite replaced them like this.
    private static let ambiguousSpellings: [(spelling: Spelling, rewrite: String)] = [
        (("cant", "can't"), #"can(?:['\x{2019}]t|not)?"#),
        (("wont", "won't"), #"will|won['\x{2019}]t|\p{L}+['\x{2019}]ll"#),
        (("jamas", "jam\u{E1}s"), #"jam\x{E1}s"#),
        ((#"(do|does|did)nt know nothing(?= about\b|[ \t]*(?:[.,;:!?]|$))"#, "$1n't know anything"),
         #"(?:\p{L}+n['\x{2019}]t|not) know anything"#)
    ]
    private static let longestNegatedPhrase = 8

    /// Contractions without their apostrophe, "idk" and "ningun" in their full spelling.
    static func spellingOutNegations(in text: String, rewrite: String? = nil) -> String {
        let ambiguous = ambiguousSpellings.filter { entry in
            guard let rewrite else { return false }
            return rewrite.range(of: wholeWords(entry.spelling.said), options: wordOptions) == nil
                && rewrite.range(of: wholeWords(entry.rewrite), options: wordOptions) != nil
        }
        return (ambiguous.map(\.spelling) + negationSpellings).reduce(text) { text, spelling in
            text.replacingOccurrences(of: wholeWords(spelling.said), with: spelling.written, options: wordOptions)
        }
    }

    private static let wordOptions: String.CompareOptions = [.regularExpression, .caseInsensitive]

    private static func wholeWords(_ pattern: String) -> String {
        #"(?<![\p{L}\p{N}'\x{2019}])(?:"# + pattern + #")(?![\p{L}\p{N}'\x{2019}])"#
    }

    /// Whether every "not" still negates the words it was said with: "don't call Ana" may not pay for
    /// "don't call Luis". Each phrase is as long as it takes to be the only one in both texts.
    static func keepsNegatedPhrases(of original: String, in candidate: String) -> Bool {
        let said = phraseWords(in: original)
        let written = phraseWords(in: candidate)
        let saidPlaces = Dictionary(grouping: said.indices) { said[$0] }
        let writtenPlaces = Dictionary(grouping: written.indices) { written[$0] }
        return said.indices.filter { said[$0] == "not" }.allSatisfy { negation in
            let words = said[(negation + 1)...]
            guard let first = words.first else { return false }
            var before = saidPlaces[first] ?? []
            var after = writtenPlaces[first] ?? []
            // "Don't you think so?" as "You think so, don't you?".
            if before.count == 1, written.suffix(3) == ["not", first, ""] { return true }
            for length in 1...longestNegatedPhrase {
                let phrase = words.prefix(length)
                before.removeAll { !said[$0...].starts(with: phrase) }
                after.removeAll { !written[$0...].starts(with: phrase) }
                if before.count == 1, after.count <= 1 {
                    return after.first.map { $0 > 0 && written[$0 - 1] == "not" } ?? false
                }
            }
            return false
        }
    }

    /// Words without apostrophes, each negative contraction as "not", and an empty word at the end.
    private static func phraseWords(in text: String) -> [String] {
        words(in: text).map { word in
            negationMarker(for: word) == "not" ? "not" : word.replacingOccurrences(of: "'", with: "")
        } + [""]
    }
}
