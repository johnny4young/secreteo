import Foundation

/// A spoken correction of the last insertion. Parsing is deterministic and bilingual;
/// a phrase is a command only when what it names is in the text it would correct.
public enum DictationCorrectionCommand: Equatable, Sendable {
    case replace(String, with: String)
    case delete(String)
    case deleteLast

    /// The span of `inserted` to replace, and its replacement; nil when the command does
    /// not apply, so the dictation is ordinary text after all.
    public struct Edit: Equatable, Sendable {
        public let range: NSRange
        public let replacement: String
    }

    // Escaped so the English-source guard does not read them as Spanish prose.
    static let deleteLastPhrases: Set<String> = [
        "scratch that", "delete that", "undo that", "remove that",
        "borra eso", "borra lo \u{FA}ltimo", "borra lo ultimo", "b\u{F3}rralo", "borralo", "deshaz eso"
    ]
    private static let replacePatterns = [
        #"^(?:change|replace)\s+(.+?)\s+(?:to|with)\s+(.+)$"#,
        #"^(?:cambia|reemplaza|sustituye)\s+(.+?)\s+por\s+(.+)$"#
    ]
    private static let deletePatterns = [
        #"^(?:delete|remove)\s+(.+)$"#,
        #"^(?:borra|elimina|quita)\s+(.+)$"#
    ]

    public static func parse(_ spoken: String) -> Self? {
        let text = normalized(spoken)
        guard !text.isEmpty else { return nil }
        if deleteLastPhrases.contains(text.lowercased()) { return .deleteLast }
        for pattern in replacePatterns {
            if let groups = captures(pattern, in: text), groups.count == 2 {
                return .replace(groups[0], with: groups[1])
            }
        }
        for pattern in deletePatterns {
            if let groups = captures(pattern, in: text), groups.count == 1 { return .delete(groups[0]) }
        }
        return nil
    }

    /// The last whole-word occurrence wins: the user usually corrects what they just said.
    /// With `wholeAmounts`, "$20" never matches inside "$20.50" or "-$20", nor "5%" inside "3.5%".
    public func edit(in inserted: String, wholeAmounts: Bool = false) -> Edit? {
        switch self {
        case .deleteLast:
            return Edit(range: NSRange(location: 0, length: inserted.utf16.count), replacement: "")
        case .replace(let target, let replacement):
            guard let range = Self.lastWholeWord(target, in: inserted, wholeAmounts: wholeAmounts) else { return nil }
            return Edit(range: range, replacement: Self.matchingCase(of: inserted, at: range, for: replacement))
        case .delete(let target):
            guard let range = Self.lastWholeWord(target, in: inserted, wholeAmounts: wholeAmounts) else { return nil }
            return Edit(range: Self.includingOneSpace(range, in: inserted), replacement: "")
        }
    }

    /// Recognizers add sentence punctuation and capitals the command never meant.
    static func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    private static func captures(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        let groups = (1..<match.numberOfRanges).compactMap { index -> String? in
            Range(match.range(at: index), in: text).map { normalized(String(text[$0])) }
        }
        return groups.allSatisfy { !$0.isEmpty } ? groups : nil
    }

