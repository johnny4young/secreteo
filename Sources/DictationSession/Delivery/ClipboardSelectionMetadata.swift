import AppKit
import Foundation

/// Text read from a synthetic ⌘C, along with whether the editor flagged an empty selection.
struct CopiedSelection: Equatable, Sendable {
    let text: String
    let isFromEmptySelection: Bool
}

/// Parses editor-supplied pasteboard metadata that distinguishes a real selection
/// from an editor's empty-selection copy-line fallback (VS Code / Electron / Chromium).
enum ClipboardSelectionMetadata {
    static let vsCodeEditorDataType = NSPasteboard.PasteboardType("vscode-editor-data")
    static let chromiumWebCustomDataType = NSPasteboard.PasteboardType("org.chromium.web-custom-data")

    private struct VSCodeEditorData: Decodable {
        let isFromEmptySelection: Bool?
    }

    @MainActor
    static func isFromEmptySelection(on pasteboard: NSPasteboard) -> Bool {
        if let direct = pasteboard.data(forType: vsCodeEditorDataType),
           isEmptySelectionVSCodeJSON(direct) {
            return true
        }
        if let custom = pasteboard.data(forType: chromiumWebCustomDataType),
           isEmptySelectionChromiumCustomData(custom) {
            return true
        }
        return false
    }

    static func isEmptySelectionVSCodeJSON(_ data: Data) -> Bool {
        guard let decoded = try? JSONDecoder().decode(VSCodeEditorData.self, from: data) else { return false }
        return decoded.isFromEmptySelection == true
    }

    /// Reads Chromium's `base::Pickle` custom-data map (little-endian `payloadSize`,
    /// `entryCount`, then 4-byte-aligned UTF-16LE `(key, value)` pairs).
    static func isEmptySelectionChromiumCustomData(_ data: Data) -> Bool {
        guard data.count >= 8 else { return false }
        guard let payloadSize = readUInt32(from: data, at: 0),
              Int(payloadSize) <= data.count - 4 else { return false }
        let payloadEnd = 4 + Int(payloadSize)
        guard payloadEnd >= 8,
              let entryCount = readUInt32(from: data, at: 4) else { return false }
        var offset = 8
        // Every entry needs at least two 4-byte length prefixes.
        guard Int(entryCount) <= (payloadEnd - offset) / 8 else { return false }
        for _ in 0..<Int(entryCount) {
            guard let key = readString16(from: data, offset: &offset, limit: payloadEnd),
                  let value = readString16(from: data, offset: &offset, limit: payloadEnd) else {
                return false
            }
            if key == "vscode-editor-data", isEmptySelectionVSCodeJSON(Data(value.utf8)) {
                return true
            }
        }
        return false
    }

    private static func readUInt32(from data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, data.count - offset >= 4 else { return nil }
        let start = data.startIndex + offset
        let byte0 = UInt32(data[start])
        let byte1 = UInt32(data[start + 1]) << 8
        let byte2 = UInt32(data[start + 2]) << 16
        let byte3 = UInt32(data[start + 3]) << 24
        return byte0 | byte1 | byte2 | byte3
    }

    private static func readString16(from data: Data, offset: inout Int, limit: Int) -> String? {
        guard limit - offset >= 4, let codeUnits = readUInt32(from: data, at: offset) else { return nil }
        offset += 4
        let remaining = limit - offset
        guard Int(codeUnits) <= remaining / 2 else { return nil }
        let byteLength = Int(codeUnits) * 2
        let alignedLength = (byteLength + 3) & ~3
        guard alignedLength <= remaining else { return nil }
        let start = data.startIndex + offset
        let slice = data[start..<(start + byteLength)]
        guard let decoded = String(bytes: slice, encoding: .utf16LittleEndian) else { return nil }
        offset += alignedLength
        return decoded
    }
}
