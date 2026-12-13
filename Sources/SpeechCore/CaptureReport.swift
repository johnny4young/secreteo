import Foundation

/// Content-free capture authority, independent of processing and media health.
public enum CaptureFailure: String, Codable, Sendable {
    case overloaded
    case invalidFormat
    case sourceFailed
    case cancelled
}

public struct CaptureChannelReport: Codable, Equatable, Sendable {
    public let channel: AudioChannel
    /// Counts include timeline padding. Nil means the producer cannot prove it.
    public let acceptedFrames: Int64?
    public let paddingFrames: Int64?
    /// Frames rejected at admission, not an estimate of later unrecorded time.
    public let rejectedFrames: Int64?
    /// Successful native appends only; nil after an ambiguous native write error.
    public let writtenFrames: Int64?
    public let failure: CaptureFailure?
    public let publicationFailed: Bool

    public init(
        channel: AudioChannel, acceptedFrames: Int64? = nil,
        paddingFrames: Int64? = nil, rejectedFrames: Int64? = nil,
        writtenFrames: Int64? = nil, failure: CaptureFailure? = nil,
        publicationFailed: Bool = false
    ) {
        self.channel = channel
        self.acceptedFrames = acceptedFrames
        self.paddingFrames = paddingFrames
        self.rejectedFrames = rejectedFrames
        self.writtenFrames = writtenFrames
        self.failure = failure
        self.publicationFailed = publicationFailed
    }
}
