import Foundation

extension DictationPolishFidelity {
    private static let maxPostingListForSearch = 32
    private static let maxEditDistanceTokenBudget = 128
    private static let maxEditDistanceSpanTokens = 32
    private static let prepositionStopwords: Set<String> = [
        "the", "a", "an", "this", "that", "these", "those", "my", "your", "his", "her", "its", "our", "their",
        "with", "to", "of", "in", "on", "at", "for", "from", "by",
        "el", "la", "los", "las", "un", "una", "unos", "unas", "este", "esta", "estos", "estas",
        "ese", "esa", "mi", "tu", "su", "con", "de", "del", "al", "en", "por", "para", "a"
    ]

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

    private struct PairingResult: Sendable {
        let pairs: [PairedSpans]
        let unpairedKept: [NegationSpan]
        let unpairedCand: [NegationSpan]
    }

    private struct ScoredGroupPair: Sendable {
        let keptIdx: Int
        let candIdx: Int
        let score: Int
    }

    private struct PositiveBaseline: Sendable {
        let span: NegationSpan
        var baseline: Int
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
        let pairedContent = pairContentSpans(kept: keptContent, candidate: candContent, pairLeftovers: true)
        pairs.append(contentsOf: pairedContent.pairs)
        return pairs.count == kept.count ? pairs : nil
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
        let keptNeg = alignedKeptSpans.filter { !$0.markers.isEmpty && !$0.overlapContentSet.isEmpty }
        let keptPos = alignedKeptSpans.filter { $0.markers.isEmpty && !$0.overlapContentSet.isEmpty }
        let candNeg = candSpans.filter { !$0.markers.isEmpty && !$0.overlapContentSet.isEmpty }
        let candPos = candSpans.filter { $0.markers.isEmpty && !$0.overlapContentSet.isEmpty }
        let negPairing = pairContentSpans(kept: keptNeg, candidate: candNeg, pairLeftovers: false)
        let posPairing = pairContentSpans(kept: keptPos, candidate: candPos, pairLeftovers: false)
        if hasPolarityLeak(sources: negPairing.unpairedKept, targets: posPairing.unpairedCand)
            || hasPolarityLeak(sources: negPairing.unpairedCand, targets: posPairing.unpairedKept) {
            return true
        }
        guard !negPairing.pairs.isEmpty, !keptPos.isEmpty, !candPos.isEmpty else { return false }
        let allowEdit = canUseEditDistance(keptPos, candPos)
        let activeCandPos = deduplicatedByOverlapContent(
            posPairing.unpairedCand
                + posPairing.pairs
                    .filter { $0.kept.overlapContentSet != $0.candidate.overlapContentSet }
                    .map(\.candidate))
        let activeKeptPos = buildPositiveBaselines(from: posPairing, allowEdit: allowEdit)
        guard !activeCandPos.isEmpty, !activeKeptPos.isEmpty else { return false }
        let candPosIndex = buildSpanContentIndex(activeCandPos)
        let keptPosIndex = buildSpanContentIndex(activeKeptPos.map(\.span))
        var checkedPairs: Set<[Set<String>]> = []
        for pair in negPairing.pairs {
            if pair.kept.overlapContentSet == pair.candidate.overlapContentSet { continue }
            guard checkedPairs.insert([pair.kept.overlapContentSet, pair.candidate.overlapContentSet]).inserted
            else { continue }
            let negOverlap = weightedOverlap(pair.kept, pair.candidate, allowEdit: allowEdit)
            let bestCPosOverlap = maxWeightedOverlap(
                of: pair.kept, against: activeCandPos, index: candPosIndex, allowEdit: allowEdit)
            guard bestCPosOverlap > negOverlap else { continue }
            if hasReversePolaritySwap(
                candNeg: pair.candidate, keptPos: activeKeptPos, keptPosIndex: keptPosIndex, allowEdit: allowEdit) {
                return true
            }
        }
        return false
    }

    private static func hasPolarityLeak(sources: [NegationSpan], targets: [NegationSpan]) -> Bool {
        guard !sources.isEmpty, !targets.isEmpty else { return false }
        let uniqueTargets = deduplicatedByOverlapContent(targets)
        let allowEdit = canUseEditDistance(sources, uniqueTargets)
        let index = buildSpanContentIndex(uniqueTargets)
        return sources.contains {
            maxWeightedOverlap(of: $0, against: uniqueTargets, index: index, allowEdit: allowEdit) > 0
        }
    }

