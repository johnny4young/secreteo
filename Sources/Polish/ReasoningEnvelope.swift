import Foundation

/// Separates private model reasoning (`<think>`, `<thinking>`, `<thought>`,
/// and Gemma 4 `<|channel>thought...<channel|>`) from the visible answer.
enum ReasoningEnvelope {
    private enum Format: CaseIterable {
        case think
        case thinking
        case thought
        case gemmaChannel

        static let thinkBytes = Array("think".utf8)
        static let thinkingBytes = Array("thinking".utf8)
        static let thoughtBytes = Array("thought".utf8)
        static let channelOpenBytes = Array("<|channel>".utf8)
        static let channelCloseBytes = Array("<channel|>".utf8)

        private var xmlTagBytes: [UInt8]? {
            switch self {
            case .think: Self.thinkBytes
            case .thinking: Self.thinkingBytes
            case .thought: Self.thoughtBytes
            case .gemmaChannel: nil
            }
        }

        func matchOpen(in text: String, at index: String.Index) -> String.Index? {
            if let tagBytes = xmlTagBytes {
                if case .matched(let end) = ReasoningEnvelope.scanXMLOpen(
                    tagBytes, in: text, at: index, limit: text.endIndex) {
                    return end
                }
                return nil
            }
            return ReasoningEnvelope.matchGemmaOpen(in: text, at: index)
        }

        func firstClose(in text: String, from start: String.Index) -> Range<String.Index>? {
            let utf8 = text.utf8
            var index = start
            while index < utf8.endIndex {
                if utf8[index] == UInt8(ascii: "<") {
                    if let tagBytes = xmlTagBytes {
                        if let end = ReasoningEnvelope.matchXMLClose(tagBytes, in: text, at: index) {
                            return index..<end
                        }
                    } else if let end = ReasoningEnvelope.matchASCII(
                        Self.channelCloseBytes, in: utf8, at: index, limit: utf8.endIndex) {
                        return index..<end
                    }
                }
                index = utf8.index(after: index)
            }
            return nil
        }

        // Guard Gemma 4 closes on any `<|channel>` so non-thought channels stay intact.
        func containsOpeningGuard(in text: String, within range: Range<String.Index>) -> Bool {
            let utf8 = text.utf8
            var index = range.lowerBound
            while index < range.upperBound {
                if utf8[index] == UInt8(ascii: "<") {
                    if let tagBytes = xmlTagBytes {
                        switch ReasoningEnvelope.scanXMLOpen(tagBytes, in: text, at: index, limit: range.upperBound) {
                        case .matched: return true
                        case .noClosingBracketBeforeLimit: return false
                        case .noMatch: break
                        }
                    } else if ReasoningEnvelope.matchASCII(
                        Self.channelOpenBytes, in: utf8, at: index, limit: range.upperBound) != nil {
                        return true
                    }
                }
                index = utf8.index(after: index)
            }
            return false
        }
    }

    private enum XMLOpenMatch {
        case matched(String.Index)
        case noClosingBracketBeforeLimit
        case noMatch
    }

    private static let fencePrefixBytes = Array("```".utf8)

