import Foundation

/// Bounded token-level diff between what the speech engine heard and what was delivered,
/// with single-step replacement candidates filtered by the app's learning rules.
public struct DictationTextDiff: Equatable, Sendable {
    public enum RunKind: Equatable, Sendable {
        case unchanged
        case added
        case removed
        case replaced
    }

    public struct Run: Equatable, Sendable {
        public let text: String
        public let kind: RunKind

        public init(text: String, kind: RunKind) {
            self.text = text
            self.kind = kind
        }
    }

    public struct TeachCandidate: Equatable, Sendable, Hashable {
        public let heard: String
        public let delivered: String

        public init(heard: String, delivered: String) {
            self.heard = heard
            self.delivered = delivered
        }
    }

    public static let maximumUTF8Bytes = 24_000
    public static let maximumTokens = 2_048
    public static let maximumTeachCandidates = 6
    public static let maximumTeachWords = DictationTextRules.learnableHeardWords
    public static let maximumTeachHeardLength = 48
    public static let maximumTeachDeliveredLength = 60

    public let originalRuns: [Run]
    public let deliveredRuns: [Run]
    public let teachCandidates: [TeachCandidate]
    public let isTruncatedFallback: Bool

    public init(
        originalRuns: [Run],
        deliveredRuns: [Run],
        teachCandidates: [TeachCandidate],
        isTruncatedFallback: Bool
    ) {
        self.originalRuns = originalRuns
        self.deliveredRuns = deliveredRuns
        self.teachCandidates = teachCandidates
        self.isTruncatedFallback = isTruncatedFallback
    }

    /// True when the heard text is non-empty and differs from delivered text beyond outer whitespace.
    public static func hasMeaningfulDifference(original: String, delivered: String) -> Bool {
        let trimmedOriginal = original.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedOriginal.isEmpty else { return false }
        return trimmedOriginal != delivered.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func compute(original: String, delivered: String) -> DictationTextDiff {
        guard original.utf8.count <= maximumUTF8Bytes,
              delivered.utf8.count <= maximumUTF8Bytes,
              let origDoc = DiffEngine.tokenize(original, limit: maximumTokens),
              let delivDoc = DiffEngine.tokenize(delivered, limit: maximumTokens) else {
            return fallback(original: original, delivered: delivered)
        }
        return DiffEngine.align(original: origDoc, delivered: delivDoc)
    }

    private static func fallback(original: String, delivered: String) -> DictationTextDiff {
        DictationTextDiff(
            originalRuns: original.isEmpty ? [] : [Run(text: original, kind: .unchanged)],
            deliveredRuns: delivered.isEmpty ? [] : [Run(text: delivered, kind: .unchanged)],
            teachCandidates: [],
            isTruncatedFallback: true)
    }
}

private enum DiffEngine {
    enum TokenCategory {
        case whitespace
        case word
        case punctuation
    }

    struct Token {
        let text: String
        let category: TokenCategory
    }

    struct ContentToken {
        let text: String
        let category: TokenCategory
        let fullIndex: Int
        let matchKey: String
    }

    struct Document {
        let tokens: [Token]
        let content: [ContentToken]
    }

    struct Anchor {
        let original: Int
        let delivered: Int
    }

    static let openingPunctuation: Set<String> = ["¿", "¡", "\"", "'", "(", "«", "\u{201C}", "\u{2018}"]
    static let sentenceEnders: Set<String> = [".", "!", "?"]

    static func tokenize(_ text: String, limit: Int) -> Document? {
        var tokens: [Token] = []
        var content: [ContentToken] = []
        var index = text.startIndex
        while index < text.endIndex {
            guard tokens.count < limit else { return nil }
            let start = index
            let first = text[index]
            let category: TokenCategory
            if first.isWhitespace {
                category = .whitespace
                while index < text.endIndex, text[index].isWhitespace {
                    index = text.index(after: index)
                }
            } else if isWordCharacter(first) {
                category = .word
                while index < text.endIndex, isWordCharacter(text[index]) {
                    index = text.index(after: index)
                }
            } else {
                category = .punctuation
                index = text.index(after: index)
            }
            let slice = String(text[start..<index])
            let fullIndex = tokens.count
            tokens.append(Token(text: slice, category: category))
            if category != .whitespace {
                content.append(ContentToken(
                    text: slice, category: category, fullIndex: fullIndex, matchKey: slice.lowercased()))
            }
        }
        return Document(tokens: tokens, content: content)
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_"
    }

