import Foundation

extension DictationPolishFidelity {
    private static let negations: Set<String> = [
        "no", "not", "never", "none", "nobody", "nothing", "neither", "nor", "without", "cannot",
        "nunca", "jam\u{E1}s", "nada", "nadie", "ninguno", "ninguna", "ning\u{FA}n", "tampoco", "ni", "sin"
    ]
    private static let apostrophelessNegations: Set<String> = [
        "aint", "arent", "couldnt", "darent", "didnt", "doesnt", "dont", "hadnt", "hasnt", "havent",
        "isnt", "maynt", "mightnt", "mustnt", "neednt", "oughtnt", "shant", "shouldnt", "wasnt",
        "werent", "wouldnt"
    ]
    private static let slangNegations: [String: String] = ["idk": "not", "nah": "no", "nope": "no"]
    private static let unaccentedSpanishNegations: [String: String] = [
        "jamas": "jam\u{E1}s", "ningun": "ning\u{FA}n"
    ]
    static let negativeConjunctions: Set<String> = ["ni", "nor"]
    static let nonCollapsibleMarkers: Set<String> = ["without", "nor", "sin", "ni"]
    private static let englishNegativePronouns: Set<String> = ["nothing", "nobody", "none", "neither"]
    private static let englishConcordPrimaries: Set<String> = ["never", "nobody", "nothing", "none"]
    private static let spanishNWords: Set<String> = [
        "nada", "nadie", "ninguno", "ninguna", "ning\u{FA}n", "nunca", "jam\u{E1}s", "tampoco"
    ]
    private static let spanishProtectedNWords: Set<String> = ["nadie", "nada", "ninguno", "ninguna"]
    private static let noTermStopwords: Set<String> = [
        "es", "is", "us", "as", "te", "me", "se", "le", "de", "la",
        "el", "lo", "va", "he", "we", "be", "to", "do", "in", "on"
    ]
    /// "no. JS" is a pause artifact only where "no" cannot negate: after a preposition or article.
    private static let pauseArtifactPredecessors: Set<String> = [
        "with", "using", "use", "in", "on", "of", "for", "via", "from", "the", "a", "an",
        "con", "en", "de", "del", "para", "por", "usando", "usa", "usar", "sobre", "desde",
        "el", "la", "los", "las", "un", "una"
    ]
    private static let ambiguousDisqualifiers: Set<String> = [
        "his", "her", "their", "my", "our", "your", "its", "the", "a", "an", "in", "of"
    ]
    private static let ambiguousSpecs: [AmbiguousSpec] = [
        AmbiguousSpec(bare: "cant", replacement: "can't", singleContracted: ["can't", "cannot"], splitPositive: "can"),
        AmbiguousSpec(bare: "wont", replacement: "won't", singleContracted: ["won't"], splitPositive: "will")
    ]

    private struct AmbiguousSpec: Sendable {
        let bare: String
        let replacement: String
        let singleContracted: Set<String>
        let splitPositive: String
    }

    struct IndexedToken: Sendable {
        let text: String
        let range: Range<String.Index>
        let precededByWhitespaceOnly: Bool
    }

    private struct NeighborOccurrence: Sendable {
        let range: Range<String.Index>
        let prev: String?
        let next: String?
    }

    private struct CandidateFalseStartIndex: Sendable {
        let words: Set<String>
        let adjacentWordPairs: Set<String>
        let markers: Set<String>
        let adjacentMarkerPairs: Set<String>
    }

    /// "ni" and "nor" count once, because "ni pan ni agua" and "pan ni agua" negate the same.
    static func negationMarkers(in text: String) -> [String] {
        var seenConjunctions: Set<String> = []
        return words(in: text.precomposedStringWithCanonicalMapping)
            .compactMap(negationMarker)
            .filter { marker in
                !negativeConjunctions.contains(marker) || seenConjunctions.insert(marker).inserted
            }
    }