    private static func buildPositiveBaselines(from pairing: PairingResult, allowEdit: Bool) -> [PositiveBaseline] {
        var result: [PositiveBaseline] = []
        var indexByContent: [Set<String>: Int] = [:]
        for span in pairing.unpairedKept where indexByContent[span.overlapContentSet] == nil {
            indexByContent[span.overlapContentSet] = result.count
            result.append(PositiveBaseline(span: span, baseline: 0))
        }
        for pair in pairing.pairs where pair.kept.overlapContentSet != pair.candidate.overlapContentSet {
            let baseline = weightedOverlap(pair.kept, pair.candidate, allowEdit: allowEdit)
            if let idx = indexByContent[pair.kept.overlapContentSet] {
                result[idx].baseline = min(result[idx].baseline, baseline)
            } else {
                indexByContent[pair.kept.overlapContentSet] = result.count
                result.append(PositiveBaseline(span: pair.kept, baseline: baseline))
            }
        }
        return result
    }

    private static func hasReversePolaritySwap(
        candNeg: NegationSpan, keptPos: [PositiveBaseline], keptPosIndex: [String: [Int]], allowEdit: Bool
    ) -> Bool {
        let relevant = relevantSpanIndices(
            for: candNeg, totalCount: keptPos.count, index: keptPosIndex, fullScan: keptPos.count <= 32)
        return relevant.contains { idx in
            let score = weightedOverlap(keptPos[idx].span, candNeg, allowEdit: allowEdit)
            return score > keptPos[idx].baseline
        }
    }

    private static func hasMovedPrepositionNegation(
        keptSpans: [NegationSpan], candSpans: [NegationSpan]
    ) -> Bool {
        let keptPrep = keptSpans.filter { $0.startsWithPreposition && !$0.contentTokens.isEmpty }
        guard !keptPrep.isEmpty else { return false }
        let candPrep = candSpans.filter { $0.startsWithPreposition && !$0.contentTokens.isEmpty }
        let candPos = candSpans.filter { $0.markers.isEmpty && !$0.contentTokens.isEmpty }
        guard !candPos.isEmpty else { return false }
        let candPrepExact = Set(candPrep.flatMap { meaningfulPrepositionTokens(in: $0) })
        let candPrepPrefix = Set(candPrepExact.compactMap { $0.count >= 4 ? String($0.prefix(4)) : nil })
        let candPosExact = Set(candPos.flatMap { meaningfulPrepositionTokens(in: $0) })
        let candPosPrefix = Set(candPosExact.compactMap { $0.count >= 4 ? String($0.prefix(4)) : nil })
        let allowEdit = candPrepExact.count + candPosExact.count <= maxEditDistanceTokenBudget
        for span in keptPrep {
            let tokens = meaningfulPrepositionTokens(in: span)
            let spanEdit = allowEdit && tokens.count <= maxEditDistanceSpanTokens
            let retainedInPrep = tokens.contains {
                tokenMatchesSet($0, exact: candPrepExact, prefix4: candPrepPrefix, allowEdit: spanEdit)
            }
            if retainedInPrep { continue }
            let movedToPos = tokens.contains {
                tokenMatchesSet($0, exact: candPosExact, prefix4: candPosPrefix, allowEdit: spanEdit)
            }
            if movedToPos { return true }
        }
        return false
    }

    private static func meaningfulPrepositionTokens(in span: NegationSpan) -> Set<String> {
        let filtered = span.contentSet.filter { !prepositionStopwords.contains($0) }
        return filtered.isEmpty ? span.contentSet : filtered
    }

    // MARK: - 1-to-1 span pairing and weighted overlap

    private static func pairContentSpans(
        kept: [NegationSpan], candidate: [NegationSpan], pairLeftovers: Bool
    ) -> PairingResult {
        guard !kept.isEmpty && !candidate.isEmpty else {
            return PairingResult(pairs: [], unpairedKept: kept, unpairedCand: candidate)
        }
        var keptGroups = groupSpans(kept)
        var candGroups = groupSpans(candidate)
        var pairs = pairExactContentGroups(&keptGroups, &candGroups)
        let openKept = keptGroups.indices.filter { keptGroups[$0].remaining > 0 }
        let openCand = candGroups.indices.filter { candGroups[$0].remaining > 0 }
        if !openKept.isEmpty && !openCand.isEmpty {
            let scored = scoreOpenGroupPairs(
                keptGroups: keptGroups, candGroups: candGroups, openKept: openKept, openCand: openCand)
            for item in scored where item.score > 0 {
                appendGroupPairs(from: &keptGroups[item.keptIdx], to: &candGroups[item.candIdx], into: &pairs)
            }
            if pairLeftovers {
                pairLeftoverGroups(&keptGroups, &candGroups, openKept: openKept, openCand: openCand, into: &pairs)
            }
        }
        let unpairedKept = expandRemaining(keptGroups)
        let unpairedCand = expandRemaining(candGroups)
        return PairingResult(pairs: pairs, unpairedKept: unpairedKept, unpairedCand: unpairedCand)
    }

