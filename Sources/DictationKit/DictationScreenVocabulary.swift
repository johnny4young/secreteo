import Foundation

/// Deterministic extractor for ephemeral vocabulary visible in the active window.
/// Keeps only structured technical identifiers, vetted acronyms, and non-dictionary
/// proper names while stripping URLs, emails, paths, units, and secret-like tokens.
public enum DictationScreenVocabulary {
    public static let maximumTerms = 24
    public static let maximumTermCharacters = 48
    /// Longest run of Latin letters or digits, within one segment, a screen term needs to bias decoding.
    public static let minimumRecognitionAlphanumerics = 4
    private static let termDelimiters: Set<Character> = [".", "-", "_", "'", "\u{2019}"]

    private enum Tier: Int, Comparable {
        case structured = 0
        case acronym = 1
        case properNoun = 2

        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    private struct Candidate {
        var spelling: String
        var tier: Tier
        let order: Int
    }

    private static let urlOrSecretExpression = try? NSRegularExpression(
        pattern: #"[a-zA-Z][a-zA-Z0-9+.-]*://[^\s]+"#
            + #"|[\w.+-]+@[\w-]+(?:\.[\w-]+)*"#
            + #"|\b(?:Bearer|Basic)\s+[^\s]+"#
            + #"|\b(?:sk|pk|rk|ghp|gho|ghs|ghu|github_pat|glpat|xox[baprs]|AIza)[-_A-Za-z0-9]{10,}\b"#
            + #"|\b[A-Za-z0-9+/]{12,}={1,2}(?![\p{L}\p{N}])"#)

    private static let fileURLExpression = try? NSRegularExpression(pattern: #"file://[^\s]+"#)
    private static let unixPathExpression = try? NSRegularExpression(
        pattern: #"(?<![\w.-])(?:~|/[A-Za-z0-9._-]+)(?:/[A-Za-z0-9._-]+)+"#)
    private static let tokenExpression = try? NSRegularExpression(
        pattern: #"[\p{L}\p{N}][\p{L}\p{N}_.'’/\-]*"#)

    private static let jsFrameworks: Set<String> = [
        "node.js", "next.js", "vue.js", "nuxt.js", "three.js", "chart.js",
        "auth.js", "d3.js", "bun.js", "solid.js", "astro.js", "express.js", "nest.js", "p5.js"
    ]

    private static let strippedExtensions: Set<String> = [
        "swift", "ts", "tsx", "js", "jsx", "mjs", "cjs", "py", "go", "rs", "rb", "kt",
        "java", "c", "cpp", "h", "hpp", "m", "mm", "cs", "php", "sql", "sh", "zsh",
        "json", "yaml", "yml", "toml", "xml", "html", "css", "scss", "md", "txt", "pdf",
        "png", "jpg", "jpeg", "svg", "xcodeproj", "xcworkspace", "app", "dmg", "lock"
    ]

    private static let knownTechAcronyms: Set<String> = [
        "API", "PR", "CI", "CD", "UI", "UX", "DX", "AX", "QA", "DB", "IO", "AI", "ML",
        "LLM", "ASR", "VAD", "WER", "CER", "ANE", "GPU", "CPU", "SSD", "USB", "TCP",
        "UDP", "IP", "DNS", "TLS", "SSL", "SSH", "HTTP", "HTTPS", "GRPC", "JSON",
        "YAML", "TOML", "HTML", "CSS", "DOM", "SQL", "ORM", "JWT", "OIDC", "RBAC", "SAML",
        "CORS", "CSRF", "XSS", "SDK", "CLI", "IDE", "MCP", "IPC", "RPC", "URL", "URI", "UUID",
        "PDF", "SVG", "PNG", "AWS", "GCP", "ECS", "EKS", "IAM", "RDS", "CDN", "WAF", "VPC",
        "KMS", "S3", "EC2", "Q1", "Q2", "Q3", "Q4", "M1", "M2", "M3", "M4", "ARM64", "UTF8"
    ]

    private static let blockedAcronyms: Set<String> = [
        "OK", "AM", "PM", "KB", "MB", "GB", "TB", "KIB", "MIB", "GIB", "MS", "NS", "PX", "PT",
        "HZ", "KHZ", "MHZ", "GHZ", "FPS", "UTC", "GMT", "EST", "PST", "CST", "MST", "II",
        "III", "IV", "VI", "VII", "VIII", "IX", "XI", "XII"
    ]

    private static let uiWordBlocklist: Set<String> = [
        "workspace", "workspaces", "sidebar", "toolbar", "menubar", "bookmark", "bookmarks",
        "unread", "drafts", "inbox", "archive", "archived", "pinned", "starred", "notifications",
        "shortcuts", "changelog", "dashboard", "dropdown", "popover", "tooltip", "checkbox",
        "placeholder", "clipboard", "downloads", "uploads", "screenshot", "screenshots",
        "params", "config", "configs", "props", "readme", "license", "settings", "preferences"
    ]

    private static let unitAndVersionPattern = try? NSRegularExpression(
        pattern: #"^(?:v?\d+(?:\.\d+)+|\d+(?:[.,]\d+)?"#
            + #"(?:px|pt|em|rem|vh|vw|ms|s|hz|khz|mhz|ghz|kb|mb|gb|tb|mib|gib|k|m|x|fps)|[0-9a-f]{7,})$"#,
        options: [.caseInsensitive])

    public static func extractTerms(
        from snippets: [String],
        maximumTerms limit: Int = maximumTerms,
        lexicon: DictationLexicon = .system
    ) -> [String] {
        guard limit > 0, !snippets.isEmpty else { return [] }
        var indexByKey: [String: Int] = [:]
        var candidates: [Candidate] = []
        var order = 0

        for snippet in snippets where !snippet.isEmpty {
            let cleaned = sanitize(snippet)
            guard !cleaned.isEmpty, let tokenExpression else { continue }
            let range = NSRange(cleaned.startIndex..., in: cleaned)
            for match in tokenExpression.matches(in: cleaned, range: range) {
                guard let tokenRange = Range(match.range, in: cleaned) else { continue }
                let rawToken = String(cleaned[tokenRange])
                guard let (spelling, tier) = classify(rawToken, lexicon: lexicon) else { continue }
                let key = DictationVocabularyNormalizer.fold(spelling)
                if let existingIndex = indexByKey[key] {
                    if tier < candidates[existingIndex].tier {
                        candidates[existingIndex].spelling = spelling
                        candidates[existingIndex].tier = tier
                    }
                    continue
                }
                indexByKey[key] = candidates.count
                candidates.append(Candidate(spelling: spelling, tier: tier, order: order))
                order += 1
            }
        }

        return candidates
            .sorted { ($0.tier, $0.order) < ($1.tier, $1.order) }
            .prefix(limit)
            .map(\.spelling)
    }

    /// Combines personal vocabulary first (preserving user spelling on collisions) with ephemeral screen terms.
    public static func merge(
        personal: [String], screen: [String], limit: Int = 100
    ) -> [String] {
        guard !screen.isEmpty else { return Array(personal.prefix(limit)) }
        var seen = Set<String>()
        var merged: [String] = []
        for term in personal + screen {
            let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = DictationVocabularyNormalizer.fold(trimmed)
            guard seen.insert(key).inserted else { continue }
            merged.append(trimmed)
            if merged.count >= limit { break }
        }
        return merged
    }

    /// Personal terms stay verbatim; active-window terms join only when a run of four Latin letters or
    /// digits sits inside one segment (or a vetted .js framework name), so short UI acronyms never bias
    /// acoustic logits. Up to `maximumTerms` slots are reserved for them.
    public static func recognitionTerms(
        personal: [String], screen: [String], limit: Int = 100
    ) -> [String] {
        guard limit > 0 else { return [] }
        var seenFolded = Set(personal.map {
            DictationVocabularyNormalizer.fold($0.trimmingCharacters(in: .whitespacesAndNewlines))
        })
        var fresh: [String] = []
        for term in screen {
            let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isEligibleScreenRecognitionTerm(trimmed) else { continue }
            let folded = DictationVocabularyNormalizer.fold(trimmed)
            guard !folded.isEmpty, seenFolded.insert(folded).inserted else { continue }
            fresh.append(trimmed)
            if fresh.count >= maximumTerms { break }
        }
        var seenLower = Set<String>()
        var merged: [String] = []
        let personalLimit = limit - min(fresh.count, limit)
        for term in personal {
            guard merged.count < personalLimit else { break }
            let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seenLower.insert(trimmed.lowercased()).inserted else { continue }
            merged.append(trimmed)
        }
        return Array((merged + fresh).prefix(limit))
    }

    private static func isEligibleScreenRecognitionTerm(_ term: String) -> Bool {
        guard !term.isEmpty else { return false }
        var currentRun = 0
        var longestRun = 0
        for scalar in term.precomposedStringWithCanonicalMapping.unicodeScalars {
            if isLatinLetterOrASCIIDigit(scalar) {
                currentRun += 1
                longestRun = max(longestRun, currentRun)
            } else if termDelimiters.contains(Character(scalar)) {
                currentRun = 0
            } else {
                return false
            }
        }
        return longestRun >= minimumRecognitionAlphanumerics || jsFrameworks.contains(term.lowercased())
    }

    private static func isLatinLetterOrASCIIDigit(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x00C0...0x00D6,
             0x00D8...0x00F6, 0x00F8...0x024F, 0x1E00...0x1EFF:
            true
        default:
            false
        }
    }

    private static func sanitize(_ snippet: String) -> String {
        var text = snippet.precomposedStringWithCanonicalMapping
        if let fileURLExpression {
            let matches = fileURLExpression.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed()
            for match in matches {
                guard let range = Range(match.range, in: text) else { continue }
                let rawURL = String(text[range])
                let basename = URL(string: rawURL)?.lastPathComponent
                    ?? rawURL.split(separator: "/").last.map(String.init) ?? ""
                text.replaceSubrange(range, with: " " + basename + " ")
            }
        }
        if let urlOrSecretExpression {
            text = urlOrSecretExpression.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
        }
        if let unixPathExpression {
            let matches = unixPathExpression.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed()
            for match in matches {
                guard let range = Range(match.range, in: text) else { continue }
                let basename = String(text[range]).split(separator: "/").last.map(String.init) ?? ""
                text.replaceSubrange(range, with: " " + basename + " ")
            }
        }
        return text
    }

    private static func classify(_ rawToken: String, lexicon: DictationLexicon) -> (String, Tier)? {
        let trimmed = stripExtensionIfNeeded(trimDelimiters(rawToken))
        guard trimmed.count >= 2, trimmed.count <= maximumTermCharacters else { return nil }
        guard !trimmed.contains("/"), !trimmed.contains(".."),
              !trimmed.contains("--"), !trimmed.contains("__") else { return nil }
        if matchesUnitVersionOrHash(trimmed) || looksLikeHighEntropySecret(trimmed) { return nil }

        let folded = trimmed.lowercased()
        if uiWordBlocklist.contains(folded) { return nil }
        if jsFrameworks.contains(folded) { return (trimmed, .structured) }
        if isSnakeIdentifier(trimmed) { return (trimmed, .structured) }
        if isMixedCaseIdentifier(trimmed) { return (trimmed, .structured) }
        if isVettedAcronym(trimmed, lexicon: lexicon) { return (trimmed, .acronym) }
        if isNonDictionaryProperNoun(trimmed, lexicon: lexicon) { return (trimmed, .properNoun) }
        return nil
    }

    private static func trimDelimiters(_ raw: String) -> String {
        var sub = Substring(raw)
        while let first = sub.first, termDelimiters.contains(first) { sub = sub.dropFirst() }
        while let last = sub.last, termDelimiters.contains(last) { sub = sub.dropLast() }
        return String(sub)
    }

    private static func stripExtensionIfNeeded(_ token: String) -> String {
        let lowered = token.lowercased()
        if jsFrameworks.contains(lowered) { return token }
        guard let dot = token.lastIndex(of: "."), dot > token.startIndex else { return token }
        let ext = token[token.index(after: dot)...].lowercased()
        guard strippedExtensions.contains(ext) else { return token }
        return String(token[..<dot])
    }

    private static func matchesUnitVersionOrHash(_ token: String) -> Bool {
        guard let unitAndVersionPattern else { return false }
        let range = NSRange(token.startIndex..., in: token)
        return unitAndVersionPattern.firstMatch(in: token, range: range) != nil
    }

    private static func looksLikeHighEntropySecret(_ token: String) -> Bool {
        var singleLowerBeforeUpper = 0
        var lowerRun = 0
        var charClassSwitches = 0
        var previousIsDigit: Bool?

        for ch in token where ch.isLetter || ch.isNumber {
            let isDigit = ch.isNumber
            if let prev = previousIsDigit, prev != isDigit {
                charClassSwitches += 1
            }
            previousIsDigit = isDigit

            if ch.isLowercase {
                lowerRun += 1
            } else {
                if ch.isUppercase, lowerRun == 1 {
                    singleLowerBeforeUpper += 1
                }
                lowerRun = 0
            }
        }
        if singleLowerBeforeUpper >= 2 { return true }
        if token.count >= 12, charClassSwitches >= 3 { return true }
        if token.count >= 24, token.contains(where: \.isNumber),
           token.contains(where: \.isUppercase), token.contains(where: \.isLowercase) {
            return true
        }
        return false
    }

    private static func isSnakeIdentifier(_ token: String) -> Bool {
        guard token.count >= 4, token.contains("_"),
              token.first?.isLetter == true else { return false }
        return token.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || $0 == "_"
        }
    }

    private static func isMixedCaseIdentifier(_ token: String) -> Bool {
        guard !token.contains("_"), !token.contains("."), !token.contains("-"),
              token.first?.isLetter == true else { return false }
        let hasLower = token.contains(where: \.isLowercase)
        let afterFirstUpper = token.dropFirst().contains(where: \.isUppercase)
        return hasLower && afterFirstUpper
    }

    private static func isVettedAcronym(_ token: String, lexicon: DictationLexicon) -> Bool {
        guard (2...6).contains(token.count),
              let first = token.first, first.isASCII, first.isLetter, first.isUppercase,
              token.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }),
              !blockedAcronyms.contains(token) else { return false }
        if knownTechAcronyms.contains(token) { return true }
        if token.contains(where: \.isNumber) {
            return token.contains(where: \.isLetter)
        }
        guard token.count >= 3 else { return false }
        let lowered = token.lowercased()
        return lexicon.contains(lowered, false) == false && lexicon.contains(lowered, true) == false
    }

    private static func isNonDictionaryProperNoun(_ token: String, lexicon: DictationLexicon) -> Bool {
        guard token.count >= 4, !token.contains("_"), !token.contains("."),
              let first = token.first, first.isUppercase,
              token.dropFirst().allSatisfy({ $0.isLowercase || $0 == "-" })
        else { return false }
        let lowered = token.lowercased()
        return lexicon.contains(lowered, false) == false
            && lexicon.contains(lowered, true) == false
    }
}