    static func negationMarker(for word: String) -> String? {
        let trimmed: String
        if word.first == "'" || word.last == "'" {
            var slice = word[...]
            while slice.first == "'" { slice = slice.dropFirst() }
            while slice.last == "'" { slice = slice.dropLast() }
            trimmed = String(slice)
        } else {
            trimmed = word
        }
        if trimmed.hasSuffix("n't") || trimmed == "cannot" || apostrophelessNegations.contains(trimmed) {
            return "not"
        }
        if let mapped = slangNegations[trimmed] ?? unaccentedSpanishNegations[trimmed] {
            return mapped
        }
        return negations.contains(trimmed) ? trimmed : nil
    }

    static func negationsMatch(
        proseOriginal: String, proseCandidate: String, protectedTerms: [String], allowsRestructuring: Bool
    ) -> Bool {
        let (normalizedOriginal, flippedAmbiguous) = resolvingAmbiguousNegations(
            in: proseOriginal, candidate: proseCandidate)
        guard !flippedAmbiguous else { return false }
        let before = negationMarkers(in: normalizedOriginal)
        let after = negationMarkers(in: proseCandidate)
        // Candidate must never invent a negation, and must keep every one the speaker still means.
        guard multisetContains(before, sub: after) else { return false }
        if before.count == after.count {
            return !hasMovedNegation(
                original: normalizedOriginal, candidate: proseCandidate, allowsRestructuring: allowsRestructuring)
        }
        var kept = normalizedOriginal
        // In order, so each clause is compared with what replaced it. The cues after it never move from the end.
        for later in selfCorrectionCueRanges(in: kept).indices.reversed() {
            let cue = selfCorrectionCueRanges(in: kept).suffix(later + 1).first
            if let cue, let clause = restatedNegationRange(before: cue, in: kept) {
                kept.replaceSubrange(clause, with: " ")
            }
        }
        kept = strippingSafeNegationArtifacts(from: kept, candidate: proseCandidate, protectedTerms: protectedTerms)
        kept = collapsingNegatedFalseStarts(in: kept, candidate: proseCandidate)
        if multisetContains(after, sub: negationMarkers(in: kept)) {
            return !hasMovedNegation(
                original: kept, candidate: proseCandidate, allowsRestructuring: allowsRestructuring)
        }
        return concordNegationsMatch(
            kept: kept, candidate: proseCandidate, allowsRestructuring: allowsRestructuring)
    }

    // MARK: - Ambiguous "cant" / "wont" resolution

    private static func resolvingAmbiguousNegations(
        in original: String, candidate: String
    ) -> (normalizedOriginal: String, flippedAmbiguousNegation: Bool) {
        let normOrig = normalizeForMatching(original)
        guard normOrig.range(of: "cant", options: .caseInsensitive) != nil
            || normOrig.range(of: "wont", options: .caseInsensitive) != nil else {
            return (normOrig, false)
        }
        let normCand = normalizeForMatching(candidate)
        let origTokens = indexedTokens(in: normOrig)
        let candTokens = indexedTokens(in: normCand)
        var replacements: [(Range<String.Index>, String)] = []
        for spec in ambiguousSpecs {
            let origEligible = eligibleBareOccurrences(of: spec.bare, in: origTokens)
            guard !origEligible.isEmpty else { continue }
            let candEligible = eligibleBareOccurrences(of: spec.bare, in: candTokens)
            let consumed = subtractExisting(from: origEligible, existing: candEligible, dropUnmatchedCount: true)
            guard !consumed.isEmpty else { continue }
            let origContracted = contractedOccurrences(of: spec, in: origTokens)
            let candContracted = contractedOccurrences(of: spec, in: candTokens)
            let introducedContracted = subtractExisting(
                from: candContracted, existing: origContracted, dropUnmatchedCount: true)
            let (matched, unmatched) = matchConsumedAmbiguous(
                consumed, against: introducedContracted, replacement: spec.replacement)
            replacements.append(contentsOf: matched)
            if !unmatched.isEmpty {
                let origPositive = positiveOccurrences(of: spec.splitPositive, in: origTokens)
                let candPositive = positiveOccurrences(of: spec.splitPositive, in: candTokens)
                let introducedPositive = subtractExisting(
                    from: candPositive, existing: origPositive, dropUnmatchedCount: false)
                if hasNeighborOverlap(unmatched, with: introducedPositive) {
                    return (normOrig, true)
                }
            }
        }
        guard !replacements.isEmpty else { return (normOrig, false) }
        var updated = normOrig
        for (range, text) in replacements.sorted(by: { $0.0.lowerBound > $1.0.lowerBound }) {
            updated.replaceSubrange(range, with: text)
        }
        return (updated, false)
    }

