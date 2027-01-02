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
        "the", "a", "an", "it", "this", "that", "and", "or", "but", "if", "when", "while", "so"
    ]
    private static let clauseBreakCharacters: Set<Character> = [
        ".", "!", "?", ";", ":", ",", "\u{2026}", "\u{2014}", "\u{2013}"
    ]
    private static let maxAlignmentAnchorHits = 16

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

    private struct SpanSignature: Hashable, Sendable {
        let contentTokens: [String]
        let markers: [SpanMarker]
        let startsWithPreposition: Bool
    }

    private struct SpanGroup: Sendable {
        let sample: NegationSpan
        var remaining: Int
    }

    private struct PairedSpans: Sendable {
        let kept: NegationSpan
        let candidate: NegationSpan
    }

    private struct ScoredGroupPair: Sendable {
        let keptIdx: Int
        let candIdx: Int
        let score: Int
    }

    // MARK: - Clause segmentation and alignment

    private static func extractSpans(from text: String) -> [NegationSpan] {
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
                let nextWord = idx + 1 < tokens.count ? tokens[idx + 1] : nil
                let isLeadingSlang = idx == 0 && (token == "nah" || token == "nope")
                let isNoOne = token == "no" && nextWord == "one"
                let isDeterminerNo = token == "no" && nextWord.map { !nonDeterminerFollowers.contains($0) } == true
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
        return NegationSpan(
            tokens: tokens, contentTokens: contentTokens, markers: markers,
            startsWithPreposition: startsWithPrep, contentSet: contentSet, prefix4Set: prefix4Set)
    }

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
                if token.count >= 4 {
                    prefix4[String(token.prefix(4)), default: []].append(pos)
                }
                if let marker = negationMarker(for: token) {
                    markers[marker, default: []].append(pos)
                }
            }
            bounds.append(start..<tokens.count)
        }
        return FlatTokenIndex(tokens: tokens, spanBounds: bounds, exact: exact, prefix4: prefix4, markers: markers)
    }

    private static func alignSpans(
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
        let anchors = alignmentAnchors(for: span, index: index, freeOrder: used != nil)
        let idealContent = span.contentTokens.count
        var best: SliceMatch?
        for (tokenOffset, candidateToken) in anchors {
            let hits = anchorPositions(for: candidateToken, in: context, cursors: &anchorCursors)
            for anchorPos in hits {
                guard let slice = matchSpanWindow(
                    span, anchorOffset: tokenOffset, anchorPos: anchorPos, context: context) else { continue }
                if isBetterSlice(slice, than: best) { best = slice }
                if slice.contentHits == idealContent && slice.contentWidth <= span.tokens.count
                    && slice.inOrderHits >= max(idealContent, 1) {
                    return best
                }
            }
        }
        return best
    }

    private static func alignmentAnchors(
        for span: NegationSpan, index: FlatTokenIndex, freeOrder: Bool
    ) -> [(Int, String)] {
        if freeOrder {
            let contentOffsets = span.tokens.indices.filter { negationMarker(for: span.tokens[$0]) == nil }
            let pool = contentOffsets.isEmpty ? Array(span.tokens.indices) : contentOffsets
            let sorted = pool.sorted {
                (index.exact[span.tokens[$0]]?.count ?? 0) < (index.exact[span.tokens[$1]]?.count ?? 0)
            }
            return Array(sorted.prefix(3)).map { ($0, span.tokens[$0]) }
        }
        var anchors: [(Int, String)] = [(0, span.tokens[0])]
        for offset in span.tokens.indices.dropFirst() where negationMarker(for: span.tokens[offset]) == nil {
            anchors.append((offset, span.tokens[offset]))
            if anchors.count == 3 { break }
        }
        return anchors
    }

    private static func anchorPositions(
        for token: String, in context: AlignmentSearchContext, cursors: inout [String: Int]
    ) -> [Int] {
        var result: [Int] = []
        var seen: Set<Int> = []
        func collect(_ list: [Int]?, key: String) {
            guard let list, !list.isEmpty else { return }
            var idx = context.used != nil
                ? (cursors[key] ?? 0)
                : lowerBound(in: list, target: context.minPos)
            var firstUnusedIndex: Int?
            while idx < list.count && result.count < maxAlignmentAnchorHits {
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
        if token.count >= 4 {
            let prefix = String(token.prefix(4))
            collect(context.index.prefix4[prefix], key: "p:" + prefix)
        }
        if let marker = negationMarker(for: token) {
            collect(context.index.markers[marker], key: "m:" + marker)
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
                if used[pos] {
                    winStart = pos + 1
                    break
                }
                pos -= 1
            }
            pos = anchorPos + 1
            while pos < winEnd {
                if used[pos] {
                    winEnd = pos
                    break
                }
                pos += 1
            }
        }
        return winStart..<winEnd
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
        // Match content tokens first (closest to anchor) so a distant moved negation cannot bridge across them.
        let orderedOffsets = span.tokens.indices.filter { $0 != anchorOffset }.sorted { lhs, rhs in
            let lhsIsNeg = negationMarker(for: span.tokens[lhs]) != nil
            let rhsIsNeg = negationMarker(for: span.tokens[rhs]) != nil
            return lhsIsNeg == rhsIsNeg ? abs(lhs - anchorOffset) < abs(rhs - anchorOffset) : !lhsIsNeg
        }
        for offset in orderedOffsets {
            let tok = span.tokens[offset]
            let isNeg = negationMarker(for: tok) != nil
            guard let pos = locateOffsetToken(tok, offset: offset, isNeg: isNeg, state: state, context: context)
            else { continue }
            recordMatchedPosition(pos, offset: offset, isNeg: isNeg, into: &state)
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
        if isNeg && state.contentHits > 0 {
            let negWindow = negationSearchWindow(
                offset: offset, firstContent: state.firstContent, lastContent: state.lastContent,
                contentRange: state.minContent...state.maxContent, bounds: state.window)
            return findTokenMatch(token, in: negWindow, reversed: false, context: context, localUsed: state.localUsed)
        }
        if offset > state.anchorOffset {
            let start = max(state.window.lowerBound, state.lastForwardPos + 1)
            return findTokenMatch(
                token, in: start..<state.window.upperBound, reversed: false, context: context,
                localUsed: state.localUsed)
                ?? findTokenMatch(
                    token, in: state.window, reversed: false, context: context, localUsed: state.localUsed)
        }
        let end = min(state.window.upperBound, state.lastBackwardPos)
        return findTokenMatch(
            token, in: state.window.lowerBound..<end, reversed: true, context: context, localUsed: state.localUsed)
            ?? findTokenMatch(token, in: state.window, reversed: true, context: context, localUsed: state.localUsed)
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

    private static func findTokenMatch(
        _ token: String, in range: Range<Int>, reversed: Bool,
        context: AlignmentSearchContext, localUsed: Set<Int>
    ) -> Int? {
        guard range.lowerBound < range.upperBound else { return nil }
        let positions: AnySequence<Int> = reversed ? AnySequence(range.reversed()) : AnySequence(range)
        for pos in positions where context.used?[pos] != true && !localUsed.contains(pos) {
            if alignmentTokensMatch(token, context.index.tokens[pos], allowEditDistance: context.allowEdit) {
                return pos
            }
        }
        return nil
    }

    private static func alignmentTokensMatch(_ lhs: String, _ rhs: String, allowEditDistance: Bool) -> Bool {
        if lhs == rhs { return true }
        if let lm = negationMarker(for: lhs), let rm = negationMarker(for: rhs) { return lm == rm }
        guard negationMarker(for: lhs) == nil, negationMarker(for: rhs) == nil else { return false }
        return contentTokensMatch(lhs, rhs, allowEditDistance: allowEditDistance)
    }

    private static func isBetterSlice(_ candidate: SliceMatch, than current: SliceMatch?) -> Bool {
        guard let current else { return true }
        if candidate.contentHits != current.contentHits { return candidate.contentHits > current.contentHits }
        if candidate.contentWidth != current.contentWidth { return candidate.contentWidth < current.contentWidth }
        if candidate.inOrderHits != current.inOrderHits { return candidate.inOrderHits > current.inOrderHits }
        if candidate.totalHits != current.totalHits { return candidate.totalHits > current.totalHits }
        return candidate.range.lowerBound < current.range.lowerBound
    }

    private static func splittingOriginalSpans(
        _ originalSpans: [NegationSpan], bounds: [Range<Int>], by slices: [ClosedRange<Int>]
    ) -> [NegationSpan] {
        var result: [NegationSpan] = []
        for (spanIndex, span) in originalSpans.enumerated() {
            let bound = bounds[spanIndex]
            let cutPoints = cutPointsForSpan(span, bound: bound, slices: slices)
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
        _ span: NegationSpan, bound: Range<Int>, slices: [ClosedRange<Int>]
    ) -> [Int] {
        let overlappingStarts = slices.compactMap { slice -> Int? in
            let lo = max(slice.lowerBound, bound.lowerBound)
            let hi = min(slice.upperBound, bound.upperBound - 1)
            return lo <= hi ? lo : nil
        }.sorted()
        var cutPoints: [Int] = []
        if overlappingStarts.count >= 2 {
            for start in overlappingStarts.dropFirst() where start > bound.lowerBound && cutPoints.last != start {
                cutPoints.append(start)
            }
        } else if let onlyStart = overlappingStarts.first, onlyStart > bound.lowerBound {
            // In recipes, a dropped negated clause left before a lone matched slice must stay separate.
            let prefixSpan = makeSpan(from: Array(span.tokens[0..<(onlyStart - bound.lowerBound)]))
            if !prefixSpan.markers.isEmpty && !prefixSpan.contentTokens.isEmpty {
                cutPoints.append(onlyStart)
            }
        }
        return cutPoints
    }

    // MARK: - Strict negative concord

    static func concordNegationsMatch(
        kept: String, candidate: String, allowsRestructuring: Bool
    ) -> Bool {
        let rawKeptSpans = extractSpans(from: kept)
        let candSpans = extractSpans(from: candidate)
        guard let alignedKeptSpans = alignSpans(
            originalSpans: rawKeptSpans, candidateSpans: candSpans, allowsRestructuring: allowsRestructuring)
        else { return false }
        let keptNegated = alignedKeptSpans.filter { !$0.markers.isEmpty }
        let candNegated = candSpans.filter { !$0.markers.isEmpty }
        guard !keptNegated.isEmpty, keptNegated.count == candNegated.count else { return false }
        guard let pairs = pairNegatedSpans(kept: keptNegated, candidate: candNegated) else { return false }
        guard pairs.allSatisfy({ isValidConcordReduction(from: $0.kept, to: $0.candidate) }) else { return false }
        return !hasMovedNegation(alignedKeptSpans: alignedKeptSpans, candSpans: candSpans)
    }

    private static func pairNegatedSpans(kept: [NegationSpan], candidate: [NegationSpan]) -> [PairedSpans]? {
        let keptEmpty = kept.filter { $0.contentTokens.isEmpty }
        let candEmpty = candidate.filter { $0.contentTokens.isEmpty }
        guard keptEmpty.count == candEmpty.count else { return nil }
        var pairs = zip(keptEmpty, candEmpty).map { PairedSpans(kept: $0, candidate: $1) }
        let keptContent = kept.filter { !$0.contentTokens.isEmpty }
        let candContent = candidate.filter { !$0.contentTokens.isEmpty }
        pairs.append(contentsOf: pairContentSpans(kept: keptContent, candidate: candContent))
        return pairs.count == kept.count ? pairs : nil
    }

    private static func pairContentSpans(kept: [NegationSpan], candidate: [NegationSpan]) -> [PairedSpans] {
        guard !kept.isEmpty else { return [] }
        var keptGroups = groupSpans(kept)
        var candGroups = groupSpans(candidate)
        var pairs = pairExactContentGroups(&keptGroups, &candGroups)
        let openKept = keptGroups.indices.filter { keptGroups[$0].remaining > 0 }
        let openCand = candGroups.indices.filter { candGroups[$0].remaining > 0 }
        guard !openKept.isEmpty else { return pairs }
        let scored = scoreOpenGroupPairs(
            keptGroups: keptGroups, candGroups: candGroups, openKept: openKept, openCand: openCand)
        for item in scored {
            appendGroupPairs(from: &keptGroups[item.keptIdx], to: &candGroups[item.candIdx], into: &pairs)
        }
        pairLeftoverGroups(&keptGroups, &candGroups, openKept: openKept, openCand: openCand, into: &pairs)
        return pairs
    }

    private static func pairExactContentGroups(
        _ keptGroups: inout [SpanGroup], _ candGroups: inout [SpanGroup]
    ) -> [PairedSpans] {
        var candByContent: [Set<String>: [Int]] = [:]
        for (idx, group) in candGroups.enumerated() {
            candByContent[group.sample.contentSet, default: []].append(idx)
        }
        var pairs: [PairedSpans] = []
        for kIdx in keptGroups.indices {
            guard let matchingCand = candByContent[keptGroups[kIdx].sample.contentSet] else { continue }
            for cIdx in matchingCand where keptGroups[kIdx].remaining > 0 && candGroups[cIdx].remaining > 0 {
                appendGroupPairs(from: &keptGroups[kIdx], to: &candGroups[cIdx], into: &pairs)
            }
        }
        return pairs
    }

    private static func scoreOpenGroupPairs(
        keptGroups: [SpanGroup], candGroups: [SpanGroup], openKept: [Int], openCand: [Int]
    ) -> [ScoredGroupPair] {
        let allowEdit = openKept.count <= 32 && openCand.count <= 32
        let candSpans = openCand.map { candGroups[$0].sample }
        let candIndex = buildSpanContentIndex(candSpans)
        var scored: [ScoredGroupPair] = []
        for kIdx in openKept {
            let localTargets = relevantSpanIndices(
                for: keptGroups[kIdx].sample, totalCount: candSpans.count,
                index: candIndex, fullScan: candSpans.count <= 32)
            for localIdx in localTargets {
                let cIdx = openCand[localIdx]
                let score = contentOverlap(keptGroups[kIdx].sample, candGroups[cIdx].sample, allowEdit: allowEdit)
                scored.append(ScoredGroupPair(keptIdx: kIdx, candIdx: cIdx, score: score))
            }
        }
        return scored.sorted { $0.score > $1.score }
    }

    private static func pairLeftoverGroups(
        _ keptGroups: inout [SpanGroup], _ candGroups: inout [SpanGroup],
        openKept: [Int], openCand: [Int], into pairs: inout [PairedSpans]
    ) {
        var leftoverC = 0
        for kIdx in openKept {
            while keptGroups[kIdx].remaining > 0 {
                while leftoverC < openCand.count && candGroups[openCand[leftoverC]].remaining == 0 { leftoverC += 1 }
                guard leftoverC < openCand.count else { break }
                appendGroupPairs(from: &keptGroups[kIdx], to: &candGroups[openCand[leftoverC]], into: &pairs)
            }
        }
    }

    private static func appendGroupPairs(
        from keptGroup: inout SpanGroup, to candGroup: inout SpanGroup, into pairs: inout [PairedSpans]
    ) {
        let count = min(keptGroup.remaining, candGroup.remaining)
        guard count > 0 else { return }
        keptGroup.remaining -= count
        candGroup.remaining -= count
        for _ in 0..<count {
            pairs.append(PairedSpans(kept: keptGroup.sample, candidate: candGroup.sample))
        }
    }

    private static func groupSpans(_ spans: [NegationSpan]) -> [SpanGroup] {
        var indexBySig: [SpanSignature: Int] = [:]
        var groups: [SpanGroup] = []
        for span in spans {
            let sig = SpanSignature(
                contentTokens: span.contentTokens, markers: span.markers,
                startsWithPreposition: span.startsWithPreposition)
            if let existing = indexBySig[sig] {
                groups[existing].remaining += 1
            } else {
                indexBySig[sig] = groups.count
                groups.append(SpanGroup(sample: span, remaining: 1))
            }
        }
        return groups
    }

    // MARK: - Moved-negation detection

    static func hasMovedNegation(
        original: String, candidate: String, allowsRestructuring: Bool
    ) -> Bool {
        let rawKeptSpans = extractSpans(from: original)
        let candSpans = extractSpans(from: candidate)
        let keptSpans = alignSpans(
            originalSpans: rawKeptSpans, candidateSpans: candSpans, allowsRestructuring: allowsRestructuring)
            ?? rawKeptSpans
        return hasMovedNegation(alignedKeptSpans: keptSpans, candSpans: candSpans)
    }

    private static func hasMovedNegation(alignedKeptSpans: [NegationSpan], candSpans: [NegationSpan]) -> Bool {
        if hasMovedPrepositionNegation(keptSpans: alignedKeptSpans, candSpans: candSpans) {
            return true
        }
        let keptNeg = alignedKeptSpans.filter { !$0.markers.isEmpty && !$0.contentTokens.isEmpty }
        let keptPos = deduplicatedByContent(alignedKeptSpans.filter { $0.markers.isEmpty && !$0.contentTokens.isEmpty })
        let candNeg = candSpans.filter { !$0.markers.isEmpty && !$0.contentTokens.isEmpty }
        let candPos = deduplicatedByContent(candSpans.filter { $0.markers.isEmpty && !$0.contentTokens.isEmpty })
        guard !keptNeg.isEmpty, !keptPos.isEmpty, !candNeg.isEmpty, !candPos.isEmpty else { return false }
        let pairs = pairContentSpans(kept: keptNeg, candidate: candNeg)
        let allowEdit = keptPos.count <= 32 && candPos.count <= 32
        let candPosIndex = buildSpanContentIndex(candPos)
        let keptPosIndex = buildSpanContentIndex(keptPos)
        var checkedPairs: Set<[Set<String>]> = []
        for pair in pairs {
            // Identical content spans already achieve maximal overlap, so no polarity swap is possible.
            if pair.kept.contentSet == pair.candidate.contentSet { continue }
            guard checkedPairs.insert([pair.kept.contentSet, pair.candidate.contentSet]).inserted else { continue }
            let negOverlap = contentOverlap(pair.kept, pair.candidate, allowEdit: allowEdit)
            let bestCPosOverlap = maxOverlap(
                of: pair.kept, against: candPos, index: candPosIndex, allowEdit: allowEdit)
            guard bestCPosOverlap > negOverlap else { continue }
            if hasReversePolaritySwap(
                candNeg: pair.candidate, keptPos: keptPos, keptPosIndex: keptPosIndex,
                candPos: candPos, candPosIndex: candPosIndex, allowEdit: allowEdit) {
                return true
            }
        }
        return false
    }

    private static func hasReversePolaritySwap(
        candNeg: NegationSpan, keptPos: [NegationSpan], keptPosIndex: [String: [Int]],
        candPos: [NegationSpan], candPosIndex: [String: [Int]], allowEdit: Bool
    ) -> Bool {
        let relevantKeptPos = relevantSpanIndices(
            for: candNeg, totalCount: keptPos.count, index: keptPosIndex, fullScan: keptPos.count <= 32)
        var bestKPosIdx: Int?
        var bestKPosOverlap = 0
        for idx in relevantKeptPos {
            let score = contentOverlap(keptPos[idx], candNeg, allowEdit: allowEdit)
            if score > bestKPosOverlap {
                bestKPosOverlap = score
                bestKPosIdx = idx
            }
        }
        guard let kPosIdx = bestKPosIdx, bestKPosOverlap > 0 else { return false }
        let maxKPosToCPos = maxOverlap(
            of: keptPos[kPosIdx], against: candPos, index: candPosIndex, allowEdit: allowEdit)
        return bestKPosOverlap > maxKPosToCPos
    }

    private static func hasMovedPrepositionNegation(
        keptSpans: [NegationSpan], candSpans: [NegationSpan]
    ) -> Bool {
        let keptPrep = keptSpans.filter { $0.startsWithPreposition && !$0.contentTokens.isEmpty }
        guard !keptPrep.isEmpty else { return false }
        let candPrep = candSpans.filter { $0.startsWithPreposition && !$0.contentTokens.isEmpty }
        let candPos = candSpans.filter { $0.markers.isEmpty && !$0.contentTokens.isEmpty }
        guard !candPos.isEmpty else { return false }
        let candPrepExact = Set(candPrep.flatMap(\.contentTokens))
        let candPrepPrefix = Set(candPrep.flatMap(\.prefix4Set))
        let candPosExact = Set(candPos.flatMap(\.contentTokens))
        let candPosPrefix = Set(candPos.flatMap(\.prefix4Set))
        let allowEdit = candPrepExact.count + candPosExact.count <= 128
        for span in keptPrep {
            let retainedInPrep = span.contentSet.contains {
                tokenMatchesSet($0, exact: candPrepExact, prefix4: candPrepPrefix, allowEdit: allowEdit)
            }
            if retainedInPrep { continue }
            let movedToPos = span.contentSet.contains {
                tokenMatchesSet($0, exact: candPosExact, prefix4: candPosPrefix, allowEdit: allowEdit)
            }
            if movedToPos { return true }
        }
        return false
    }
}
