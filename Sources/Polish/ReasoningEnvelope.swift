import Foundation

/// Separates the private reasoning that a local model may emit (`<think>`,
/// `<thinking>`, `<thought>` or Gemma 4's thought channel) from the answer it
/// actually returns.
enum ReasoningEnvelope {
    private struct Format {
        let leadingBlock, leadingOpen, opening, closing: NSRegularExpression?

        /// `guardedBy` is the earlier opening that makes a closing tag not an orphan.
        init(open: String, close: String, guardedBy: String? = nil) {
            let fenceOpener = #"^\s*(?:```[A-Za-z]*\s*)?"#
            leadingBlock = expression(fenceOpener + "(" + open + ".*?" + close + ")")
            leadingOpen = expression(fenceOpener + open)
            opening = expression(guardedBy ?? open)
            closing = expression(close)
        }
    }

    // Every Gemma channel ends with the same token, so any channel guards it.
    private static let formats = [
        Format(open: #"<think(?:ing)?(?:\s[^>]*)?>"#, close: #"</think(?:ing)?\s*>"#),
        Format(open: #"<thought(?:\s[^>]*)?>"#, close: #"</thought\s*>"#),
        Format(open: #"<\|channel>[ \t]*thought(?!\w)"#, close: #"<channel\|>"#, guardedBy: #"<\|channel>"#)
    ]

    /// The answer without reasoning, or nil when a reasoning block never
    /// closed. Reasoning only precedes the answer. A closing tag with no
    /// opening tag before it means the chat template opened the block, so
    /// everything before it is reasoning too. Tags that `source` already
    /// holds are content, and nil also covers an answer with more of them.
    static func visibleText(_ text: String, source: String = "") -> String? {
        let blocks = formats.filter { range(of: $0.leadingOpen, in: source) == nil }
        let orphans = formats.filter { count($0.closing, in: source) == 0 }
        guard var visible = removingLeadingBlocks(text, of: blocks) else { return nil }
        if let end = orphanCloseEnd(in: visible, of: orphans) {
            guard let answer = removingLeadingBlocks(String(visible[end...]), of: blocks) else { return nil }
            visible = answer
        }
        // An extra copy of the user's closing tag may be reasoning or a quote.
        let isAmbiguous = formats.contains { format in
            let own = count(format.closing, in: source)
            return own > 0 && count(format.closing, in: visible) > own
        }
        return isAmbiguous ? nil : visible.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func removingLeadingBlocks(_ text: String, of formats: [Format]) -> String? {
        var visible = text
        while let block = formats.lazy.compactMap({ range(of: $0.leadingBlock, in: visible, group: 1) }).first {
            visible.removeSubrange(block)
        }
        return formats.contains { range(of: $0.leadingOpen, in: visible) != nil } ? nil : visible
    }

    // The last one wins: reasoning can name another format's closing tag.
    private static func orphanCloseEnd(in text: String, of formats: [Format]) -> String.Index? {
        let closes = formats.compactMap { format -> Range<String.Index>? in
            guard let close = range(of: format.closing, in: text),
                range(of: format.opening, in: String(text[..<close.lowerBound])) == nil
            else { return nil }
            return close
        }
        return closes.max { $0.lowerBound < $1.lowerBound }?.upperBound
    }

    private static func expression(_ pattern: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators])
    }

    private static func count(_ expression: NSRegularExpression?, in text: String) -> Int {
        expression?.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text)) ?? 0
    }

    private static func range(
        of expression: NSRegularExpression?, in text: String, group: Int = 0
    ) -> Range<String.Index>? {
        let whole = NSRange(text.startIndex..., in: text)
        return expression?.firstMatch(in: text, range: whole).flatMap { Range($0.range(at: group), in: text) }
    }
}