    static func align(original: Document, delivered: Document) -> DictationTextDiff {
        let anchors = matchedAnchors(original: original.content, delivered: delivered.content)
        var state = AlignmentState(original: original, delivered: delivered, anchors: anchors)
        state.walk(anchors: anchors)
        return DictationTextDiff(
            originalRuns: projectRuns(document: original, contentKinds: state.origKinds),
            deliveredRuns: projectRuns(document: delivered, contentKinds: state.delivKinds),
            teachCandidates: state.candidates,
            isTruncatedFallback: false)
    }

    private static func matchedAnchors(original: [ContentToken], delivered: [ContentToken]) -> [Anchor] {
        let minCount = min(original.count, delivered.count)
        var prefix = 0
        while prefix < minCount, original[prefix].matchKey == delivered[prefix].matchKey {
            prefix += 1
        }
        var suffix = 0
        while suffix < minCount - prefix,
              original[original.count - 1 - suffix].matchKey == delivered[delivered.count - 1 - suffix].matchKey {
            suffix += 1
        }

        var anchors: [Anchor] = []
        anchors.reserveCapacity(minCount)
        for index in 0..<prefix {
            anchors.append(Anchor(original: index, delivered: index))
        }

        let origMidEnd = original.count - suffix
        let delivMidEnd = delivered.count - suffix
        if prefix < origMidEnd, prefix < delivMidEnd {
            let middle = middleAnchors(
                original: original[prefix..<origMidEnd],
                delivered: delivered[prefix..<delivMidEnd],
                baseOffset: prefix)
            anchors.append(contentsOf: middle)
        }

        for offset in 0..<suffix {
            anchors.append(Anchor(
                original: original.count - suffix + offset,
                delivered: delivered.count - suffix + offset))
        }
        return anchors
    }

    private static func middleAnchors(
        original: ArraySlice<ContentToken>,
        delivered: ArraySlice<ContentToken>,
        baseOffset: Int
    ) -> [Anchor] {
        var table: [String: Int] = [:]
        var nextID = 0
        func intern(_ key: String) -> Int {
            if let existing = table[key] { return existing }
            let assigned = nextID
            nextID += 1
            table[key] = assigned
            return assigned
        }
        let origIDs = original.map { intern($0.matchKey) }
        let delivIDs = delivered.map { intern($0.matchKey) }
        let diff = delivIDs.difference(from: origIDs)

        var removedOffsets = Set<Int>()
        for change in diff.removals {
            if case let .remove(offset, _, _) = change { removedOffsets.insert(offset) }
        }
        var insertedOffsets = Set<Int>()
        for change in diff.insertions {
            if case let .insert(offset, _, _) = change { insertedOffsets.insert(offset) }
        }

        let survivingOrig = (0..<origIDs.count).filter { !removedOffsets.contains($0) }
        let survivingDeliv = (0..<delivIDs.count).filter { !insertedOffsets.contains($0) }
        return zip(survivingOrig, survivingDeliv).map {
            Anchor(original: baseOffset + $0, delivered: baseOffset + $1)
        }
    }

    private static func projectRuns(
        document: Document,
        contentKinds: [DictationTextDiff.RunKind]
    ) -> [DictationTextDiff.Run] {
        guard !document.tokens.isEmpty else { return [] }
        var fullKinds = Array(repeating: DictationTextDiff.RunKind.unchanged, count: document.tokens.count)
        for (contentIndex, token) in document.content.enumerated() {
            fullKinds[token.fullIndex] = contentKinds[contentIndex]
        }
        for index in document.tokens.indices where document.tokens[index].category == .whitespace {
            guard !document.tokens[index].text.contains(where: \.isNewline),
                  index > 0, index + 1 < document.tokens.count else { continue }
            let left = fullKinds[index - 1]
            if left != .unchanged, left == fullKinds[index + 1] {
                fullKinds[index] = left
            }
        }
        return coalesce(tokens: document.tokens, kinds: fullKinds)
    }

    private static func coalesce(
        tokens: [Token],
        kinds: [DictationTextDiff.RunKind]
    ) -> [DictationTextDiff.Run] {
        var runs: [DictationTextDiff.Run] = []
        var currentKind = kinds[0]
        var buffer = tokens[0].text
        for index in 1..<tokens.count {
            if kinds[index] == currentKind {
                buffer += tokens[index].text
            } else {
                runs.append(DictationTextDiff.Run(text: buffer, kind: currentKind))
                currentKind = kinds[index]
                buffer = tokens[index].text
            }
        }
        runs.append(DictationTextDiff.Run(text: buffer, kind: currentKind))
        return runs
    }
}

private struct AlignmentState {
    let original: DiffEngine.Document
    let delivered: DiffEngine.Document
    let origToDelivAnchor: [Int?]
    let delivToOrigAnchor: [Int?]
    var origKinds: [DictationTextDiff.RunKind]
    var delivKinds: [DictationTextDiff.RunKind]
    var tentativeSentenceCase: [DiffEngine.Anchor] = []
    var hasNonSentenceCaseChange = false
    var candidates: [DictationTextDiff.TeachCandidate] = []
    var seenHeardKeys: Set<String> = []

