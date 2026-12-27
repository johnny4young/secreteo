import Foundation

extension DictationSpokenDomains {
    private static let mentionMaxUTF8Bytes = 65_536
    private static let maxScanChunks = 16

    private struct Chunk {
        let raw: String
        let range: Range<String.Index>
        let endsChain: Bool
    }

    private enum Piece {
        case slash
        case dot
        case word(String, Range<String.Index>, Bool)
    }

    private struct CodeMention {
        let range: Range<String.Index>
        let replacement: String
    }

    private static let triggerExpression = try? NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}@])(?:arroba|at)(?![\p{L}\p{N}])"#,
        options: [.caseInsensitive])

    private static let codeFenceExpression = try? NSRegularExpression(
        pattern: #"```[\s\S]*?```|`[^`\n]+`|(?:https?://|www\.)[^\s]+[^\s.,;:!?)\]]"#,
        options: [.caseInsensitive])

    private static let arrobaDeterminers: Set<String> = [
        "el", "la", "los", "las", "un", "una", "unos", "unas",
        "este", "esta", "ese", "esa", "mi", "tu", "su", "cada"
    ]

    private static let spanishFunctionWords: Set<String> = [
        "a", "al", "con", "cuando", "de", "del", "donde", "el", "en", "es", "esa", "ese", "eso",
        "esta", "este", "esto", "fue", "la", "las", "lo", "los", "no", "o", "para", "pero",
        "por", "porque", "que", "si", "sin", "sobre", "son", "un", "una", "y",
        "aqu\u{ED}", "aqui", "ah\u{ED}", "ahi", "all\u{ED}", "alli", "como", "c\u{F3}mo"
    ]

    private static let knownCodeExtensions: Set<String> = [
        "swift", "ts", "tsx", "js", "jsx", "mjs", "cjs", "py", "go", "rs", "md", "json",
        "yml", "yaml", "toml", "sh", "zsh", "bash", "css", "scss", "html", "xml", "sql",
        "rb", "kt", "java", "c", "h", "cpp", "hpp", "m", "mm", "plist", "xcstrings",
        "env", "txt", "csv", "lock", "tf", "proto", "graphql", "vue", "svelte", "astro",
        "php", "lua", "zig", "nix", "ex", "exs", "dart"
    ]

    private static let commonCodeDirectories: Set<String> = [
        "src", "lib", "app", "apps", "bin", "cmd", "pkg", "docs", "tests", "test",
        "scripts", "config", "sources", "packages", "components", "utils", "models",
        "views", "services", "api", "core", "internal", "public", "assets", "workflows"
    ]

    private static let webTLDs = Set(topLevelDomains)

    static func applyingCodeMentions(
        to text: String,
        options: Options,
        shifting literalRanges: inout [Range<String.Index>]
    ) -> String {
        guard options.preservesCodeTokens, !text.isEmpty, text.utf8.count <= mentionMaxUTF8Bytes,
              let triggerExpression else { return text }
        let codeSpans = codeSpanRanges(in: text)
        let excluded = options.excludedRanges(text) + literalRanges + codeSpans
        let matches = triggerExpression.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard !matches.isEmpty else { return text }

        var mentions: [CodeMention] = []
        var minimumNextStart = text.startIndex
        for match in matches {
            guard let triggerRange = Range(match.range, in: text),
                  triggerRange.lowerBound >= minimumNextStart,
                  !excluded.contains(where: { $0.overlaps(triggerRange) }) else { continue }
            guard let mention = parseCodeMention(at: triggerRange, in: text, options: options),
                  !excluded.contains(where: { $0.overlaps(mention.range) }),
                  !options.claimed(String(text[mention.range])) else { continue }
            mentions.append(mention)
            minimumNextStart = mention.range.upperBound
        }
        guard !mentions.isEmpty else { return text }

        let utf16Edits = mentions.map { (NSRange($0.range, in: text), $0.replacement) }
        var output = text
        for (nsRange, replacement) in utf16Edits.reversed() {
            guard let range = Range(nsRange, in: output) else { continue }
            DictationCleanCommands.replace(
                range, with: replacement, in: &output, shifting: &literalRanges)
        }
        return output
    }

    static func anchoredCodeMentionEnd(
        at start: String.Index, in text: String, options: Options
    ) -> String.Index? {
        guard options.preservesCodeTokens, !text.isEmpty, text.utf8.count <= mentionMaxUTF8Bytes,
              let triggerExpression else { return nil }
        let searchRange = NSRange(start..<text.endIndex, in: text)
        guard let match = triggerExpression.firstMatch(in: text, options: [.anchored], range: searchRange),
              let triggerRange = Range(match.range, in: text),
              let mention = parseCodeMention(at: triggerRange, in: text, options: options),
              !options.claimed(String(text[mention.range])) else { return nil }
        return mention.range.upperBound
    }

    private static func parseCodeMention(
        at triggerRange: Range<String.Index>, in text: String, options: Options
    ) -> CodeMention? {
        let isArroba = text[triggerRange].lowercased() == "arroba"
        if isArroba, let prev = DictationCleanCommands.previousWord(before: triggerRange.lowerBound, in: text),
           arrobaDeterminers.contains(prev) {
            return nil
        }
        let chunks = scanChunks(after: triggerRange.upperBound, in: text)
        guard !chunks.isEmpty else { return nil }
        let pieces = expandPieces(from: chunks, in: text)
        guard !pieces.isEmpty else { return nil }
        guard let assembled = assemblePieces(pieces, isArroba: isArroba, options: options) else { return nil }
        let fullRange = triggerRange.lowerBound..<assembled.end
        return CodeMention(range: fullRange, replacement: "@" + assembled.body)
    }

    private static func scanChunks(after start: String.Index, in text: String) -> [Chunk] {
        var chunks: [Chunk] = []
        var cursor = start
        guard cursor < text.endIndex, text[cursor] == " " || text[cursor] == "\t" else { return [] }
        while cursor < text.endIndex, chunks.count < maxScanChunks {
            while cursor < text.endIndex, text[cursor] == " " || text[cursor] == "\t" {
                cursor = text.index(after: cursor)
            }
            guard cursor < text.endIndex, !text[cursor].isNewline else { break }
            let chunkStart = cursor
            while cursor < text.endIndex, !text[cursor].isWhitespace {
                cursor = text.index(after: cursor)
            }
            var trimmedEnd = cursor
            var endsChain = false
            while trimmedEnd > chunkStart {
                let prev = text.index(before: trimmedEnd)
                if ".,;:!?)]\"\u{201D}\u{BB}".contains(text[prev]) {
                    trimmedEnd = prev
                    endsChain = true
                } else {
                    break
                }
            }
            guard trimmedEnd > chunkStart else { break }
            let raw = String(text[chunkStart..<trimmedEnd])
            if raw.hasPrefix("\"") || raw.hasPrefix("\u{201C}") || raw.hasPrefix("(") { break }
            chunks.append(Chunk(raw: raw, range: chunkStart..<trimmedEnd, endsChain: endsChain))
            if endsChain { break }
        }
        return chunks
    }

    private static func expandPieces(from chunks: [Chunk], in text: String) -> [Piece] {
        var pieces: [Piece] = []
        for chunk in chunks {
            let lowered = chunk.raw.lowercased()
            if lowered == "slash" || lowered == "barra" || lowered == "diagonal" {
                pieces.append(.slash)
                if chunk.endsChain { break }
                continue
            }
            if lowered == "punto" || lowered == "dot" {
                pieces.append(.dot)
                if chunk.endsChain { break }
                continue
            }
            if lowered.hasPrefix("http://") || lowered.hasPrefix("https://") || lowered.hasPrefix("www.") {
                return []
            }
            pieces.append(contentsOf: splitLiteralSeparators(in: chunk, text: text))
            if chunk.endsChain { break }
        }
        return pieces
    }

    private static func splitLiteralSeparators(in chunk: Chunk, text: String) -> [Piece] {
        var result: [Piece] = []
        var cursor = chunk.range.lowerBound
        let end = chunk.range.upperBound
        while cursor < end {
            let ch = text[cursor]
            if ch == "/" {
                result.append(.slash)
                cursor = text.index(after: cursor)
            } else if ch == "." {
                result.append(.dot)
                cursor = text.index(after: cursor)
            } else {
                let segStart = cursor
                while cursor < end, text[cursor] != "/", text[cursor] != "." {
                    cursor = text.index(after: cursor)
                }
                let word = String(text[segStart..<cursor])
                result.append(.word(word, segStart..<cursor, cursor == end && chunk.endsChain))
            }
        }
        return result
    }

    private struct AssemblyState {
        var output = ""
        var hasSlash = false
        var hasCodeExtension = false
        var sawSeparator = false
        var leadingDot = false
        var lastEnd: String.Index?
    }

    private static func assemblePieces(
        _ pieces: [Piece], isArroba: Bool, options: Options
    ) -> (body: String, end: String.Index)? {
        var idx = 0
        var state = AssemblyState()
        if case .dot = pieces[0] {
            state.leadingDot = true
            state.sawSeparator = true
            state.output = "."
            idx = 1
        }
        guard idx < pieces.count else { return nil }

        while idx < pieces.count {
            guard let nextSep = findNextSeparator(from: idx, in: pieces) else {
                guard let tail = resolveFinalSegment(
                    from: idx, in: pieces, state: state, options: options) else { return nil }
                state.output += tail.text
                state.lastEnd = tail.end
                state.hasCodeExtension = state.hasCodeExtension || tail.isCodeExtension
                break
            }
            let words = wordSlice(pieces[idx..<nextSep])
            guard !words.isEmpty,
                  let normalized = normalizeInteriorSegment(words, options: options) else { return nil }
            state.output += normalized
            state.lastEnd = words.last?.range.upperBound
            guard let nextIdx = consumeSeparator(
                at: nextSep, in: pieces, state: &state) else { return nil }
            idx = nextIdx
            if state.hasCodeExtension, idx < pieces.count {
                if case .slash = pieces[idx] { continue }
                break
            }
        }

        guard let end = state.lastEnd, !state.output.isEmpty,
              !state.output.hasSuffix("/"), !state.output.hasSuffix(".") else { return nil }
        guard passesMentionGuards(state: state, isArroba: isArroba, options: options) else { return nil }
        return (state.output, end)
    }

    private static func consumeSeparator(
        at sepIndex: Int, in pieces: [Piece], state: inout AssemblyState
    ) -> Int? {
        switch pieces[sepIndex] {
        case .slash:
            guard sepIndex + 1 < pieces.count else { return nil }
            state.output += "/"
            state.hasSlash = true
            state.sawSeparator = true
            var next = sepIndex + 1
            if case .dot = pieces[next] {
                state.output += "."
                next += 1
            }
            return next
        case .dot:
            return consumeDotSeparator(at: sepIndex, in: pieces, state: &state)
        case .word:
            return nil
        }
    }

    private static func consumeDotSeparator(
        at sepIndex: Int, in pieces: [Piece], state: inout AssemblyState
    ) -> Int? {
        guard sepIndex + 1 < pieces.count,
              case .word(let extWord, let extRange, _) = pieces[sepIndex + 1] else { return nil }
        let lowerExt = extWord.lowercased()
        if !state.hasSlash, webTLDs.contains(lowerExt) { return nil }
        if knownCodeExtensions.contains(lowerExt) {
            state.output += "." + lowerExt
            state.lastEnd = extRange.upperBound
            state.hasCodeExtension = true
            state.sawSeparator = true
            let next = sepIndex + 2
            if next < pieces.count, case .slash = pieces[next] {
                state.output += "/"
                state.hasSlash = true
                return next + 1
            }
            return next
        }
        guard state.hasSlash else { return nil }
        state.output += "." + extWord
        state.lastEnd = extRange.upperBound
        state.sawSeparator = true
        return sepIndex + 2
    }

    private static func findNextSeparator(from start: Int, in pieces: [Piece]) -> Int? {
        for idx in start..<pieces.count {
            switch pieces[idx] {
            case .slash, .dot: return idx
            case .word: continue
            }
        }
        return nil
    }

    private static func wordSlice(_ slice: ArraySlice<Piece>) -> [(word: String, range: Range<String.Index>)] {
        slice.compactMap { piece in
            if case .word(let word, let range, _) = piece { return (word, range) }
            return nil
        }
    }

    private static func normalizeInteriorSegment(
        _ words: [(word: String, range: Range<String.Index>)], options: Options
    ) -> String? {
        let joined = words.map(\.word).joined(separator: " ")
        let normalized = normalizeSegment(joined, options: options)
        guard !normalized.contains(where: \.isWhitespace) else { return nil }
        return normalized
    }

    private static func resolveFinalSegment(
        from start: Int, in pieces: [Piece], state: AssemblyState, options: Options
    ) -> (text: String, end: String.Index, isCodeExtension: Bool)? {
        guard case .word(let firstWord, let firstRange, let firstEnds) = pieces[start] else { return nil }
        if state.leadingDot, !state.hasSlash, knownCodeExtensions.contains(firstWord.lowercased()) {
            return (firstWord.lowercased(), firstRange.upperBound, true)
        }
        if !firstEnds, !options.vocabulary.isEmpty, start + 1 < pieces.count,
           case .word(let secondWord, let secondRange, _) = pieces[start + 1] {
            let pair = "\(firstWord) \(secondWord)"
            let normalizedPair = normalizeSegment(pair, options: options)
            if normalizedPair != pair, !normalizedPair.contains(where: \.isWhitespace) {
                return (normalizedPair, secondRange.upperBound, false)
            }
        }
        let single = normalizeSegment(firstWord, options: options)
        guard !single.contains(where: \.isWhitespace) else { return nil }
        return (single, firstRange.upperBound, false)
    }

    private static func normalizeSegment(_ raw: String, options: Options) -> String {
        guard !options.vocabulary.isEmpty else { return raw }
        return DictationVocabularyNormalizer.applying(
            options.vocabulary,
            to: raw,
            claimed: options.claimed,
            preservesCodeTokens: options.preservesCodeTokens,
            lexicon: options.lexicon)
    }

    private static func passesMentionGuards(
        state: AssemblyState, isArroba: Bool, options: Options
    ) -> Bool {
        let body = state.output
        let lowered = body.lowercased()
        if !state.hasSlash, let dot = lowered.lastIndex(of: ".") {
            let ext = String(lowered[lowered.index(after: dot)...])
            if webTLDs.contains(ext) { return false }
        }
        if isArroba {
            if !state.sawSeparator, spanishFunctionWords.contains(lowered) { return false }
            return body.contains(where: { $0.isLetter || $0.isNumber })
        }
        // Strict English "at" guard: must be a code path or known code/config file (excluding JS frameworks).
        if !state.hasSlash {
            guard state.hasCodeExtension, !DictationScreenVocabulary.jsFrameworks.contains(lowered) else {
                return false
            }
            return true
        }
        return state.hasCodeExtension || state.leadingDot
            || hasCodePathSignal(body, vocabulary: options.vocabulary)
    }

    private static func hasCodePathSignal(_ body: String, vocabulary: [String]) -> Bool {
        let segments = body.split(separator: "/").map(String.init)
        guard segments.count >= 2 else { return false }
        let vocabFolded = Set(vocabulary.map { DictationVocabularyNormalizer.fold($0) })
        return segments.contains { seg in
            seg.contains("_") || seg.contains("+") || seg.contains(where: \.isNumber)
                || seg.first?.isUppercase == true
                || commonCodeDirectories.contains(seg.lowercased())
                || vocabFolded.contains(DictationVocabularyNormalizer.fold(seg))
        }
    }

    private static func codeSpanRanges(in text: String) -> [Range<String.Index>] {
        guard let codeFenceExpression else { return [] }
        return codeFenceExpression.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text) }
    }
}
