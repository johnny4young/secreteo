import AppKit

/// Text read from a synthetic ⌘C, with what the editor says about its selection.
struct CopiedSelection: Equatable, Sendable {
    let text: String
    /// VS Code's own answer to whether nothing was selected; nil when the editor does not say.
    var isFromEmptySelection: Bool?
}

extension CopiedSelection {
    static let webCustomDataType = NSPasteboard.PasteboardType("org.chromium.web-custom-data")

    /// Chromium packs a page's custom clipboard types into one UTF-16 blob. Quotes inside a JSON
    /// string are escaped there, so copied text that contains the field name never matches.
    static func isFromEmptySelection(webCustomData data: Data) -> Bool? {
        [true, false].first { value in
            "\"isFromEmptySelection\":\(value)".data(using: .utf16LittleEndian)
                .flatMap { data.range(of: $0) } != nil
        }
    }

    @MainActor
    init?(from pasteboard: NSPasteboard) {
        guard let text = pasteboard.string(forType: .string) else { return nil }
        self.init(
            text: text,
            isFromEmptySelection: pasteboard.data(forType: Self.webCustomDataType)
                .flatMap(Self.isFromEmptySelection(webCustomData:)))
    }
}