    private static func lastWholeWord(_ target: String, in text: String, wholeAmounts: Bool) -> NSRange? {
        let before = wholeAmounts ? #"(?<![\p{L}\p{N}\p{M}_$€£%/+\x{2212}\x{2013}-]|[\p{N}][.,:])"#
            : #"(?<![\p{L}\p{N}\p{M}])"#
        let after = wholeAmounts
            ? #"(?![.,:/+\x{2013}-]?[\p{L}\p{N}\p{M}_]|%|[ \t]+(?:hundred|thousand|mil|\p{L}*ill(?:ion|[oó]n|ones))\b)"#
            : #"(?![\p{L}\p{N}\p{M}])"#
        let pattern = before + "(?:" + pauseTolerantPattern(for: target) + ")" + after
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
           let match = regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).last {
            return match.range
        }
        return wholeAmounts ? nil : lastFoldedWholeWord(target, in: text)
    }

    private static func pauseTolerantPattern(for target: String) -> String {
        let words = target.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard words.count > 1 else { return NSRegularExpression.escapedPattern(for: target) }
        var pattern = ""
        for (index, word) in words.enumerated() {
            pattern += NSRegularExpression.escapedPattern(for: String(word))
            if index + 1 < words.count {
                let endsAlphanumeric = word.last.map { $0.isLetter || $0.isNumber } ?? false
                pattern += endsAlphanumeric ? "[.,]?[ \\t]+" : "[ \\t]+"
            }
        }
        return pattern
    }

    /// Diacritic-insensitive whole-word fallback returning an exact UTF-16 NSRange in `text`.
    /// Skips symbol-bearing targets ("C++", "$100", "foo-bar") so symbols are never silently dropped.
    private static func lastFoldedWholeWord(_ target: String, in text: String) -> NSRange? {
        guard target.unicodeScalars.allSatisfy({ scalar in
            CharacterSet.alphanumerics.contains(scalar)
                || CharacterSet.nonBaseCharacters.contains(scalar)
                || scalar == " " || scalar == "\t" || scalar == "." || scalar == ","
        }) else { return nil }
        guard let tokenRegex = try? NSRegularExpression(pattern: #"[\p{L}\p{N}\p{M}]+"#) else { return nil }
        let targetRanges = tokenRegex.matches(in: target, range: NSRange(target.startIndex..., in: target))
            .compactMap { Range($0.range, in: target) }
        // "github.com" must not match plain "github com": only spoken pauses may separate target words.
        guard !targetRanges.isEmpty, zip(targetRanges, targetRanges.dropFirst()).allSatisfy({
            isPauseGap(target[$0.upperBound..<$1.lowerBound])
        }) else { return nil }
        let targetTokens = targetRanges.map { fold(String(target[$0])) }
        let textMatches = tokenRegex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { match -> (range: Range<String.Index>, folded: String)? in
                guard let range = Range(match.range, in: text) else { return nil }
                return (range, fold(String(text[range])))
            }
        guard textMatches.count >= targetTokens.count else { return nil }
        let spanCount = targetTokens.count
        for start in stride(from: textMatches.count - spanCount, through: 0, by: -1) {
            var matched = true
            for offset in 0..<spanCount {
                if textMatches[start + offset].folded != targetTokens[offset] {
                    matched = false
                    break
                }
                if offset > 0 {
                    let prevEnd = textMatches[start + offset - 1].range.upperBound
                    let gap = text[prevEnd..<textMatches[start + offset].range.lowerBound]
                    if !isPauseGap(gap) {
                        matched = false
                        break
                    }
                }
            }
            if matched {
                let lower = textMatches[start].range.lowerBound
                let upper = textMatches[start + spanCount - 1].range.upperBound
                return NSRange(lower..<upper, in: text)
            }
        }
        return nil
    }

    private static func isPauseGap(_ gap: Substring) -> Bool {
        var rest = gap
        if rest.first == "." || rest.first == "," { rest = rest.dropFirst() }
        return !rest.isEmpty && rest.allSatisfy { $0 == " " || $0 == "\t" }
    }

    private static func fold(_ value: String) -> String {
        value.precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// "Friday" corrected to "next Monday" capitalizes "Next Monday", while preserving
    /// explicit brand/dotted casing on the first token ("macOS", "iOS", "github.com").
    private static func matchingCase(of text: String, at range: NSRange, for replacement: String) -> String {
        let firstToken = replacement.prefix(while: { !$0.isWhitespace })
        guard let swiftRange = Range(range, in: text), let first = text[swiftRange].first, first.isUppercase,
              let head = replacement.first,
              !firstToken.dropFirst().contains(where: \.isUppercase),
              firstToken.range(of: #"\p{L}\.\p{L}"#, options: .regularExpression) == nil else { return replacement }
        return head.uppercased() + replacement.dropFirst()
    }

    /// Deleting a word also takes one neighboring space, so no double space is left.
    private static func includingOneSpace(_ range: NSRange, in text: String) -> NSRange {
        let utf16 = Array(text.utf16)
        let end = range.location + range.length
        if end < utf16.count, utf16[end] == 0x20 { return NSRange(location: range.location, length: range.length + 1) }
        if range.location > 0, utf16[range.location - 1] == 0x20 {
            return NSRange(location: range.location - 1, length: range.length + 1)
        }
        return range
    }
}
