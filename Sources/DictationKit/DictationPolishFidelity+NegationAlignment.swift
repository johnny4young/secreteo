import Foundation

extension DictationPolishFidelity {
    private static let prepositionNegations: Set<String> = ["without", "sin"]
    private static let clauseConjunctions: Set<String> = [
        "and", "or", "but", "so", "yet", "because", "since", "although", "though", "while", "whereas",
        "when", "whenever", "if", "unless", "until", "before", "after", "that", "which", "who", "whom",
        "whose", "where", "whether",
        "y", "e", "o", "u", "pero", "sino", "mas", "porque", "aunque", "mientras", "cuando", "si",
        "que", "quien", "quienes", "donde", "como", "pues"
    ]
    private static let nonDeterminerFollowers: Set<String> = [
        "on", "in", "to", "for", "at", "from", "with", "as", "of", "by", "about", "into", "onto",
        "the", "a", "an", "it", "this", "that", "and", "or", "but", "if", "when", "while", "so",
        "today", "tomorrow", "yesterday", "tonight", "now", "then", "here", "there", "yet", "again",
        "either", "too", "please", "thanks", "anymore", "still", "always", "never", "often", "soon",
        "later", "early", "late", "instead", "anyway", "though", "however", "really", "actually",
        "just", "only", "very", "also", "even"
    ]
    private static let nonDeterminerPredecessors: Set<String> = [
        "say", "said", "saying", "vote", "voted", "voting", "reply", "replied", "answer", "answered",
        "respond", "responded", "click", "clicked", "press", "pressed", "tap", "tapped", "select",
        "selected", "choose", "chose", "pick", "picked", "put", "write", "wrote", "type", "typed",
        "enter", "entered", "mark", "marked", "check", "checked", "mean", "meant", "shout", "shouted",
        "yell", "yelled", "scream", "screamed", "whisper", "whispered"
    ]
    private static let polarityAuxiliaries: Set<String> = [
        "will", "would", "can", "could", "shall", "should", "do", "does", "did",
        "is", "are", "was", "were", "am", "has", "have", "had", "must", "may", "might", "need", "ought"
    ]
    private static let clauseBreakCharacters: Set<Character> = [
        ".", "!", "?", ";", ":", ",", "\u{2026}", "\u{2014}", "\u{2013}"
    ]
    private static let maxAlignmentAnchorHits = 16
    private static let maxLargeSpanAnchorHits = 3
    private static let maxIndexedScanSteps = 16

    private struct RawToken: Sendable {
        let text: String
        let breaksBefore: Bool
    }

    struct SpanMarker: Hashable, Sendable {
        let marker: String
        let isLeadingSlangNo: Bool
        let isDeterminerNo: Bool
        let isNoOne: Bool
    }

    struct NegationSpan: Sendable {
        let tokens: [String]
        let contentTokens: [String]
        let markers: [SpanMarker]
        let startsWithPreposition: Bool
        let contentSet: Set<String>
        let prefix4Set: Set<String>
        let overlapContentSet: Set<String>
        let overlapPrefix4Set: Set<String>
    }

    private struct FlatTokenIndex: Sendable {
        let tokens: [String]
        let spanBounds: [Range<Int>]
        let exact: [String: [Int]]
        let prefix4: [String: [Int]]
        let markers: [String: [Int]]
    }

    private struct AlignmentSearchContext: Sendable {
        let index: FlatTokenIndex
        let minPos: Int
        let used: [Bool]?
        let allowEdit: Bool
    }

    private struct SliceMatch: Sendable {
        let range: ClosedRange<Int>
        let contentHits: Int
        let contentWidth: Int
        let totalHits: Int
        let inOrderHits: Int
    }

    private struct WindowMatchState {
        let anchorOffset: Int
        let firstContent: Int
        let lastContent: Int
        let window: Range<Int>
        var localUsed: Set<Int>
        var minHit: Int
        var maxHit: Int
        var minContent: Int
        var maxContent: Int
        var totalHits = 1
        var contentHits: Int
        var inOrderHits = 1
        var lastForwardPos: Int
        var lastBackwardPos: Int
    }

