import Foundation

/// What changed between the heard and the delivered text, and the corrections worth teaching.
public struct DictationTextDiff: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case unchanged, added, removed, replaced
    }

    public struct Run: Equatable, Sendable {
        public let text: String
        public let kind: Kind

        public init(text: String, kind: Kind) {
            self.text = text
            self.kind = kind
        }
    }

    public static let maximumUTF8Bytes = 24_000
    public static let maximumTokens = 2_048
    public static let maximumReplacements = 6

    public let originalRuns: [Run]
    public let deliveredRuns: [Run]
    public let replacements: [DictationReplacement]

    /// Texts over the limits come back whole and unchanged. Near them this takes milliseconds: keep it off the
    /// main thread.
    public init(original: String, delivered: String) {
        guard let heard = DiffText(original), let typed = DiffText(delivered) else {
            originalRuns = original.isEmpty ? [] : [Run(text: original, kind: .unchanged)]
            deliveredRuns = delivered.isEmpty ? [] : [Run(text: delivered, kind: .unchanged)]
            replacements = []
            return
        }
        var alignment = DiffAlignment(heard: heard, typed: typed)
        alignment.walk()
        originalRuns = alignment.heard.runs
        deliveredRuns = alignment.typed.runs
        replacements = alignment.replacements
    }

    /// False when there is no original, or only the whitespace around it differs.
    public static func hasMeaningfulDifference(original: String, delivered: String) -> Bool {
        let trimmed = original.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed != delivered.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private struct DiffText {
    struct Token {
        let text: String
        let isSpace: Bool
        var kind = DictationTextDiff.Kind.unchanged

        var key: String { text.lowercased() }
        var breaksLine: Bool { isSpace && text.contains(where: \.isNewline) }
        var isFiller: Bool {
            // "ER" in capitals is the emergency room.
            DictationTextRules.fillers.contains(key) && text != text.uppercased()
        }
    }

    private static let sentenceOpeners: Set<String> = ["¿", "¡", "\"", "'", "(", "«", "“", "‘"]
    private static let sentenceEnders: Set<String> = [".", "!", "?"]

    private(set) var tokens: [Token] = []
    /// Where each word or mark sits in `tokens`. Spans below count these, never the spaces.
    private(set) var content: [Int] = []

    init?(_ text: String) {
        guard text.utf8.count <= DictationTextDiff.maximumUTF8Bytes else { return nil }
        let isWord = { (character: Character) in character.isLetter || character.isNumber || character == "_" }
        var rest = Substring(text)
        while let first = rest.first {
            guard tokens.count < DictationTextDiff.maximumTokens else { return nil }
            let piece = first.isWhitespace ? rest.prefix(while: \.isWhitespace)
                : isWord(first) ? rest.prefix(while: isWord) : rest.prefix(1)
            if !first.isWhitespace { content.append(tokens.count) }
            tokens.append(Token(text: String(piece), isSpace: first.isWhitespace))
            rest = rest[piece.endIndex...]
        }
    }

    subscript(position: Int) -> Token { tokens[content[position]] }

    mutating func mark(_ span: Range<Int>, _ kind: DictationTextDiff.Kind) {
        for position in span { tokens[content[position]].kind = kind }
    }

    /// Marks hesitations and the comma beside them as removed, and returns the words left between them.
    mutating func removeFillers(in span: Range<Int>) -> Range<Int> {
        for position in span where self[position].isFiller {
            mark(position..<position + 1, .removed)
            let comma = [position + 1, position - 1].first { span.contains($0) && [",", ";"].contains(self[$0].text) }
            if let comma { mark(comma..<comma + 1, .removed) }
        }
        guard let first = span.first(where: { self[$0].kind != .removed }),
              let last = span.last(where: { self[$0].kind != .removed }) else {
            return span.lowerBound..<span.lowerBound
        }
        return first..<last + 1
    }

    func startsSentence(_ position: Int) -> Bool {
        let previous = tokens[..<content[position]].last { token in
            token.breaksLine || !token.isSpace && !Self.sentenceOpeners.contains(token.text)
        }
        guard let previous else { return true }
        return previous.breaksLine || Self.sentenceEnders.contains(previous.text)
    }

    /// The span grown to whole written words, so `con` in `google.con` is never taught alone.
    func written(_ span: Range<Int>) -> (before: String, span: String, after: String) {
        let joins = { (token: Token) in !token.isSpace && token.kind != .removed }
        let first = content[span.lowerBound], last = content[span.upperBound - 1]
        let before = tokens[..<first].reversed().prefix(while: joins).reversed()
        let after = tokens[(last + 1)...].prefix(while: joins)
        return (before.map(\.text).joined(), tokens[first...last].map(\.text).joined(), after.map(\.text).joined())
    }

    /// A space between two alike changes joins them; a line break never does.
    var runs: [DictationTextDiff.Run] {
        var runs: [DictationTextDiff.Run] = []
        for (index, token) in tokens.enumerated() {
            var kind = token.kind
            if token.isSpace, !token.breaksLine, index > 0, index + 1 < tokens.count,
               tokens[index - 1].kind == tokens[index + 1].kind {
                kind = tokens[index - 1].kind
            }
            if let last = runs.last, last.kind == kind {
                runs[runs.count - 1] = .init(text: last.text + token.text, kind: kind)
            } else {
                runs.append(.init(text: token.text, kind: kind))
            }
        }
        return runs
    }
}

private struct DiffAlignment {
    var heard: DiffText
    var typed: DiffText
    var replacements: [DictationReplacement] = []

    mutating func walk() {
        var removed = IndexSet(), inserted = IndexSet()
        let heardKeys = heard.content.map { heard.tokens[$0].key }
        for change in typed.content.map({ typed.tokens[$0].key }).difference(from: heardKeys) {
            switch change {
            case let .remove(offset, _, _): removed.insert(offset)
            case let .insert(offset, _, _): inserted.insert(offset)
            }
        }

        var sentenceCase: [(heard: Int, typed: Int)] = []
        var hasChange = false
        var left = 0, right = 0
        while left < heard.content.count || right < typed.content.count {
            let heardStart = left, typedStart = right
            while removed.contains(left) { left += 1 }
            while inserted.contains(right) { right += 1 }
            if left > heardStart || right > typedStart {
                hasChange = true
                change(heardStart..<left, to: typedStart..<right)
                continue
            }
            let old = heard[left].text, new = typed[right].text
            if old != new {
                if old.dropFirst() == new.dropFirst(), typed.startsSentence(right) {
                    sentenceCase.append((left, right))
                } else {
                    hasChange = true
                    change(left..<left + 1, to: right..<right + 1)
                }
            }
            left += 1
            right += 1
        }
        // A capital at the start of a sentence is noise, unless nothing else changed.
        guard !hasChange else { return }
        for pair in sentenceCase {
            heard.mark(pair.heard..<pair.heard + 1, .replaced)
            typed.mark(pair.typed..<pair.typed + 1, .added)
        }
    }

    private mutating func change(_ old: Range<Int>, to new: Range<Int>) {
        typed.mark(new, .added)
        guard !new.isEmpty else { return heard.mark(old, .removed) }
        let words = heard.removeFillers(in: old)
        guard !words.isEmpty else { return }
        for position in words where heard[position].kind != .removed { heard.mark(position..<position + 1, .replaced) }
        teach(words, as: new)
    }

    private mutating func teach(_ old: Range<Int>, as new: Range<Int>) {
        guard replacements.count < DictationTextDiff.maximumReplacements else { return }
        let from = heard.written(old), to = typed.written(new)
        let isSame = { (one: String, other: String) in
            DictationEditLearner.outerTrimmed(one).lowercased() == DictationEditLearner.outerTrimmed(other).lowercased()
        }
        // Text joined on one side only means words were spoken as marks ("punto com"), not misheard.
        guard isSame(from.before, to.before), isSame(from.after, to.after),
              let rule = DictationEditLearner.rule(
                heard: from.before + from.span + from.after, replacement: to.before + to.span + to.after),
              rule.replacement.split(whereSeparator: \.isWhitespace).count <= DictationTextRules.learnableHeardWords,
              !replacements.contains(where: { $0.trigger.lowercased() == rule.trigger.lowercased() })
        else { return }
        replacements.append(rule)
    }
}