    private static func eligibleBareOccurrences(of bare: String, in tokens: [IndexedToken]) -> [NeighborOccurrence] {
        var result: [NeighborOccurrence] = []
        for index in tokens.indices where tokens[index].text == bare {
            let disqualified = tokens[index].precededByWhitespaceOnly
                && index > 0 && ambiguousDisqualifiers.contains(tokens[index - 1].text)
            guard !disqualified else { continue }
            let prev = index > 0 ? tokens[index - 1].text : nil
            let next = index + 1 < tokens.count ? tokens[index + 1].text : nil
            result.append(NeighborOccurrence(range: tokens[index].range, prev: prev, next: next))
        }
        return result
    }

    private static func contractedOccurrences(
        of spec: AmbiguousSpec, in tokens: [IndexedToken]
    ) -> [NeighborOccurrence] {
        var result: [NeighborOccurrence] = []
        for index in tokens.indices {
            if spec.singleContracted.contains(tokens[index].text) {
                let prev = index > 0 ? tokens[index - 1].text : nil
                let next = index + 1 < tokens.count ? tokens[index + 1].text : nil
                result.append(NeighborOccurrence(range: tokens[index].range, prev: prev, next: next))
            } else if tokens[index].text == spec.splitPositive,
                      index + 1 < tokens.count,
                      tokens[index + 1].text == "not",
                      tokens[index + 1].precededByWhitespaceOnly {
                let prev = index > 0 ? tokens[index - 1].text : nil
                let next = index + 2 < tokens.count ? tokens[index + 2].text : nil
                let span = tokens[index].range.lowerBound..<tokens[index + 1].range.upperBound
                result.append(NeighborOccurrence(range: span, prev: prev, next: next))
            }
        }
        return result
    }

    private static func positiveOccurrences(of word: String, in tokens: [IndexedToken]) -> [NeighborOccurrence] {
        var result: [NeighborOccurrence] = []
        for index in tokens.indices {
            let text = tokens[index].text
            if text == word {
                let followedByNot = index + 1 < tokens.count
                    && tokens[index + 1].text == "not"
                    && tokens[index + 1].precededByWhitespaceOnly
                guard !followedByNot else { continue }
                let prev = index > 0 ? tokens[index - 1].text : nil
                let next = index + 1 < tokens.count ? tokens[index + 1].text : nil
                result.append(NeighborOccurrence(range: tokens[index].range, prev: prev, next: next))
            } else if word == "will", text.hasSuffix("'ll"), text.count > 3 {
                let subject = String(text.dropLast(3))
                let next = index + 1 < tokens.count ? tokens[index + 1].text : nil
                result.append(NeighborOccurrence(range: tokens[index].range, prev: subject, next: next))
            }
        }
        return result
    }

    private static func subtractExisting(
        from pool: [NeighborOccurrence], existing: [NeighborOccurrence], dropUnmatchedCount: Bool
    ) -> [NeighborOccurrence] {
        guard !existing.isEmpty else { return pool }
        if dropUnmatchedCount && pool.count <= existing.count { return [] }
        var used = Array(repeating: false, count: pool.count)
        var byPrev: [String: [Int]] = [:]
        var byNext: [String: [Int]] = [:]
        for (idx, occ) in pool.enumerated() {
            if let prev = occ.prev { byPrev[prev, default: []].append(idx) }
            if let next = occ.next { byNext[next, default: []].append(idx) }
        }
        var prevCursor: [String: Int] = [:]
        var nextCursor: [String: Int] = [:]
        var removed = 0
        for item in existing {
            let match = popUnused(for: item.prev, in: byPrev, cursors: &prevCursor, used: used)
                ?? popUnused(for: item.next, in: byNext, cursors: &nextCursor, used: used)
            if let idx = match {
                used[idx] = true
                removed += 1
            }
        }
        var remaining = dropUnmatchedCount ? max(0, existing.count - removed) : 0
        var result: [NeighborOccurrence] = []
        for (idx, occ) in pool.enumerated() where !used[idx] {
            if remaining > 0 {
                remaining -= 1
            } else {
                result.append(occ)
            }
        }
        return result
    }