    // MARK: - Clause segmentation

    static func extractSpans(from text: String) -> [NegationSpan] {
        let rawTokens = tokenizeForSpans(normalizeForMatching(text))
        var spans: [NegationSpan] = []
        var current: [String] = []
        for token in rawTokens {
            if token.breaksBefore && !current.isEmpty {
                spans.append(makeSpan(from: current))
                current = []
            }
            if clauseConjunctions.contains(token.text) {
                if !current.isEmpty {
                    spans.append(makeSpan(from: current))
                    current = []
                }
                continue
            }
            if prepositionNegations.contains(token.text) && !current.isEmpty {
                spans.append(makeSpan(from: current))
                current = []
            }
            current.append(token.text)
        }
        if !current.isEmpty { spans.append(makeSpan(from: current)) }
        return spans
    }

    private static func tokenizeForSpans(_ text: String) -> [RawToken] {
        var result: [RawToken] = []
        var index = text.startIndex
        var previousEnd: String.Index?
        while index < text.endIndex {
            while index < text.endIndex && !isWordCharacter(text[index]) {
                index = text.index(after: index)
            }
            guard index < text.endIndex else { break }
            let start = index
            while index < text.endIndex && isWordCharacter(text[index]) {
                index = text.index(after: index)
            }
            let breaks = previousEnd.map { isClauseBreak(gap: text[$0..<start], in: text) } ?? false
            result.append(RawToken(text: text[start..<index].lowercased(), breaksBefore: breaks))
            previousEnd = index
        }
        return result
    }

    private static func isClauseBreak(gap: Substring, in text: String) -> Bool {
        if gap.count == 1, let single = gap.first {
            if single == "." || single == "-" { return false }
            if single == "," || single == ":" {
                let prevIsDigit = gap.startIndex > text.startIndex
                    && text[text.index(before: gap.startIndex)].isNumber
                let nextIsDigit = gap.endIndex < text.endIndex && text[gap.endIndex].isNumber
                if prevIsDigit && nextIsDigit { return false }
            }
        }
        return gap.contains { $0.isNewline || $0 == "-" || clauseBreakCharacters.contains($0) }
    }

    private static func makeSpan(from tokens: [String]) -> NegationSpan {
        var markers: [SpanMarker] = []
        var contentTokens: [String] = []
        var seenConjunctions: Set<String> = []
        for (idx, token) in tokens.enumerated() {
            if let marker = negationMarker(for: token) {
                if negativeConjunctions.contains(marker) && !seenConjunctions.insert(marker).inserted {
                    continue
                }
                let prevWord = idx > 0 ? tokens[idx - 1] : nil
                let nextWord = idx + 1 < tokens.count ? tokens[idx + 1] : nil
                let isLeadingSlang = idx == 0 && (token == "nah" || token == "nope")
                let isNoOne = token == "no" && nextWord == "one"
                let isDeterminerNo = isNoOne || (
                    token == "no"
                        && prevWord.map { !nonDeterminerPredecessors.contains($0) } ?? true
                        && nextWord.map { !nonDeterminerFollowers.contains($0) } == true
                )
                markers.append(SpanMarker(
                    marker: marker, isLeadingSlangNo: isLeadingSlang,
                    isDeterminerNo: isDeterminerNo, isNoOne: isNoOne))
            } else {
                contentTokens.append(token)
            }
        }
        let startsWithPrep = tokens.first.map(prepositionNegations.contains) == true
        let contentSet = Set(contentTokens)
        let prefix4Set = Set(contentTokens.compactMap { $0.count >= 4 ? String($0.prefix(4)) : nil })
        let nonAux = contentSet.filter { !polarityAuxiliaries.contains($0) }
        let overlapSet = nonAux.isEmpty ? contentSet : nonAux
        let overlapPrefix4 = Set(overlapSet.compactMap { $0.count >= 4 ? String($0.prefix(4)) : nil })
        return NegationSpan(
            tokens: tokens, contentTokens: contentTokens, markers: markers,
            startsWithPreposition: startsWithPrep, contentSet: contentSet, prefix4Set: prefix4Set,
            overlapContentSet: overlapSet, overlapPrefix4Set: overlapPrefix4)
    }

