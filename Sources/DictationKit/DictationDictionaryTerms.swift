import Foundation

/// One spelling the user wants and every heard form that becomes it. Aliases are rules
/// that share a replacement, so storage, import and export stay plain trigger pairs.
public struct DictationTerm: Equatable, Sendable {
    public let replacement: String
    public let heard: [String]

    public init(replacement: String, heard: [String]) {
        self.replacement = replacement
        self.heard = heard
    }
}

public extension DictationTextRules {
    static let learnableHeardWords = 4
    static let learnableReplacementLength = 80

    /// Rules grouped by their exact replacement, in the order each term first appears.
    static func terms(_ replacements: [DictationReplacement]) -> [DictationTerm] {
        var order: [String] = []
        var heard: [String: [String]] = [:]
        for rule in canonical(replacements) {
            if heard[rule.replacement] == nil { order.append(rule.replacement) }
            heard[rule.replacement, default: []].append(rule.trigger)
        }
        return order.map { DictationTerm(replacement: $0, heard: heard[$0] ?? []) }
    }

    /// The rules with `heard` written as `replacement`, replacing any rule for that heard
    /// form; nil when it is already known or too long, empty or multi-line to be a term.
    static func learning(
        _ heard: String, as replacement: String, into rules: [DictationReplacement]
    ) -> [DictationReplacement]? {
        let trigger = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        let spelling = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = trigger.split(whereSeparator: \.isWhitespace)
        guard trigger.unicodeScalars.filter(CharacterSet.letters.contains).count >= 2,
              words.count <= learnableHeardWords,
              !spelling.isEmpty, spelling.count <= learnableReplacementLength,
              !trigger.contains(where: \.isNewline), !spelling.contains(where: \.isNewline),
              trigger != spelling else { return nil }
        let current = canonical(rules)
        let isSameTrigger = { (rule: DictationReplacement) in
            rule.trigger.compare(trigger, options: .caseInsensitive) == .orderedSame
        }
        guard !current.contains(where: { isSameTrigger($0) && $0.replacement == spelling }) else { return nil }
        return current.filter { !isSameTrigger($0) } + [DictationReplacement(trigger: trigger, replacement: spelling)]
    }

    /// Common short function words that must never be split off from a pasted pause-comma
    /// phrase like "no, JS" into a standalone replacement trigger.
    private static let unsafeCommaSplitWords: Set<String> = [
        "no", "a", "an", "to", "in", "on", "of", "at", "by", "is", "it", "or", "if", "so", "my",
        "el", "la", "de", "en", "un", "es", "si", "y", "o", "lo", "le", "se", "te", "mi", "tu", "al"
    ]

    /// Splits a batch "Heard" input (semicolon, newline, or comma-separated) into clean
    /// non-empty triggers while keeping a pasted pause-comma phrase like "no, JS" intact.
    static func parseHeardTriggers(_ raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if trimmed.contains(";") || trimmed.contains(where: \.isNewline) {
            return trimmed.split(whereSeparator: { $0 == ";" || $0.isNewline })
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        let commaParts = trimmed.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard commaParts.count > 1 else { return commaParts }
        if commaParts.count == 2,
           commaParts.contains(where: { part in
               let folded = part.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
               return part.count <= 2 && unsafeCommaSplitWords.contains(folded)
           }) {
            return [trimmed]
        }
        return commaParts
    }

    /// Adds one or more comma-separated heard triggers pointing to `replacement`, updating any
    /// matching trigger in place so batch variants never stack dead duplicates.
    static func adding(
        heardInput: String, as replacement: String, into rules: [DictationReplacement]
    ) -> [DictationReplacement] {
        let triggers = parseHeardTriggers(heardInput)
        let trimmedReplacement = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !triggers.isEmpty, !trimmedReplacement.isEmpty else { return canonical(rules) }
        var updated = canonical(rules)
        for trigger in triggers {
            updated = updated.filter {
                $0.trigger.compare(trigger, options: [.caseInsensitive]) != .orderedSame
            } + [DictationReplacement(trigger: trigger, replacement: trimmedReplacement)]
        }
        return canonical(updated)
    }
}