    init(original: DiffEngine.Document, delivered: DiffEngine.Document, anchors: [DiffEngine.Anchor]) {
        self.original = original
        self.delivered = delivered
        var origMap = [Int?](repeating: nil, count: original.content.count)
        var delivMap = [Int?](repeating: nil, count: delivered.content.count)
        for anchor in anchors {
            origMap[anchor.original] = anchor.delivered
            delivMap[anchor.delivered] = anchor.original
        }
        origToDelivAnchor = origMap
        delivToOrigAnchor = delivMap
        origKinds = Array(repeating: .unchanged, count: original.content.count)
        delivKinds = Array(repeating: .unchanged, count: delivered.content.count)
    }

    mutating func walk(anchors: [DiffEngine.Anchor]) {
        var prevOrig = 0
        var prevDeliv = 0
        for anchor in anchors {
            processGap(origRange: prevOrig..<anchor.original, delivRange: prevDeliv..<anchor.delivered)
            processAnchor(anchor)
            prevOrig = anchor.original + 1
            prevDeliv = anchor.delivered + 1
        }
        processGap(
            origRange: prevOrig..<original.content.count,
            delivRange: prevDeliv..<delivered.content.count)

        if !hasNonSentenceCaseChange {
            for anchor in tentativeSentenceCase {
                origKinds[anchor.original] = .replaced
                delivKinds[anchor.delivered] = .added
            }
        }
    }

    private mutating func processGap(origRange: Range<Int>, delivRange: Range<Int>) {
        if origRange.isEmpty, delivRange.isEmpty { return }
        hasNonSentenceCaseChange = true
        if delivRange.isEmpty {
            for index in origRange { origKinds[index] = .removed }
            return
        }
        if origRange.isEmpty {
            for index in delivRange { delivKinds[index] = .added }
            return
        }

        let remainingOrig = peelFillers(in: origRange)
        for index in remainingOrig { origKinds[index] = .replaced }
        for index in delivRange { delivKinds[index] = .added }
        if !remainingOrig.isEmpty {
            recordCandidate(origSpan: remainingOrig, delivSpan: delivRange)
        }
    }

    private mutating func peelFillers(in range: Range<Int>) -> Range<Int> {
        var lower = range.lowerBound
        var upper = range.upperBound
        while lower < upper, isFillerToken(original.content[lower]) {
            origKinds[lower] = .removed
            lower += 1
            if lower < upper, isFillerSeparator(original.content[lower]) {
                origKinds[lower] = .removed
                lower += 1
            }
        }
        while lower < upper, isFillerToken(original.content[upper - 1]) {
            origKinds[upper - 1] = .removed
            upper -= 1
            if lower < upper, isFillerSeparator(original.content[upper - 1]) {
                origKinds[upper - 1] = .removed
                upper -= 1
            }
        }
        return lower..<upper
    }

    private func isFillerToken(_ token: DiffEngine.ContentToken) -> Bool {
        guard token.category == .word else { return false }
        let isAllCaps = token.text == token.text.uppercased() && token.text != token.text.lowercased()
        return !isAllCaps && DictationTextRules.fillers.contains(token.matchKey)
    }

    private func isFillerSeparator(_ token: DiffEngine.ContentToken) -> Bool {
        token.category == .punctuation && (token.text == "," || token.text == ";")
    }

    private mutating func processAnchor(_ anchor: DiffEngine.Anchor) {
        let origText = original.content[anchor.original].text
        let delivText = delivered.content[anchor.delivered].text
        guard origText != delivText else { return }
        if origText.dropFirst() == delivText.dropFirst(), isSentenceStart(at: anchor.delivered) {
            tentativeSentenceCase.append(anchor)
            return
        }
        hasNonSentenceCaseChange = true
        origKinds[anchor.original] = .replaced
        delivKinds[anchor.delivered] = .added
        recordCandidate(
            origSpan: anchor.original..<(anchor.original + 1),
            delivSpan: anchor.delivered..<(anchor.delivered + 1))
    }

    private func isSentenceStart(at delivIndex: Int) -> Bool {
        var cursor = delivIndex
        while cursor > 0 {
            let prevFull = delivered.content[cursor - 1].fullIndex
            let currentFull = delivered.content[cursor].fullIndex
            if hasNewline(in: delivered.tokens, between: prevFull, and: currentFull) {
                return true
            }
            let prev = delivered.content[cursor - 1]
            if prev.category == .punctuation, DiffEngine.openingPunctuation.contains(prev.text) {
                cursor -= 1
                continue
            }
            return prev.category == .punctuation && DiffEngine.sentenceEnders.contains(prev.text)
        }
        return true
    }