    // MARK: - Indexed O(N log N) boundary alignment

    private static func buildFlatIndex(for spans: [NegationSpan]) -> FlatTokenIndex {
        var tokens: [String] = []
        var bounds: [Range<Int>] = []
        var exact: [String: [Int]] = [:]
        var prefix4: [String: [Int]] = [:]
        var markers: [String: [Int]] = [:]
        for span in spans {
            let start = tokens.count
            for token in span.tokens {
                let pos = tokens.count
                tokens.append(token)
                exact[token, default: []].append(pos)
                if let marker = negationMarker(for: token) {
                    markers[marker, default: []].append(pos)
                } else if token.count >= 4 {
                    prefix4[String(token.prefix(4)), default: []].append(pos)
                }
            }
            bounds.append(start..<tokens.count)
        }
        return FlatTokenIndex(tokens: tokens, spanBounds: bounds, exact: exact, prefix4: prefix4, markers: markers)
    }

    static func alignSpans(
        originalSpans: [NegationSpan], candidateSpans: [NegationSpan], allowsRestructuring: Bool
    ) -> [NegationSpan]? {
        guard !originalSpans.isEmpty, !candidateSpans.isEmpty else { return nil }
        let index = buildFlatIndex(for: originalSpans)
        let allowEdit = index.tokens.count <= 200
        var slices: [ClosedRange<Int>] = []
        if allowsRestructuring {
            var used = Array(repeating: false, count: index.tokens.count)
            var anchorCursors: [String: Int] = [:]
            for span in candidateSpans {
                guard let match = bestSlice(
                    for: span, index: index, minPos: 0, used: used,
                    allowEdit: allowEdit, anchorCursors: &anchorCursors) else { return nil }
                slices.append(match.range)
                for pos in match.range { used[pos] = true }
            }
        } else {
            var cursor = 0
            var unusedCursors: [String: Int] = [:]
            for span in candidateSpans {
                guard let match = bestSlice(
                    for: span, index: index, minPos: cursor, used: nil,
                    allowEdit: allowEdit, anchorCursors: &unusedCursors) else { return nil }
                slices.append(match.range)
                cursor = match.range.upperBound + 1
            }
        }
        return splittingOriginalSpans(originalSpans, bounds: index.spanBounds, by: slices)
    }

    private static func bestSlice(
        for span: NegationSpan, index: FlatTokenIndex, minPos: Int, used: [Bool]?,
        allowEdit: Bool, anchorCursors: inout [String: Int]
    ) -> SliceMatch? {
        guard !span.tokens.isEmpty, minPos < index.tokens.count else { return nil }
        let context = AlignmentSearchContext(index: index, minPos: minPos, used: used, allowEdit: allowEdit)
        if isIdkExpansionSpan(span),
           let pos = firstInSorted(
            index.exact["idk"], in: minPos..<index.tokens.count, reversed: false, context: context, localUsed: []) {
            return SliceMatch(range: pos...pos, contentHits: 1, contentWidth: 0, totalHits: 1, inOrderHits: 1)
        }
        let anchors = alignmentAnchors(for: span, index: index, freeOrder: used != nil)
        let hitLimit = span.tokens.count > 64 ? maxLargeSpanAnchorHits : maxAlignmentAnchorHits
        let idealContent = span.contentTokens.count
        var best: SliceMatch?
        for (tokenOffset, candidateToken) in anchors {
            let hits = anchorPositions(for: candidateToken, in: context, limit: hitLimit, cursors: &anchorCursors)
            for anchorPos in hits {
                guard let slice = matchSpanWindow(
                    span, anchorOffset: tokenOffset, anchorPos: anchorPos, context: context) else { continue }
                if isBetterSlice(slice, than: best) { best = slice }
                if idealContent > 0 && slice.contentHits == idealContent
                    && slice.contentWidth == idealContent - 1 && slice.range.lowerBound == minPos {
                    return best
                }
            }
        }
        return best
    }