    /// The answer without reasoning, or nil when a reasoning block never
    /// closed. Reasoning only precedes the answer, so tags quoted later stay.
    /// A closing tag with no opening tag before it means the chat template
    /// opened the block, so everything before it is reasoning too.
    static func visibleText(_ text: String) -> String? {
        guard let firstPass = stripLeadingBlocks(in: text, from: text.startIndex) else {
            return nil
        }
        // Skip orphan-close stripping once a leading block was closed so quoted
        // closing tags inside the answer remain untouched.
        if firstPass.strippedAny {
            return firstPass.visible.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let orphanClose = earliestOrphanCloseRange(in: text) {
            guard let secondPass = stripLeadingBlocks(in: text, from: orphanClose.upperBound) else {
                return nil
            }
            return secondPass.visible.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripLeadingBlocks(
        in text: String,
        from start: String.Index
    ) -> (visible: String, strippedAny: Bool)? {
        var cursor = start
        var consumedFence = false
        var removed: [Range<String.Index>] = []

        while cursor < text.endIndex {
            cursor = skipWhitespace(in: text, from: cursor)
            if !consumedFence, let afterFence = matchCodeFenceOpener(in: text, at: cursor) {
                consumedFence = true
                cursor = afterFence
            }
            guard let (format, openEnd) = matchAnyOpen(in: text, at: cursor) else { break }
            guard let closeRange = format.firstClose(in: text, from: openEnd) else { return nil }
            removed.append(cursor..<closeRange.upperBound)
            cursor = closeRange.upperBound
        }

        guard !removed.isEmpty else {
            return (start == text.startIndex ? text : String(text[start...]), false)
        }
        return (removing(removed, from: text, startingAt: start), true)
    }

    private static func matchAnyOpen(in text: String, at index: String.Index) -> (Format, String.Index)? {
        for format in Format.allCases {
            if let openEnd = format.matchOpen(in: text, at: index) {
                return (format, openEnd)
            }
        }
        return nil
    }

    private static func earliestOrphanCloseRange(in text: String) -> Range<String.Index>? {
        var earliest: Range<String.Index>?
        for format in Format.allCases {
            guard let closeRange = format.firstClose(in: text, from: text.startIndex),
                !format.containsOpeningGuard(in: text, within: text.startIndex..<closeRange.lowerBound)
            else { continue }
            if earliest.map({ closeRange.lowerBound < $0.lowerBound }) ?? true {
                earliest = closeRange
            }
        }
        return earliest
    }

    private static func removing(
        _ ranges: [Range<String.Index>],
        from text: String,
        startingAt start: String.Index
    ) -> String {
        var result = ""
        var pieceStart = start
        for range in ranges {
            result.append(contentsOf: text[pieceStart..<range.lowerBound])
            pieceStart = range.upperBound
        }
        result.append(contentsOf: text[pieceStart...])
        return result
    }

    private static func scanXMLOpen(
        _ tagBytes: [UInt8],
        in text: String,
        at index: String.Index,
        limit: String.Index
    ) -> XMLOpenMatch {
        let utf8 = text.utf8
        guard index < limit, utf8[index] == UInt8(ascii: "<") else { return .noMatch }
        let afterLT = utf8.index(after: index)
        guard let afterTag = matchASCII(tagBytes, in: utf8, at: afterLT, limit: limit),
            afterTag < limit
        else { return .noMatch }
        if utf8[afterTag] == UInt8(ascii: ">") {
            return .matched(utf8.index(after: afterTag))
        }
        guard isWhitespace(in: text, at: afterTag) else { return .noMatch }
        var cursor = text.unicodeScalars.index(after: afterTag)
        while cursor < limit {
            if utf8[cursor] == UInt8(ascii: ">") {
                return .matched(utf8.index(after: cursor))
            }
            cursor = utf8.index(after: cursor)
        }
        return .noClosingBracketBeforeLimit
    }

    private static func matchXMLClose(_ tagBytes: [UInt8], in text: String, at index: String.Index) -> String.Index? {
        let utf8 = text.utf8
        guard index < utf8.endIndex, utf8[index] == UInt8(ascii: "<") else { return nil }
        let afterLT = utf8.index(after: index)
        guard afterLT < utf8.endIndex, utf8[afterLT] == UInt8(ascii: "/") else { return nil }
        let afterSlash = utf8.index(after: afterLT)
        guard let afterTag = matchASCII(tagBytes, in: utf8, at: afterSlash, limit: utf8.endIndex) else { return nil }
        let afterSpace = skipWhitespace(in: text, from: afterTag)
        guard afterSpace < utf8.endIndex, utf8[afterSpace] == UInt8(ascii: ">") else { return nil }
        return utf8.index(after: afterSpace)
    }

    private static func matchGemmaOpen(in text: String, at index: String.Index) -> String.Index? {
        let utf8 = text.utf8
        guard var cursor = matchASCII(Format.channelOpenBytes, in: utf8, at: index, limit: utf8.endIndex) else {
            return nil
        }
        while cursor < utf8.endIndex, utf8[cursor] == UInt8(ascii: " ") || utf8[cursor] == UInt8(ascii: "\t") {
            cursor = utf8.index(after: cursor)
        }
        guard let afterThought = matchASCII(Format.thoughtBytes, in: utf8, at: cursor, limit: utf8.endIndex) else {
            return nil
        }
        if afterThought < utf8.endIndex, isWordScalar(text.unicodeScalars[afterThought]) {
            return nil
        }
        return afterThought
    }

    private static func matchCodeFenceOpener(in text: String, at index: String.Index) -> String.Index? {
        let utf8 = text.utf8
        guard var cursor = matchASCII(fencePrefixBytes, in: utf8, at: index, limit: utf8.endIndex) else {
            return nil
        }
        while cursor < utf8.endIndex, isASCIILetter(utf8[cursor]) {
            cursor = utf8.index(after: cursor)
        }
        return skipWhitespace(in: text, from: cursor)
    }

    private static func matchASCII(
        _ lowercaseBytes: [UInt8],
        in utf8: String.UTF8View,
        at index: String.Index,
        limit: String.Index
    ) -> String.Index? {
        var cursor = index
        for expected in lowercaseBytes {
            guard cursor < limit else { return nil }
            let byte = utf8[cursor]
            let lowered = (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z")) ? byte + 32 : byte
            guard lowered == expected else { return nil }
            cursor = utf8.index(after: cursor)
        }
        return cursor
    }

    private static func skipWhitespace(in text: String, from index: String.Index) -> String.Index {
        var cursor = index
        let scalars = text.unicodeScalars
        while cursor < scalars.endIndex, scalars[cursor].properties.isWhitespace {
            cursor = scalars.index(after: cursor)
        }
        return cursor
    }

    private static func isWhitespace(in text: String, at index: String.Index) -> Bool {
        text.unicodeScalars[index].properties.isWhitespace
    }

    private static func isASCIILetter(_ byte: UInt8) -> Bool {
        (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
            || (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z"))
    }

    private static func isWordScalar(_ scalar: UnicodeScalar) -> Bool {
        if scalar == "_" || scalar == "\u{200C}" || scalar == "\u{200D}" { return true }
        let properties = scalar.properties
        if properties.isAlphabetic || properties.numericType != nil { return true }
        switch properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark, .connectorPunctuation:
            return true
        default:
            return false
        }
    }
}