    private func hasNewline(in tokens: [DiffEngine.Token], between left: Int, and right: Int) -> Bool {
        guard left + 1 < right else { return false }
        return tokens[(left + 1)..<right].contains { $0.text.contains(where: \.isNewline) }
    }

    private mutating func recordCandidate(origSpan: Range<Int>, delivSpan: Range<Int>) {
        guard candidates.count < DictationTextDiff.maximumTeachCandidates else { return }
        let origOuter = expandedSpan(origSpan, in: original, kinds: origKinds)
        let delivOuter = expandedSpan(delivSpan, in: delivered, kinds: delivKinds)
        guard absorbedMatchesSymmetrically(
            origInner: origSpan, origOuter: origOuter,
            delivInner: delivSpan, delivOuter: delivOuter) else { return }

        let rawHeard = joinedText(for: origOuter, in: original)
        let rawDelivered = joinedText(for: delivOuter, in: delivered)
        guard !rawHeard.contains(where: \.isNewline), !rawDelivered.contains(where: \.isNewline) else { return }

        let heard = DictationEditLearner.outerTrimmed(rawHeard)
        let replacement = DictationEditLearner.outerTrimmed(rawDelivered)
        guard isLearnableCandidate(heard: heard, replacement: replacement) else { return }
        guard seenHeardKeys.insert(heard.lowercased()).inserted else { return }
        candidates.append(DictationTextDiff.TeachCandidate(heard: heard, delivered: replacement))
    }

    private func isLearnableCandidate(heard: String, replacement: String) -> Bool {
        guard !heard.isEmpty, !replacement.isEmpty, heard != replacement,
              heard.count <= DictationTextDiff.maximumTeachHeardLength,
              replacement.count <= DictationTextDiff.maximumTeachDeliveredLength,
              !DictationEditLearner.isPurelyNumeric(heard),
              !DictationEditLearner.isPurelyNumeric(replacement) else { return false }
        let heardWords = heard.split(whereSeparator: \.isWhitespace)
        let deliveredWords = replacement.split(whereSeparator: \.isWhitespace)
        guard heardWords.count <= DictationTextDiff.maximumTeachWords,
              deliveredWords.count <= DictationTextDiff.maximumTeachWords else { return false }
        if heardWords.count == 1 {
            let folded = heard.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            if DictationEditLearner.trivialFunctionWords.contains(folded) { return false }
        }
        return DictationTextRules.learning(heard, as: replacement, into: []) != nil
    }

    private func expandedSpan(
        _ span: Range<Int>,
        in doc: DiffEngine.Document,
        kinds: [DictationTextDiff.RunKind]
    ) -> Range<Int> {
        var lower = span.lowerBound
        while lower > 0,
              kinds[lower - 1] != .removed,
              doc.content[lower - 1].fullIndex + 1 == doc.content[lower].fullIndex {
            lower -= 1
        }
        var upper = span.upperBound
        while upper < doc.content.count,
              kinds[upper] != .removed,
              doc.content[upper - 1].fullIndex + 1 == doc.content[upper].fullIndex {
            upper += 1
        }
        return lower..<upper
    }

    private func absorbedMatchesSymmetrically(
        origInner: Range<Int>,
        origOuter: Range<Int>,
        delivInner: Range<Int>,
        delivOuter: Range<Int>
    ) -> Bool {
        let leftMatches = pairsMatch(
            orig: origOuter.lowerBound..<origInner.lowerBound,
            deliv: delivOuter.lowerBound..<delivInner.lowerBound)
        let rightMatches = pairsMatch(
            orig: origInner.upperBound..<origOuter.upperBound,
            deliv: delivInner.upperBound..<delivOuter.upperBound)
        return leftMatches && rightMatches
    }

    private func pairsMatch(orig: Range<Int>, deliv: Range<Int>) -> Bool {
        guard orig.count == deliv.count else { return false }
        return zip(orig, deliv).allSatisfy { origIndex, delivIndex in
            origToDelivAnchor[origIndex] == delivIndex && delivToOrigAnchor[delivIndex] == origIndex
        }
    }

    private func joinedText(for contentRange: Range<Int>, in doc: DiffEngine.Document) -> String {
        let fullStart = doc.content[contentRange.lowerBound].fullIndex
        let fullEnd = doc.content[contentRange.upperBound - 1].fullIndex + 1
        return doc.tokens[fullStart..<fullEnd].map(\.text).joined()
    }
}