    private static func isIdkExpansionSpan(_ span: NegationSpan) -> Bool {
        span.tokens == ["i", "don't", "know"] || span.tokens == ["i", "do", "not", "know"]
    }

    private static func alignmentAnchors(
        for span: NegationSpan, index: FlatTokenIndex, freeOrder: Bool
    ) -> [(Int, String)] {
        var seenTokens: Set<String> = []
        let contentOffsets = span.tokens.indices.filter { negationMarker(for: span.tokens[$0]) == nil }
        let pool = contentOffsets.isEmpty ? Array(span.tokens.indices) : contentOffsets
        let ordered = freeOrder
            ? pool.sorted { (index.exact[span.tokens[$0]]?.count ?? 0) < (index.exact[span.tokens[$1]]?.count ?? 0) }
            : pool
        var anchors: [(Int, String)] = []
        for offset in ordered where seenTokens.insert(span.tokens[offset]).inserted {
            anchors.append((offset, span.tokens[offset]))
            if anchors.count == 3 { break }
        }
        return anchors
    }

    private static func anchorPositions(
        for token: String, in context: AlignmentSearchContext, limit: Int, cursors: inout [String: Int]
    ) -> [Int] {
        var result: [Int] = []
        var seen: Set<Int> = []
        func collect(_ list: [Int]?, key: String) {
            guard let list, !list.isEmpty else { return }
            var idx = context.used != nil ? (cursors[key] ?? 0) : lowerBound(in: list, target: context.minPos)
            var firstUnusedIndex: Int?
            while idx < list.count && result.count < limit {
                let pos = list[idx]
                if context.used?[pos] != true {
                    if firstUnusedIndex == nil { firstUnusedIndex = idx }
                    if seen.insert(pos).inserted { result.append(pos) }
                }
                idx += 1
            }
            if context.used != nil { cursors[key] = firstUnusedIndex ?? idx }
        }
        collect(context.index.exact[token], key: "e:" + token)
        if let marker = negationMarker(for: token) {
            collect(context.index.markers[marker], key: "m:" + marker)
        } else if token.count >= 4 {
            let prefix = String(token.prefix(4))
            collect(context.index.prefix4[prefix], key: "p:" + prefix)
        }
        return result
    }