    private static func matchConsumedAmbiguous(
        _ consumed: [NeighborOccurrence], against introduced: [NeighborOccurrence], replacement: String
    ) -> ([(Range<String.Index>, String)], [NeighborOccurrence]) {
        guard !introduced.isEmpty else { return ([], consumed) }
        var used = Array(repeating: false, count: introduced.count)
        var byPrev: [String: [Int]] = [:]
        var byNext: [String: [Int]] = [:]
        for (idx, occ) in introduced.enumerated() {
            if let prev = occ.prev { byPrev[prev, default: []].append(idx) }
            if let next = occ.next { byNext[next, default: []].append(idx) }
        }
        var prevCursor: [String: Int] = [:]
        var nextCursor: [String: Int] = [:]
        var matched: [(Range<String.Index>, String)] = []
        var unmatched: [NeighborOccurrence] = []
        for occ in consumed {
            let hit = popUnused(for: occ.prev, in: byPrev, cursors: &prevCursor, used: used)
                ?? popUnused(for: occ.next, in: byNext, cursors: &nextCursor, used: used)
            if let idx = hit {
                used[idx] = true
                matched.append((occ.range, replacement))
            } else {
                unmatched.append(occ)
            }
        }
        return (matched, unmatched)
    }

    private static func hasNeighborOverlap(
        _ consumed: [NeighborOccurrence], with introduced: [NeighborOccurrence]
    ) -> Bool {
        guard !introduced.isEmpty else { return false }
        let prevs = Set(introduced.compactMap(\.prev))
        let nexts = Set(introduced.compactMap(\.next))
        let prevPrefixes = Set(prevs.compactMap { $0.count >= 4 ? String($0.prefix(4)) : nil })
        let nextPrefixes = Set(nexts.compactMap { $0.count >= 4 ? String($0.prefix(4)) : nil })
        let allowEdit = consumed.count <= 32 && introduced.count <= 32
        return consumed.contains { occ in
            let prevMatches = occ.prev.map {
                tokenMatchesSet($0, exact: prevs, prefix4: prevPrefixes, allowEdit: allowEdit)
            } == true
            let nextMatches = occ.next.map {
                tokenMatchesSet($0, exact: nexts, prefix4: nextPrefixes, allowEdit: allowEdit)
            } == true
            return prevMatches || nextMatches
        }
    }

    private static func popUnused(
        for key: String?, in map: [String: [Int]], cursors: inout [String: Int], used: [Bool]
    ) -> Int? {
        guard let key, let list = map[key] else { return nil }
        var cursor = cursors[key] ?? 0
        while cursor < list.count {
            let idx = list[cursor]
            cursor += 1
            if !used[idx] {
                cursors[key] = cursor
                return idx
            }
        }
        cursors[key] = cursor
        return nil
    }

    // MARK: - Self-corrections, No* artifacts, and false starts

    /// The clause a self-correction discards and its cue, when the replacement negates the same words again
    /// or opens with the only negation of the clause.
    private static func restatedNegationRange(
        before cue: Range<String.Index>, in text: String
    ) -> Range<String.Index>? {
        let start = DictationCleanCommands.startOfPrecedingClause(before: cue.lowerBound, in: text)
        let replacementStart = text[cue.upperBound...].firstIndex { $0.isLetter || $0.isNumber } ?? text.endIndex
        let replacementEnd = DictationCleanCommands.endOfPostClause(from: replacementStart, in: text)
        let discarded = strippingSelfCorrectionCues(from: String(text[start..<cue.lowerBound]))
        let replacement = String(text[replacementStart..<replacementEnd])
        let isRestated = multisetContains(negatedWords(in: replacement), sub: negatedWords(in: discarded))
            || negationMarkers(in: discarded) == words(in: replacement).prefix(1).map { negationMarker(for: $0) }
        return isRestated ? start..<cue.upperBound : nil
    }

