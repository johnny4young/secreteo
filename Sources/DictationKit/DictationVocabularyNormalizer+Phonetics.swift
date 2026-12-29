import Foundation

extension DictationVocabularyNormalizer {
    /// True when a single-line replacement pair looks like a phonetic/accent correction
    /// rather than a snippet, abbreviation, secret, or prompt-injection sentence.
    public static func isLikelyAccentCorrection(trigger: String, replacement: String) -> Bool {
        let triggerWords = trigger.split(whereSeparator: \.isWhitespace)
        let replacementWords = replacement.split(whereSeparator: \.isWhitespace)
        guard !triggerWords.isEmpty, triggerWords.count <= 3,
              !replacementWords.isEmpty, replacementWords.count <= 3 else { return false }
        if looksLikeSecretOrNumericPII(trigger) || looksLikeSecretOrNumericPII(replacement) {
            return false
        }
        let foldedTrigger = splitAlphanumeric(trigger).map(fold).joined()
        let foldedReplacement = splitAlphanumeric(replacement).map(fold).joined()
        guard foldedTrigger.count >= 3, foldedReplacement.count >= 3,
              foldedTrigger != foldedReplacement else { return false }
        let minLen = min(foldedTrigger.count, foldedReplacement.count)
        let maxLen = max(foldedTrigger.count, foldedReplacement.count)
        guard minLen * 2 >= maxLen else { return false }
        let triggerKey = bilingualPhoneticKey(foldedTrigger)
        let replacementKey = bilingualPhoneticKey(foldedReplacement)
        guard phoneticInitialsCompatible(
            foldedTrigger, foldedReplacement, tokenKey: triggerKey, entryKey: replacementKey) else {
            return false
        }
        if sharedPrefixLength(foldedTrigger, foldedReplacement) >= 4 { return true }
        let charLimit = max(2, (maxLen + 1) / 2)
        let keyLimit = max(2, max(triggerKey.count, replacementKey.count) / 2)
        return damerauLevenshteinDistance(foldedTrigger, foldedReplacement, limit: charLimit) <= charLimit
            && damerauLevenshteinDistance(triggerKey, replacementKey, limit: keyLimit) <= keyLimit
    }

    /// Whether `term` is a name or a coined spelling that `trigger` sounds like as a whole: more than its case or
    /// accents changed, it is no other form of the same word, and no word of `trigger` is left over.
    /// One everyday word ("june", "cloud") also means itself in other dictations, so it never counts.
    static func isMisheardTerm(trigger: String, term: String, lexicon: DictationLexicon) -> Bool {
        let isWritten = (trigger + " " + term).split(whereSeparator: \.isWhitespace).allSatisfy { word in
            [word.first, word.last].allSatisfy { $0?.isLetter == true || $0?.isNumber == true }
        }
        guard isWritten, fold(trigger) != fold(term),
              isEligibleLearnedVocabularyTerm(term, trigger: trigger) else { return false }
        let words = splitAlphanumeric(trigger).map(fold)
        let heard = words.joined(), spelled = splitAlphanumeric(term).map(fold).joined()
        let isInflected = (heard.hasPrefix(spelled) || spelled.hasPrefix(heard))
            && (1...2).contains(abs(heard.count - spelled.count))
        let isEveryday = words.count == 1 && [heard, heard.capitalized].contains { word in
            lexicon.contains(word, false) == true || lexicon.contains(word, true) == true
        }
        guard !isInflected, !isEveryday else { return false }
        // A spoken command or a stray word beside the term: without it, the rest sounds closer.
        let distance = { damerauLevenshteinDistance($0, spelled, limit: max(heard.count, spelled.count)) }
        let whole = distance(heard)
        return words.indices.allSatisfy { index in
            var rest = words
            rest.remove(at: index)
            return distance(rest.joined()) >= whole
        }
    }