    private static func lowerBound(in sorted: [Int], target: Int) -> Int {
        var lo = 0
        var hi = sorted.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if sorted[mid] < target { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    private static func contiguousWindow(
        around anchorPos: Int, tokenCount: Int, context: AlignmentSearchContext
    ) -> Range<Int> {
        var winStart = max(context.minPos, anchorPos - tokenCount - 1)
        var winEnd = min(context.index.tokens.count, anchorPos + tokenCount + 4)
        if let used = context.used {
            var pos = anchorPos - 1
            while pos >= winStart {
                if used[pos] { winStart = pos + 1; break }
                pos -= 1
            }
            pos = anchorPos + 1
            while pos < winEnd {
                if used[pos] { winEnd = pos; break }
                pos += 1
            }
        }
        return winStart..<winEnd
    }

    private static func matchSpanWindow(
        _ span: NegationSpan, anchorOffset: Int, anchorPos: Int, context: AlignmentSearchContext
    ) -> SliceMatch? {
        let window = contiguousWindow(around: anchorPos, tokenCount: span.tokens.count, context: context)
        let anchorIsContent = negationMarker(for: span.tokens[anchorOffset]) == nil
        var state = WindowMatchState(
            anchorOffset: anchorOffset,
            firstContent: span.tokens.firstIndex { negationMarker(for: $0) == nil } ?? 0,
            lastContent: span.tokens.lastIndex { negationMarker(for: $0) == nil } ?? span.tokens.count - 1,
            window: window, localUsed: [anchorPos], minHit: anchorPos, maxHit: anchorPos,
            minContent: anchorIsContent ? anchorPos : Int.max,
            maxContent: anchorIsContent ? anchorPos : Int.min,
            contentHits: anchorIsContent ? 1 : 0,
            lastForwardPos: anchorPos, lastBackwardPos: anchorPos)
        var contentOffsets: [Int] = []
        var negOffsets: [Int] = []
        let maxDistance = max(anchorOffset, span.tokens.count - 1 - anchorOffset)
        if maxDistance >= 1 {
            for dist in 1...maxDistance {
                let right = anchorOffset + dist
                if right < span.tokens.count {
                    if negationMarker(for: span.tokens[right]) == nil {
                        contentOffsets.append(right)
                    } else {
                        negOffsets.append(right)
                    }
                }
                let left = anchorOffset - dist
                if left >= 0 {
                    if negationMarker(for: span.tokens[left]) == nil {
                        contentOffsets.append(left)
                    } else {
                        negOffsets.append(left)
                    }
                }
            }
        }
        for offset in contentOffsets {
            guard let pos = locateOffsetToken(
                span.tokens[offset], offset: offset, isNeg: false, state: state, context: context)
            else { continue }
            recordMatchedPosition(pos, offset: offset, isNeg: false, into: &state)
        }
        for offset in negOffsets {
            guard let pos = locateOffsetToken(
                span.tokens[offset], offset: offset, isNeg: true, state: state, context: context)
            else { continue }
            recordMatchedPosition(pos, offset: offset, isNeg: true, into: &state)
        }
        if !span.contentTokens.isEmpty && state.contentHits == 0 { return nil }
        let contentWidth = state.contentHits > 0 ? state.maxContent - state.minContent : state.maxHit - state.minHit
        return SliceMatch(
            range: state.minHit...state.maxHit, contentHits: state.contentHits, contentWidth: contentWidth,
            totalHits: state.totalHits, inOrderHits: state.inOrderHits)
    }

    private static func locateOffsetToken(
        _ token: String, offset: Int, isNeg: Bool, state: WindowMatchState, context: AlignmentSearchContext
    ) -> Int? {
        if !context.allowEdit && !hasIndexedCandidates(for: token, isNeg: isNeg, in: context.index) {
            return nil
        }
        if isNeg && state.contentHits > 0 {
            let negWindow = negationSearchWindow(
                offset: offset, firstContent: state.firstContent, lastContent: state.lastContent,
                contentRange: state.minContent...state.maxContent, bounds: state.window)
            return findIndexedTokenMatch(
                token, in: negWindow, reversed: false, context: context, localUsed: state.localUsed)
        }
        if offset > state.anchorOffset {
            let start = max(state.window.lowerBound, state.lastForwardPos + 1)
            return findIndexedTokenMatch(
                token, in: start..<state.window.upperBound, reversed: false,
                context: context, localUsed: state.localUsed)
                ?? findIndexedTokenMatch(
                    token, in: state.window, reversed: false, context: context, localUsed: state.localUsed)
        }
        let end = min(state.window.upperBound, state.lastBackwardPos)
        return findIndexedTokenMatch(
            token, in: state.window.lowerBound..<end, reversed: true, context: context, localUsed: state.localUsed)
            ?? findIndexedTokenMatch(
                token, in: state.window, reversed: true, context: context, localUsed: state.localUsed)
    }

    private static func hasIndexedCandidates(for token: String, isNeg: Bool, in index: FlatTokenIndex) -> Bool {
        if index.exact[token] != nil { return true }
        if isNeg {
            return negationMarker(for: token).flatMap { index.markers[$0] } != nil
        }
        return token.count >= 4 && index.prefix4[String(token.prefix(4))] != nil
    }

    private static func findIndexedTokenMatch(
        _ token: String, in range: Range<Int>, reversed: Bool,
        context: AlignmentSearchContext, localUsed: Set<Int>
    ) -> Int? {
        guard range.lowerBound < range.upperBound else { return nil }
        if let hit = firstInSorted(
            context.index.exact[token], in: range, reversed: reversed, context: context, localUsed: localUsed) {
            return hit
        }
        if let marker = negationMarker(for: token) {
            return firstInSorted(
                context.index.markers[marker], in: range, reversed: reversed, context: context, localUsed: localUsed)
        }
        if token.count >= 4,
           let hit = firstInSorted(
            context.index.prefix4[String(token.prefix(4))], in: range,
            reversed: reversed, context: context, localUsed: localUsed) {
            return hit
        }
        guard context.allowEdit else { return nil }
        let positions: AnySequence<Int> = reversed ? AnySequence(range.reversed()) : AnySequence(range)
        for pos in positions where context.used?[pos] != true && !localUsed.contains(pos) {
            let rhs = context.index.tokens[pos]
            if negationMarker(for: rhs) == nil && contentTokensMatch(token, rhs, allowEditDistance: true) {
                return pos
            }
        }
        return nil
    }

    private static func firstInSorted(
        _ list: [Int]?, in range: Range<Int>, reversed: Bool,
        context: AlignmentSearchContext, localUsed: Set<Int>
    ) -> Int? {
        guard let list, !list.isEmpty else { return nil }
        var steps = 0
        if reversed {
            var idx = lowerBound(in: list, target: range.upperBound) - 1
            while idx >= 0 && list[idx] >= range.lowerBound && steps < maxIndexedScanSteps {
                let pos = list[idx]
                if context.used?[pos] != true && !localUsed.contains(pos) { return pos }
                idx -= 1
                steps += 1
            }
            return nil
        }
        var idx = lowerBound(in: list, target: range.lowerBound)
        while idx < list.count && list[idx] < range.upperBound && steps < maxIndexedScanSteps {
            let pos = list[idx]
            if context.used?[pos] != true && !localUsed.contains(pos) { return pos }
            idx += 1
            steps += 1
        }
        return nil
    }

    private static func recordMatchedPosition(
        _ pos: Int, offset: Int, isNeg: Bool, into state: inout WindowMatchState
    ) {
        state.localUsed.insert(pos)
        state.minHit = min(state.minHit, pos)
        state.maxHit = max(state.maxHit, pos)
        state.totalHits += 1
        guard !isNeg else { return }
        state.contentHits += 1
        state.minContent = min(state.minContent, pos)
        state.maxContent = max(state.maxContent, pos)
        if offset > state.anchorOffset && pos > state.lastForwardPos {
            state.inOrderHits += 1
            state.lastForwardPos = pos
        } else if offset < state.anchorOffset && pos < state.lastBackwardPos {
            state.inOrderHits += 1
            state.lastBackwardPos = pos
        }
    }

    private static func negationSearchWindow(
        offset: Int, firstContent: Int, lastContent: Int, contentRange: ClosedRange<Int>, bounds: Range<Int>
    ) -> Range<Int> {
        let lower: Int
        let upper: Int
        if offset < firstContent {
            lower = max(bounds.lowerBound, contentRange.lowerBound - 1)
            upper = min(bounds.upperBound, contentRange.lowerBound)
        } else if offset > lastContent {
            lower = max(bounds.lowerBound, contentRange.upperBound + 1)
            upper = min(bounds.upperBound, contentRange.upperBound + 2)
        } else {
            lower = max(bounds.lowerBound, contentRange.lowerBound)
            upper = min(bounds.upperBound, contentRange.upperBound + 1)
        }
        return lower < upper ? lower..<upper : lower..<lower
    }

    private static func isBetterSlice(_ candidate: SliceMatch, than current: SliceMatch?) -> Bool {
        guard let current else { return true }
        if candidate.contentHits != current.contentHits { return candidate.contentHits > current.contentHits }
        if candidate.contentWidth != current.contentWidth { return candidate.contentWidth < current.contentWidth }
        if candidate.inOrderHits != current.inOrderHits { return candidate.inOrderHits > current.inOrderHits }
        if candidate.totalHits != current.totalHits { return candidate.totalHits > current.totalHits }
        return candidate.range.lowerBound < current.range.lowerBound
    }

    // MARK: - Sweep-line span splitting

    private static func splittingOriginalSpans(
        _ originalSpans: [NegationSpan], bounds: [Range<Int>], by slices: [ClosedRange<Int>]
    ) -> [NegationSpan] {
        let sortedSlices = slices.sorted {
            $0.lowerBound == $1.lowerBound ? $0.upperBound < $1.upperBound : $0.lowerBound < $1.lowerBound
        }
        var result: [NegationSpan] = []
        var sliceCursor = 0
        for (spanIndex, span) in originalSpans.enumerated() {
            let bound = bounds[spanIndex]
            while sliceCursor < sortedSlices.count && sortedSlices[sliceCursor].upperBound < bound.lowerBound {
                sliceCursor += 1
            }
            var overlapping: [ClosedRange<Int>] = []
            var scan = sliceCursor
            while scan < sortedSlices.count && sortedSlices[scan].lowerBound < bound.upperBound {
                let lo = max(sortedSlices[scan].lowerBound, bound.lowerBound)
                let hi = min(sortedSlices[scan].upperBound, bound.upperBound - 1)
                if lo <= hi { overlapping.append(lo...hi) }
                scan += 1
            }
            let cutPoints = cutPointsForSpan(span, bound: bound, overlapping: overlapping)
            guard !cutPoints.isEmpty else {
                result.append(span)
                continue
            }
            var offset = 0
            for cut in cutPoints {
                let localCut = cut - bound.lowerBound
                if localCut > offset {
                    result.append(makeSpan(from: Array(span.tokens[offset..<localCut])))
                    offset = localCut
                }
            }
            if offset < span.tokens.count {
                result.append(makeSpan(from: Array(span.tokens[offset...])))
            }
        }
        return result
    }

    private static func cutPointsForSpan(
        _ span: NegationSpan, bound: Range<Int>, overlapping: [ClosedRange<Int>]
    ) -> [Int] {
        guard let first = overlapping.first, let last = overlapping.last else { return [] }
        var cuts: [Int] = []
        func addCut(_ pos: Int) {
            if pos > bound.lowerBound && pos < bound.upperBound && cuts.last != pos { cuts.append(pos) }
        }
        if first.lowerBound > bound.lowerBound {
            let prefix = makeSpan(from: Array(span.tokens[0..<(first.lowerBound - bound.lowerBound)]))
            if !prefix.markers.isEmpty && !prefix.contentTokens.isEmpty { addCut(first.lowerBound) }
        }
        for pairIdx in 1..<overlapping.count {
            let prev = overlapping[pairIdx - 1]
            let next = overlapping[pairIdx]
            let gapStart = prev.upperBound + 1
            if gapStart < next.lowerBound {
                let gap = makeSpan(
                    from: Array(span.tokens[(gapStart - bound.lowerBound)..<(next.lowerBound - bound.lowerBound)]))
                if !gap.markers.isEmpty {
                    let prevHasNegation = span.tokens[
                        (prev.lowerBound - bound.lowerBound)...(prev.upperBound - bound.lowerBound)
                    ].contains { negationMarker(for: $0) != nil }
                    if gap.contentTokens.isEmpty && prevHasNegation
                        && gap.markers.allSatisfy(isEnglishConcordFollower) {
                        addCut(next.lowerBound)
                    } else {
                        addCut(gapStart)
                        if !gap.contentTokens.isEmpty { addCut(next.lowerBound) }
                    }
                    continue
                }
            }
            addCut(next.lowerBound)
        }
        let suffixStart = last.upperBound + 1
        if suffixStart < bound.upperBound {
            let suffix = makeSpan(from: Array(span.tokens[(suffixStart - bound.lowerBound)...]))
            if !suffix.markers.isEmpty && !suffix.contentTokens.isEmpty { addCut(suffixStart) }
        }
        return cuts
    }
}