    /// Each negation with the word after it: "no canceles".
    private static func negatedWords(in text: String) -> [String] {
        let words = words(in: text)
        return zip(words, words.dropFirst() + [""]).compactMap { word, next in
            negationMarker(for: word).map { $0 + " " + next }
        }
    }

    /// "I don't, I don't think so" negates once. In "no, no canceles" the first "no" may be an answer,
    /// so a lone negation before a word collapses only when the candidate still negates that word.
    private static func collapsingNegatedFalseStarts(in text: String, candidate: String) -> String {
        let candidate = normalizeForMatching(candidate)
        let candIndex = buildFalseStartIndex(for: indexedTokens(in: candidate))
        var collapsed = normalizeForMatching(text)
        let pattern = #"(?<![\p{L}\p{N}'])((?:[\p{L}']++[ \t]+){0,7}[\p{L}']++)"#
            + #"(?:(?:[ \t,;\x{2026}\x{2013}\x{2014}-]|\.{2,}+)++\1)+(?![\p{L}\p{N}'])"#
            + #"(?:[ \t]+[^\p{L}\p{N}\s,;.:!?\x{2026}\x{2013}\x{2014}-]*([\p{L}\p{N}]+))?"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
        let matches = regex.matches(in: collapsed, range: NSRange(collapsed.startIndex..., in: collapsed))
        for match in matches.reversed() {
            guard let full = Range(match.range, in: collapsed),
                  let start = Range(match.range(at: 1), in: collapsed) else { continue }
            let phrase = String(collapsed[start])
            let phraseWords = words(in: phrase)
            guard !phraseWords.compactMap(negationMarker).isEmpty else { continue }
            let nextWord = Range(match.range(at: 2), in: collapsed).map { String(collapsed[$0]) }
            let nextSuffix = nextWord.map { " " + $0 } ?? ""
            if phraseWords.count == 1,
               !matchesSingleWordFalseStart(word: phraseWords[0], nextWord: nextWord, in: candIndex) {
                continue
            }
            collapsed.replaceSubrange(full, with: phrase + nextSuffix)
        }
        return collapsed
    }

    private static func buildFalseStartIndex(for tokens: [IndexedToken]) -> CandidateFalseStartIndex {
        var exactWords: Set<String> = []
        var adjacentWordPairs: Set<String> = []
        var markers: Set<String> = []
        var adjacentMarkerPairs: Set<String> = []
        for idx in tokens.indices {
            let word = tokens[idx].text
            exactWords.insert(word)
            let marker = negationMarker(for: word)
            if let marker { markers.insert(marker) }
            if idx + 1 < tokens.count && tokens[idx + 1].precededByWhitespaceOnly {
                let next = tokens[idx + 1].text
                adjacentWordPairs.insert(word + " " + next)
                if let marker { adjacentMarkerPairs.insert(marker + " " + next) }
            }
        }
        return CandidateFalseStartIndex(
            words: exactWords, adjacentWordPairs: adjacentWordPairs,
            markers: markers, adjacentMarkerPairs: adjacentMarkerPairs)
    }

    private static func matchesSingleWordFalseStart(
        word: String, nextWord: String?, in index: CandidateFalseStartIndex
    ) -> Bool {
        if let nextWord {
            let nextLower = nextWord.lowercased()
            if index.adjacentWordPairs.contains(word + " " + nextLower) { return true }
            let isSpellingChange = apostrophelessNegations.contains(word)
                || slangNegations[word] != nil || unaccentedSpanishNegations[word] != nil
            guard isSpellingChange, let marker = negationMarker(for: word) else { return false }
            return index.adjacentMarkerPairs.contains(marker + " " + nextLower)
        }
        if index.words.contains(word) { return true }
        let isSpellingChange = apostrophelessNegations.contains(word)
            || slangNegations[word] != nil || unaccentedSpanishNegations[word] != nil
        guard isSpellingChange, let marker = negationMarker(for: word) else { return false }
        return index.markers.contains(marker)
    }

