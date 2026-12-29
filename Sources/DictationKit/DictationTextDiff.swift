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

    public let originalRuns: [Run]
    public let deliveredRuns: [Run]
    /// Misheard names and terms, in order. One saved acts on every later dictation, so a doubtful one is left out.
    public let replacements: [DictationReplacement]

    /// Texts over the limits come back whole and unchanged. The cost grows with the size times the number of
    /// changes, up to tenths of a second at the limits: keep it off the main thread.
    public init(original: String, delivered: String, lexicon: DictationLexicon = .system) {
        guard let heard = DiffText(original), let typed = DiffText(delivered) else {
            originalRuns = original.isEmpty ? [] : [Run(text: original, kind: .unchanged)]
            deliveredRuns = delivered.isEmpty ? [] : [Run(text: delivered, kind: .unchanged)]
            replacements = []
            return
        }
        var alignment = DiffAlignment(heard: heard, typed: typed, lexicon: lexicon)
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

    struct Written {
        let before: String
        let span: String
        let after: String
        let start: Int

        var text: String { before + span + after }
    }

    private static let openers: Set<String> = ["¿", "¡", "\"", "(", "«", "“", "‘"]
    private static let sentenceEnders: Set<String> = [".", "!", "?", "…", ":"]
    /// Longer than any term worth teaching, marks included.
    private static let maximumWrittenTokens = 32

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

    func hasLetters(_ span: Range<Int>) -> Bool {
        span.contains { self[$0].text.contains(where: \.isLetter) }
    }

    /// Where a capital comes from the position: a sentence, a line, a list item or a quotation starts here.
    func startsSentence(_ position: Int) -> Bool {
        let index = content[position]
        if index > 0, Self.openers.contains(tokens[index - 1].text) { return true }
        let previous = tokens[..<index].last { token in
            token.breaksLine || Self.sentenceEnders.contains(token.text) || token.text.contains(where: \.isLetter)
        }
        return previous.map { !$0.text.contains(where: \.isLetter) } ?? true
    }

    /// The span grown to whole written words, so `con` in `google.con` is never taught alone; nil past the limit.
    /// Removed hesitations are left out, as they are from every dictation before its rules run.
    func written(_ span: Range<Int>) -> Written? {
        let joins = { (token: Token) in !token.isSpace && token.kind != .removed }
        let first = content[span.lowerBound], last = content[span.upperBound - 1]
        var lower = first, upper = last + 1
        while lower > 0, joins(tokens[lower - 1]) {
            lower -= 1
            guard upper - lower <= Self.maximumWrittenTokens else { return nil }
        }
        while upper < tokens.count, joins(tokens[upper]) {
            upper += 1
            guard upper - lower <= Self.maximumWrittenTokens else { return nil }
        }
        let text = { (tokens: ArraySlice<Token>) in tokens.filter { $0.kind != .removed }.map(\.text).joined() }
        return Written(
            before: text(tokens[lower..<first]), span: text(tokens[first...last]),
            after: text(tokens[(last + 1)..<upper]), start: span.lowerBound - (first - lower))
    }

    /// A space between two alike changes joins them; a line break never does.
    var runs: [DictationTextDiff.Run] {
        guard let first = tokens.first else { return [] }
        var runs: [DictationTextDiff.Run] = []
        var text = "", current = first.kind
        for (index, token) in tokens.enumerated() {
            var kind = token.kind
            if token.isSpace, !token.breaksLine, index > 0, index + 1 < tokens.count,
               tokens[index - 1].kind == tokens[index + 1].kind {
                kind = tokens[index - 1].kind
            }
            if kind != current {
                runs.append(.init(text: text, kind: current))
                (text, current) = ("", kind)
            }
            text += token.text
        }
        return runs + [.init(text: text, kind: current)]
    }
}

private struct DiffAlignment {
    var heard: DiffText
    var typed: DiffText
    private let lexicon: DictationLexicon
    private(set) var replacements: [DictationReplacement] = []
    private var triggers: Set<String> = []

    init(heard: DiffText, typed: DiffText, lexicon: DictationLexicon) {
        self.heard = heard
        self.typed = typed
        self.lexicon = lexicon
    }

    /// The positions missing from the other text. Numbers stand in for words, since they compare much faster.
    private func differences() -> (removed: IndexSet, inserted: IndexSet) {
        var ids: [String: Int] = [:]
        let numbers = [heard, typed].map { text in
            text.content.map { index in
                let key = text.tokens[index].key, id = ids[key] ?? ids.count
                ids[key] = id
                return id
            }
        }
        var removed = IndexSet(), inserted = IndexSet()
        for change in numbers[1].difference(from: numbers[0]) {
            switch change {
            case let .remove(offset, _, _): removed.insert(offset)
            case let .insert(offset, _, _): inserted.insert(offset)
            }
        }
        return (removed, inserted)
    }

    mutating func walk() {
        let (removed, inserted) = differences()
        var sentenceCase: [(heard: Int, typed: Int)] = []
        var hasChange = false
        var kept = 0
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
                if old.dropFirst() == new.dropFirst(), heard.startsSentence(left) || typed.startsSentence(right) {
                    sentenceCase.append((left, right))
                } else {
                    hasChange = true
                    change(left..<left + 1, to: right..<right + 1)
                }
            }
            if typed.hasLetters(right..<right + 1) { kept += 1 }
            left += 1
            right += 1
        }
        // A text mostly in other words was translated or rewritten, not misheard.
        let words = typed.content.indices.count { typed.hasLetters($0..<$0 + 1) }
        if kept * 2 < words { replacements = [] }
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
        guard let from = heard.written(old), let to = typed.written(new) else { return }
        let isSame = { (one: String, other: String) in
            DictationEditLearner.outerTrimmed(one).lowercased() == DictationEditLearner.outerTrimmed(other).lowercased()
        }
        // Text joined on one side only means words were spoken as marks ("punto com"), not misheard.
        guard isSame(from.before, to.before), isSame(from.after, to.after),
              let rule = DictationEditLearner.rule(heard: from.text, replacement: to.text)
        else { return }
        // A capital owed to the position says nothing about the word.
        let term = rule.replacement
        let spelling = typed.startsSentence(to.start) ? term.prefix(1).lowercased() + term.dropFirst() : term
        let trigger = rule.trigger.lowercased()
        guard !triggers.contains(trigger),
              DictationVocabularyNormalizer.isMisheardTerm(trigger: trigger, term: spelling, lexicon: lexicon)
        else { return }
        triggers.insert(trigger)
        replacements.append(rule)
    }
}