    private static func pairExactContentGroups(
        _ keptGroups: inout [SpanGroup], _ candGroups: inout [SpanGroup]
    ) -> [PairedSpans] {
        var candByContent: [Set<String>: [Int]] = [:]
        for (idx, group) in candGroups.enumerated() {
            candByContent[group.sample.overlapContentSet, default: []].append(idx)
        }
        var pairs: [PairedSpans] = []
        for kIdx in keptGroups.indices {
            guard let matchingCand = candByContent[keptGroups[kIdx].sample.overlapContentSet] else { continue }
            for cIdx in matchingCand where keptGroups[kIdx].remaining > 0 && candGroups[cIdx].remaining > 0 {
                appendGroupPairs(from: &keptGroups[kIdx], to: &candGroups[cIdx], into: &pairs)
            }
        }
        return pairs
    }

    private static func scoreOpenGroupPairs(
        keptGroups: [SpanGroup], candGroups: [SpanGroup], openKept: [Int], openCand: [Int]
    ) -> [ScoredGroupPair] {
        let keptSamples = openKept.map { keptGroups[$0].sample }
        let candSpans = openCand.map { candGroups[$0].sample }
        let allowEdit = canUseEditDistance(keptSamples, candSpans)
        let candIndex = buildSpanContentIndex(candSpans)
        var scored: [ScoredGroupPair] = []
        for kIdx in openKept {
            let localTargets = relevantSpanIndices(
                for: keptGroups[kIdx].sample, totalCount: candSpans.count,
                index: candIndex, fullScan: candSpans.count <= 32)
            for localIdx in localTargets {
                let cIdx = openCand[localIdx]
                let score = weightedOverlap(keptGroups[kIdx].sample, candGroups[cIdx].sample, allowEdit: allowEdit)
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

    private static func expandRemaining(_ groups: [SpanGroup]) -> [NegationSpan] {
        var result: [NegationSpan] = []
        for group in groups where group.remaining > 0 {
            for _ in 0..<group.remaining { result.append(group.sample) }
        }
        return result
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

    private static func canUseEditDistance(_ lhs: [NegationSpan], _ rhs: [NegationSpan]) -> Bool {
        let lhsTotal = lhs.reduce(0) { $0 + $1.overlapContentSet.count }
        let rhsTotal = rhs.reduce(0) { $0 + $1.overlapContentSet.count }
        return lhsTotal + rhsTotal <= maxEditDistanceTokenBudget
    }

    private static func deduplicatedByOverlapContent(_ spans: [NegationSpan]) -> [NegationSpan] {
        var seen: Set<Set<String>> = []
        return spans.filter { seen.insert($0.overlapContentSet).inserted }
    }

    private static func buildSpanContentIndex(_ spans: [NegationSpan]) -> [String: [Int]] {
        var index: [String: [Int]] = [:]
        for (idx, span) in spans.enumerated() {
            for token in span.overlapContentSet { index[token, default: []].append(idx) }
            for prefix in span.overlapPrefix4Set { index["#" + prefix, default: []].append(idx) }
        }
        return index
    }

    private static func relevantSpanIndices(
        for span: NegationSpan, totalCount: Int, index: [String: [Int]], fullScan: Bool
    ) -> [Int] {
        if fullScan { return Array(0..<totalCount) }
        var seen: Set<Int> = []
        for token in span.overlapContentSet {
            if let list = index[token], list.count <= maxPostingListForSearch { seen.formUnion(list) }
        }
        for prefix in span.overlapPrefix4Set {
            if let list = index["#" + prefix], list.count <= maxPostingListForSearch { seen.formUnion(list) }
        }
        return Array(seen)
    }

    private static func maxWeightedOverlap(
        of span: NegationSpan, against targets: [NegationSpan],
        index: [String: [Int]], allowEdit: Bool
    ) -> Int {
        let indices = relevantSpanIndices(
            for: span, totalCount: targets.count, index: index, fullScan: targets.count <= 32)
        var best = 0
        for idx in indices {
            let score = weightedOverlap(span, targets[idx], allowEdit: allowEdit)
            if score > best { best = score }
        }
        return best
    }

    /// Exact token matches score 2 and fuzzy (prefix4/edit-1) matches score 1 so exact clauses beat near-names.
    private static func weightedOverlap(_ lhs: NegationSpan, _ rhs: NegationSpan, allowEdit: Bool) -> Int {
        let useEdit = allowEdit
            && lhs.overlapContentSet.count <= maxEditDistanceSpanTokens
            && rhs.overlapContentSet.count <= maxEditDistanceSpanTokens
        var score = 0
        for token in lhs.overlapContentSet {
            if rhs.overlapContentSet.contains(token) {
                score += 2
            } else if token.count >= 4 {
                if rhs.overlapPrefix4Set.contains(String(token.prefix(4))) {
                    score += 1
                } else if useEdit && rhs.overlapContentSet.contains(where: { other in
                    other.count >= 4 && abs(other.count - token.count) <= 1
                        && DictationVocabularyNormalizer.damerauLevenshteinDistance(token, other, limit: 1) <= 1
                }) {
                    score += 1
                }
            }
        }
        return score
    }
}
