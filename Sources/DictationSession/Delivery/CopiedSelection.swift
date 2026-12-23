import AppKit

/// Text read from a synthetic ⌘C, with what the editor says about its selection.
struct CopiedSelection: Equatable, Sendable {
    let text: String
    /// VS Code's own answer to whether nothing was selected; nil when the editor does not say.
    var isFromEmptySelection: Bool?
    var hasSeveralCursors = false
}

extension CopiedSelection {
    /// Many editors copy the current line, with its line break, when nothing is selected.
    /// VS Code never says so for several cursors, even when all of them are empty.
    var mayBeUnselectedLines: Bool {
        guard text.last?.isNewline == true else { return false }
        return hasSeveralCursors
            || isFromEmptySelection == nil && !text.dropLast().contains(where: \.isNewline)
    }

    static let webCustomDataType = NSPasteboard.PasteboardType("org.chromium.web-custom-data")

    /// Chromium packs a page's custom clipboard types into one UTF-16 blob. Quotes inside a JSON
    /// string are escaped there, so copied text that contains the field name never matches.
    private static func contains(_ json: String, in webCustomData: Data) -> Bool {
        json.data(using: .utf16LittleEndian).flatMap { webCustomData.range(of: $0) } != nil
    }

    @MainActor
    init?(from pasteboard: NSPasteboard) {
        guard let text = pasteboard.string(forType: .string) else { return nil }
        let metadata = pasteboard.data(forType: Self.webCustomDataType) ?? Data()
        self.init(
            text: text,
            isFromEmptySelection: [true, false].first {
                Self.contains("\"isFromEmptySelection\":\($0)", in: metadata)
            },
            hasSeveralCursors: Self.contains("\"multicursorText\":[", in: metadata))
    }
}