    /// Merges a learned replacement's canonical spelling into the stored comma-separated
    /// Personal Vocabulary when it is a safe, distinctive accent-correction term (never a
    /// snippet, abbreviation, plain prose word, numeric PII, or secret).
    /// Returns nil when the stored vocabulary does not change.
    public static func mergingLearnedTerm(
        trigger: String, replacement: String, into storedVocabulary: String
    ) -> String? {
        let trimmedTrigger = trigger.precomposedStringWithCanonicalMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmed = replacement.precomposedStringWithCanonicalMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard isEligibleLearnedVocabularyTerm(trimmed, trigger: trimmedTrigger) else { return nil }
        // Settings keeps "Peña" and "Pena" apart, so stored terms dedupe by case only.
        var result: [String] = []
        var seen = Set<String>()
        for term in parse(storedVocabulary) where seen.insert(term.lowercased()).inserted {
            result.append(term)
        }
        let key = fold(trimmed)
        if let existingIndex = result.firstIndex(where: { $0.lowercased() == trimmed.lowercased() })
            ?? result.firstIndex(where: { fold($0) == key }) {
            let existing = result[existingIndex]
            guard existing != trimmed else { return nil }
            // Never clobber an existing mixed-case brand spelling ("macOS", "iOS") with ALL-CAPS or TitleCase.
            if hasMixedBrandCase(existing), !hasMixedBrandCase(trimmed) { return nil }
            result[existingIndex] = trimmed
        } else {
            guard result.count < maximumTerms else { return nil }
            result.append(trimmed)
        }
        let merged = result.joined(separator: ", ")
        return merged == storedVocabulary ? nil : merged
    }

    private static func isEligibleLearnedVocabularyTerm(_ trimmed: String, trigger: String) -> Bool {
        guard !trimmed.isEmpty, trimmed.count <= 48,
              !trimmed.contains(","), !trimmed.contains(where: \.isNewline),
              trimmed.contains(where: \.isLetter),
              trimmed.split(whereSeparator: \.isWhitespace).count <= 2,
              !looksLikeSecretOrNumericPII(trigger),
              !looksLikeSecretOrNumericPII(trimmed),
              !looksLikeMixedAlphanumericToken(trimmed),
              isDistinctiveVocabularyOrthography(trimmed, trigger: trigger),
              isAllowedVocabularyScalarSet(trimmed)
        else { return false }
        let foldedTrigger = splitAlphanumeric(trigger).map(fold).joined()
        let foldedReplacement = splitAlphanumeric(trimmed).map(fold).joined()
        let isCasingOrDiacriticFix = !foldedTrigger.isEmpty && foldedTrigger == foldedReplacement
            && trigger != trimmed
        return isCasingOrDiacriticFix || isLikelyAccentCorrection(trigger: trigger, replacement: trimmed)
    }

    private static func looksLikeSecretOrNumericPII(_ value: String) -> Bool {
        if value.filter(\.isNumber).count >= 3 { return true }
        if value.hasPrefix("+"), value.contains(where: \.isNumber) { return true }
        if value.contains("_"), value.contains(where: \.isNumber) || !value.contains(" ") && value.count >= 12 {
            return true
        }
        return false
    }

    private static func looksLikeMixedAlphanumericToken(_ term: String) -> Bool {
        let digits = term.filter(\.isNumber).count
        guard digits > 0 else { return false }
        if digits >= 3 { return true }
        // Allow short product/version suffixes (v2, S3, Web3, Vue3), reject keys/codes like "AB12-CD34".
        return term.contains("-") && digits >= 2
    }

    private static func hasMixedBrandCase(_ term: String) -> Bool {
        term.contains(where: \.isLowercase) && term.dropFirst().contains(where: \.isUppercase)
    }

    private static func hasInteriorDotBetweenLetters(_ term: String) -> Bool {
        let chars = Array(term)
        guard chars.count >= 3 else { return false }
        for index in 1..<(chars.count - 1) where chars[index] == "." {
            if chars[index - 1].isLetter, chars[index + 1].isLetter { return true }
        }
        return false
    }

    private static func isDistinctiveVocabularyOrthography(_ term: String, trigger: String) -> Bool {
        if hasMixedBrandCase(term) || hasInteriorDotBetweenLetters(term) { return true }
        // Sentence-initial typo fixes ("Recieve" -> "Receive") share an uppercase start on both sides;
        // only auto-add plain TitleCase when the heard form wasn't already capitalized in the same way.
        if term.first?.isUppercase == true {
            return trigger.first?.isUppercase != true
        }
        return false
    }

    private static func isAllowedVocabularyScalarSet(_ term: String) -> Bool {
        term.unicodeScalars.allSatisfy { scalar in
            CharacterSet.alphanumerics.contains(scalar)
                || CharacterSet.nonBaseCharacters.contains(scalar)
                || scalar == " " || scalar == "-" || scalar == "." || scalar == "'" || scalar == "\u{2019}"
        }
    }

    private static func sharedPrefixLength(_ lhs: String, _ rhs: String) -> Int {
        zip(lhs, rhs).prefix(while: { $0 == $1 }).count
    }