    /// Removes negation words that belong strictly to a clause-delimited self-correction cue
    /// or to a phonetic "no <frag>" mishearing resolved into a newly introduced `No*` vocabulary term.
    private static func strippingSafeNegationArtifacts(
        from original: String, candidate: String, protectedTerms: [String]
    ) -> String {
        var cleaned = strippingSelfCorrectionCues(from: original.precomposedStringWithCanonicalMapping)
        var termBudgets: [(term: String, remaining: Int)] = []
        for term in protectedTerms {
            let folded = term.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            guard folded.hasPrefix("no"), folded.count >= 4,
                  !containsWord(term, in: original, caseSensitive: false) else { continue }
            let introducedCount = wordMatchCount(term, in: candidate, caseSensitive: true)
            if introducedCount > 0 { termBudgets.append((term, introducedCount)) }
        }
        guard !termBudgets.isEmpty,
              let regex = try? NSRegularExpression(
                pattern: #"(?<![\p{L}\p{N}])no([.,]?)\s+([\p{L}\p{N}]+)(?![\p{L}\p{N}])"#,
                options: [.caseInsensitive]) else { return cleaned }
        let matches = regex.matches(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned))
        for match in matches.reversed() {
            guard let full = Range(match.range, in: cleaned),
                  let second = Range(match.range(at: 2), in: cleaned) else { continue }
            if match.range(at: 1).length > 0,
               !pauseArtifactPredecessors.contains(word(before: full.lowerBound, in: cleaned)) {
                continue
            }
            let fragment = cleaned[second].lowercased()
            if let index = termBudgets.firstIndex(where: {
                $0.remaining > 0 && matchesNoTermTail(fragment: fragment, term: $0.term)
            }) {
                termBudgets[index].remaining -= 1
                cleaned.replaceSubrange(full, with: " ")
            }
        }
        return cleaned
    }

    private static func word(before index: String.Index, in text: String) -> String {
        let prefix = text[..<index]
        guard let range = prefix.range(of: #"\p{L}+[ \t]+$"#, options: .regularExpression) else { return "" }
        return prefix[range].trimmingCharacters(in: .whitespaces).lowercased()
    }

    private static func matchesNoTermTail(fragment: String, term: String) -> Bool {
        guard !noTermStopwords.contains(fragment) else { return false }
        let folded = term.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let parts = folded.split { !($0.isLetter || $0.isNumber) }.map(String.init)
        if parts.count >= 2, let tail = parts.last, tail.count >= 2 {
            if fragment == tail || isShortPhoneticTailMatch(fragment: fragment, tail: tail) {
                return true
            }
            if tail.count >= 4,
               DictationVocabularyNormalizer.damerauLevenshteinDistance(fragment, tail, limit: 1) <= 1 {
                return true
            }
        }
        let remainder = String(folded.dropFirst(2))
        guard remainder.count >= 2 else { return false }
        if fragment == remainder { return true }
        return remainder.count >= 4
            && DictationVocabularyNormalizer.damerauLevenshteinDistance(fragment, remainder, limit: 1) <= 1
    }

    /// Allows Spanish/English phonetic j/g swap on short tails (e.g. "gs" for "js" in Node.js)
    /// without opening distance-1 matching to unrelated 2-letter words like "es" or "te".
    private static func isShortPhoneticTailMatch(fragment: String, tail: String) -> Bool {
        guard fragment.count == tail.count, fragment.count >= 2,
              let fFirst = fragment.first, let tFirst = tail.first,
              fragment.dropFirst() == tail.dropFirst() else { return false }
        return (fFirst == "g" && tFirst == "j") || (fFirst == "j" && tFirst == "g")
    }

    // MARK: - Strict negative concord

    static func isValidConcordReduction(from kept: NegationSpan, to candidate: NegationSpan) -> Bool {
        var remaining = kept.markers
        var candMarkers = candidate.markers.map(\.marker)
        guard !candMarkers.isEmpty, multisetContains(remaining.map(\.marker), sub: candMarkers) else { return false }
        if remaining.count == candMarkers.count { return true }
        guard !kept.startsWithPreposition,
              !remaining.contains(where: { nonCollapsibleMarkers.contains($0.marker) }) else { return false }
        if remaining.first?.isLeadingSlangNo == true {
            let keptNoCount = remaining.count { $0.marker == "no" }
            let candNoCount = candMarkers.count { $0 == "no" }
            if candNoCount < keptNoCount {
                remaining.removeFirst()
                if remaining.map(\.marker) == candMarkers { return true }
            } else if candMarkers.first == "no" {
                remaining.removeFirst()
                candMarkers.removeFirst()
                guard !candMarkers.isEmpty else { return false }
                if remaining.map(\.marker) == candMarkers { return true }
            }
        }
        return isValidEnglishConcord(
            from: remaining, keptTokens: kept.tokens, to: candMarkers, candTokens: candidate.tokens)
            || isValidSpanishConcord(from: remaining, to: candMarkers)
    }

    private static func isValidEnglishConcord(
        from remaining: [SpanMarker], keptTokens: [String], to cand: [String], candTokens: [String]
    ) -> Bool {
        guard remaining.count >= 2, !cand.isEmpty,
              multisetContains(remaining.map(\.marker), sub: cand),
              !remaining.contains(where: { nonCollapsibleMarkers.contains($0.marker) }) else { return false }
        let followers = remaining.dropFirst()
        guard followers.allSatisfy(isEnglishConcordFollower) else { return false }
        let origNever = remaining.count { $0.marker == "never" }
        let candNever = cand.count { $0 == "never" }
        if remaining[0].marker == "not" {
            if !cand.contains("not") {
                return followers.allSatisfy(isEnglishSoleSurvivor) && cand.count == followers.count
            }
            guard candNever == origNever else { return false }
            return droppedEnglishPronounsHaveNPI(
                from: remaining, to: cand, keptTokens: keptTokens, candTokens: candTokens)
        }
        guard englishConcordPrimaries.contains(remaining[0].marker),
              cand.contains(remaining[0].marker), candNever == origNever else { return false }
        return droppedEnglishPronounsHaveNPI(from: remaining, to: cand, keptTokens: keptTokens, candTokens: candTokens)
    }

    /// Dropping an English negative pronoun ("nothing", "nobody", "none", "neither", "no one") while
    /// keeping the primary negation requires an introduced NPI so run-on second clauses cannot drop.
    private static func droppedEnglishPronounsHaveNPI(
        from remaining: [SpanMarker], to cand: [String], keptTokens: [String], candTokens: [String]
    ) -> Bool {
        var candCounts: [String: Int] = [:]
        for marker in cand { candCounts[marker, default: 0] += 1 }
        var dropped: [SpanMarker] = []
        for marker in remaining {
            if let count = candCounts[marker.marker], count > 0 {
                candCounts[marker.marker] = count - 1
            } else {
                dropped.append(marker)
            }
        }
        var npiSupply: [String: Int] = [:]
        for tok in candTokens { npiSupply[tok, default: 0] += 1 }
        for tok in keptTokens { npiSupply[tok] = max(0, (npiSupply[tok] ?? 0) - 1) }
        for item in dropped {
            guard let accepted = requiredNPIs(for: item) else { continue }
            guard let matched = accepted.first(where: { (npiSupply[$0] ?? 0) > 0 }) else { return false }
            npiSupply[matched, default: 0] -= 1
        }
        return true
    }

    private static func requiredNPIs(for marker: SpanMarker) -> [String]? {
        if marker.isNoOne { return ["anyone", "anybody"] }
        switch marker.marker {
        case "nothing": return ["anything", "any"]
        case "nobody": return ["anybody", "anyone"]
        case "none": return ["any", "anything", "anyone", "anybody"]
        case "neither": return ["either"]
        default: return nil
        }
    }

    private static func isEnglishConcordFollower(_ marker: SpanMarker) -> Bool {
        englishNegativePronouns.contains(marker.marker) || marker.marker == "never" || marker.isDeterminerNo
    }

    private static func isEnglishSoleSurvivor(_ marker: SpanMarker) -> Bool {
        englishNegativePronouns.contains(marker.marker) || marker.marker == "never" || marker.isNoOne
    }

    private static func isValidSpanishConcord(from remaining: [SpanMarker], to cand: [String]) -> Bool {
        guard remaining.count >= 2, !cand.isEmpty,
              multisetContains(remaining.map(\.marker), sub: cand) else { return false }
        let allNWords = remaining.allSatisfy { spanishNWords.contains($0.marker) }
        let expletiveNoPlusNWords = remaining[0].marker == "no"
            && remaining.dropFirst().allSatisfy { spanishNWords.contains($0.marker) }
        guard allNWords || expletiveNoPlusNWords else { return false }
        for word in spanishProtectedNWords {
            let origCount = remaining.count { $0.marker == word }
            guard cand.count(where: { $0 == word }) == origCount else { return false }
        }
        let origNunca = remaining.count { $0.marker == "nunca" }
        let origJamas = remaining.count { $0.marker == "jam\u{E1}s" }
        let droppedNunca = origNunca - cand.count { $0 == "nunca" }
        let droppedJamas = origJamas - cand.count { $0 == "jam\u{E1}s" }
        if droppedNunca == 0 && droppedJamas == 0 { return true }
        return origNunca >= 1 && origJamas >= 1
            && (droppedNunca + droppedJamas) <= min(origNunca, origJamas)
            && (cand.count { $0 == "nunca" || $0 == "jam\u{E1}s" }) >= max(origNunca, origJamas)
    }

    // MARK: - Shared text and token similarity helpers

    static func tokenMatchesSet(
        _ token: String, exact: Set<String>, prefix4: Set<String>, allowEdit: Bool
    ) -> Bool {
        if exact.contains(token) { return true }
        guard token.count >= 4 else { return false }
        if prefix4.contains(String(token.prefix(4))) { return true }
        guard allowEdit else { return false }
        return exact.contains { other in
            other.count >= 4 && abs(other.count - token.count) <= 1
                && DictationVocabularyNormalizer.damerauLevenshteinDistance(token, other, limit: 1) <= 1
        }
    }

    static func contentTokensMatch(_ lhs: String, _ rhs: String, allowEditDistance: Bool) -> Bool {
        if lhs == rhs { return true }
        guard lhs.count >= 4 && rhs.count >= 4 else { return false }
        if lhs.prefix(4) == rhs.prefix(4) { return true }
        guard allowEditDistance, abs(lhs.count - rhs.count) <= 1 else { return false }
        return DictationVocabularyNormalizer.damerauLevenshteinDistance(lhs, rhs, limit: 1) <= 1
    }

    static func normalizeForMatching(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.replacingOccurrences(of: "\u{2019}", with: "'")
    }

    static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "'"
    }

    static func indexedTokens(in text: String) -> [IndexedToken] {
        var tokens: [IndexedToken] = []
        var index = text.startIndex
        while index < text.endIndex {
            while index < text.endIndex && !isWordCharacter(text[index]) {
                index = text.index(after: index)
            }
            guard index < text.endIndex else { break }
            let start = index
            while index < text.endIndex && isWordCharacter(text[index]) {
                index = text.index(after: index)
            }
            let precededBySpace: Bool
            if let previous = tokens.last {
                let gap = text[previous.range.upperBound..<start]
                precededBySpace = !gap.isEmpty && gap.allSatisfy { $0 == " " || $0 == "\t" }
            } else {
                precededBySpace = false
            }
            tokens.append(IndexedToken(
                text: text[start..<index].lowercased(),
                range: start..<index,
                precededByWhitespaceOnly: precededBySpace))
        }
        return tokens
    }
}
