import Foundation

/// Separates the private reasoning that a local model may emit (`<think>`,
/// `<thinking>`, `<thought>` or Gemma 4's thought channel) from the answer it
/// actually returns.
enum ReasoningEnvelope {
    // `guardedBy` is the earlier opening that makes a closing tag not an orphan.
    // Every Gemma channel ends with the same token, so any channel guards it.
    private static let formats = [
        (open: #"<think(?:ing)?(?:\s[^>]*)?>"#, close: #"</think(?:ing)?\s*>"#, guardedBy: String?.none),
        (open: #"<thought(?:\s[^>]*)?>"#, close: #"</thought\s*>"#, guardedBy: nil),
        (open: #"<\|channel>[ \t]*thought(?!\w)"#, close: #"<channel\|>"#, guardedBy: #"<\|channel>"#),
    ]
    private static let fenceOpener = #"^\s*(?:```[A-Za-z]*\s*)?"#
    private static let leadingBlock = expression(
        fenceOpener + "(" + formats.map { $0.open + ".*?" + $0.close }.joined(separator: "|") + ")")
    private static let leadingOpen = expression(
        fenceOpener + "(?:" + formats.map(\.open).joined(separator: "|") + ")")
    private static let orphans = formats.map {
        (opening: expression($0.guardedBy ?? $0.open), closing: expression($0.close))
    }

    /// The answer without reasoning, or nil when a reasoning block never
    /// closed. Reasoning only precedes the answer, so tags quoted later stay.
    /// A closing tag with no opening tag before it means the chat template
    /// opened the block, so everything before it is reasoning too.
    static func visibleText(_ text: String) -> String? {
        guard var visible = removingLeadingBlocks(text) else { return nil }
        // Once a leading block has closed, a later closing tag is quoted text.
        if visible == text, let end = orphanCloseEnd(in: text) {
            guard let answer = removingLeadingBlocks(String(text[end...])) else { return nil }
            visible = answer
        }
        return visible.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func removingLeadingBlocks(_ text: String) -> String? {
        var visible = text
        while let block = range(of: leadingBlock, in: visible, group: 1) {
            visible.removeSubrange(block)
        }
        return range(of: leadingOpen, in: visible) == nil ? visible : nil
    }

    private static func orphanCloseEnd(in text: String) -> String.Index? {
        let closes = orphans.compactMap { format -> Range<String.Index>? in
            guard let close = range(of: format.closing, in: text),
                range(of: format.opening, in: String(text[..<close.lowerBound])) == nil
            else { return nil }
            return close
        }
        return closes.min { $0.lowerBound < $1.lowerBound }?.upperBound
    }

    private static func expression(_ pattern: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators])
    }

    private static func range(
        of expression: NSRegularExpression?, in text: String, group: Int = 0
    ) -> Range<String.Index>? {
        let whole = NSRange(text.startIndex..., in: text)
        return expression?.firstMatch(in: text, range: whole).flatMap { Range($0.range(at: group), in: text) }
    }
}
