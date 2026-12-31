import Foundation

/// Reads newline-delimited frames from a byte stream with a hard per-line byte cap.
/// Lines exceeding `maxLineBytes` are drained through the next newline (or EOF)
/// without retaining their bytes.
struct MCPStdioLineReader {
    enum Line: Equatable, Sendable {
        case text(String)
        case tooLarge
        case invalidUTF8
    }

    static let defaultChunkSize = 64 * 1024

    private let maxLineBytes: Int
    private let readChunk: () -> [UInt8]?
    private var pending: [UInt8] = []
    private var pendingOffset = 0
    private var reachedEOF = false

    init(
        fileDescriptor: Int32 = STDIN_FILENO,
        maxLineBytes: Int = MCPServer.maxLineBytes,
        chunkSize: Int = MCPStdioLineReader.defaultChunkSize
    ) {
        let clampedChunkSize = max(1, chunkSize)
        self.init(maxLineBytes: maxLineBytes) {
            Self.readBytes(from: fileDescriptor, maxCount: clampedChunkSize)
        }
    }

    init(maxLineBytes: Int = MCPServer.maxLineBytes, readChunk: @escaping () -> [UInt8]?) {
        self.maxLineBytes = max(0, maxLineBytes)
        self.readChunk = readChunk
    }

    mutating func nextLine() -> Line? {
        var buffer: [UInt8] = []
        var discarding = false

        while fillPending() {
            if let newlineIndex = pending[pendingOffset...].firstIndex(of: 0x0A) {
                return finishLine(upTo: newlineIndex, buffer: &buffer, discarding: discarding)
            }
            consumeRemainingPending(into: &buffer, discarding: &discarding)
        }

        if discarding { return .tooLarge }
        return buffer.isEmpty ? nil : Self.decode(buffer)
    }

    private mutating func fillPending() -> Bool {
        if pendingOffset < pending.count { return true }
        guard !reachedEOF else { return false }
        guard let chunk = readChunk(), !chunk.isEmpty else {
            reachedEOF = true
            return false
        }
        pending = chunk
        pendingOffset = 0
        return true
    }

    private mutating func finishLine(upTo newlineIndex: Int, buffer: inout [UInt8], discarding: Bool) -> Line {
        let segment = pending[pendingOffset..<newlineIndex]
        pendingOffset = newlineIndex + 1
        if pendingOffset == pending.count {
            pending.removeAll(keepingCapacity: false)
            pendingOffset = 0
        }
        guard !discarding, segment.count <= maxLineBytes - buffer.count else {
            return .tooLarge
        }
        buffer.append(contentsOf: segment)
        return Self.decode(buffer)
    }

    private mutating func consumeRemainingPending(into buffer: inout [UInt8], discarding: inout Bool) {
        if !discarding {
            let segment = pending[pendingOffset...]
            if segment.count > maxLineBytes - buffer.count {
                buffer.removeAll(keepingCapacity: false)
                discarding = true
            } else {
                buffer.append(contentsOf: segment)
            }
        }
        pending.removeAll(keepingCapacity: false)
        pendingOffset = 0
    }

    private static func decode(_ bytes: [UInt8]) -> Line {
        let slice = bytes.last == 0x0D ? bytes.dropLast() : bytes[...]
        guard let text = String(bytes: slice, encoding: .utf8) else {
            return .invalidUTF8
        }
        return .text(text)
    }

    private static func readBytes(from fileDescriptor: Int32, maxCount: Int) -> [UInt8]? {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: maxCount) { buffer in
            guard let baseAddress = buffer.baseAddress else { return nil }
            while true {
                let count = Darwin.read(fileDescriptor, baseAddress, buffer.count)
                if count > 0 { return Array(buffer.prefix(count)) }
                if count == 0 || errno != EINTR { return nil }
            }
        }
    }
}