    /// Bilingual Spanish/English phonetic key for accented mishearings
    /// (e.g. "cubernetis" -> Kubernetes, "kognosus" -> Cognosos, "sekretio" -> Secreteo).
    static func bilingualPhoneticKey(_ folded: String) -> String {
        let chars = Array(folded)
        var result: [Character] = []
        var index = 0
        while index < chars.count {
            let ch = chars[index]
            let next: Character? = index + 1 < chars.count ? chars[index + 1] : nil
            let third: Character? = index + 2 < chars.count ? chars[index + 2] : nil
            if ch == "s", next == "c", third == "h" {
                if result.last != "s" { result.append("s") }
                result.append("k")
                index += 3
                continue
            }
            let mapped: Character?
            if ch == "p", next == "h" {
                mapped = "f"; index += 2
            } else if ch == "q", next == "u" {
                mapped = "k"; index += 2
            } else if ch == "c", next == "k" {
                mapped = "k"; index += 2
            } else if ch == "g", next == "u", third == "e" || third == "i" || third == "y" {
                mapped = "j"; index += 2
            } else if ch == "l", next == "l" {
                mapped = "i"; index += 2
            } else if next == "h", ch == "c" || ch == "s" {
                mapped = "x"; index += 2
            } else {
                mapped = mapPhoneticChar(ch, next: next)
                index += 1
            }
            if let mapped, result.last != mapped { result.append(mapped) }
        }
        return String(result)
    }

    private static func mapPhoneticChar(_ ch: Character, next: Character?) -> Character? {
        switch ch {
        case "h": return nil
        case "c": return (next == "e" || next == "i" || next == "y") ? "s" : "k"
        case "q": return "k"
        case "g": return (next == "e" || next == "i" || next == "y") ? "j" : "g"
        case "v": return "b"
        case "z": return "s"
        case "w": return "u"
        case "e", "i", "y": return "i"
        case "o", "u": return "u"
        default: return ch
        }
    }

    static func phoneticInitialsCompatible(
        _ lhs: String, _ rhs: String, tokenKey: String, entryKey: String
    ) -> Bool {
        if initialsCompatible(lhs, rhs) { return true }
        guard let a = lhs.first, let b = rhs.first,
              let keyA = tokenKey.first, keyA == entryKey.first else { return false }
        if a == "h" || b == "h" { return true }
        let vowelGroups: [Set<Character>] = [["w", "u", "o"], ["e", "i", "y"]]
        return vowelGroups.contains { $0.contains(a) && $0.contains(b) }
    }

    static func initialsCompatible(_ lhs: String, _ rhs: String) -> Bool {
        guard let a = lhs.first, let b = rhs.first else { return false }
        if a == b { return true }
        let groups: [Set<Character>] = [["c", "k", "q"], ["f", "p"], ["g", "j"], ["s", "z", "c"], ["b", "v"]]
        return groups.contains { $0.contains(a) && $0.contains(b) }
    }

    /// At five letters one edit usually separates two real words or names, so only a c/k/q spelling
    /// of the same sound or a final "e" counts.
    static func isShortDistanceOneCompatible(_ lhs: String, _ rhs: String) -> Bool {
        guard lhs.count == rhs.count else { return lhs + "e" == rhs || rhs + "e" == lhs }
        let hardC: Set<Character> = ["c", "k", "q"]
        return bilingualPhoneticKey(lhs) == bilingualPhoneticKey(rhs)
            && zip(lhs, rhs).allSatisfy { $0 == $1 || (hardC.contains($0) && hardC.contains($1)) }
    }

    /// Optimal string alignment distance capped at `limit` (handles substitutions,
    /// insertions, deletions, and adjacent transpositions).
    static func damerauLevenshteinDistance(_ lhs: String, _ rhs: String, limit: Int) -> Int {
        let a = Array(lhs)
        let b = Array(rhs)
        if abs(a.count - b.count) > limit { return limit + 1 }
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var matrix = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { matrix[i][0] = i }
        for j in 0...b.count { matrix[0][j] = j }
        for i in 1...a.count {
            var rowMin = limit + 1
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                var best = min(matrix[i - 1][j] + 1, matrix[i][j - 1] + 1, matrix[i - 1][j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    best = min(best, matrix[i - 2][j - 2] + 1)
                }
                matrix[i][j] = best
                if best < rowMin { rowMin = best }
            }
            if rowMin > limit { return limit + 1 }
        }
        return matrix[a.count][b.count]
    }
}
