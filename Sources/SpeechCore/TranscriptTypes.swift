import Foundation

/// Ephemeral live-stream semantics. Absent means the existing append-only
/// delta contract; owned tokens specify joining without text-based deduplication.
/// Range revisions may update a preview but cannot become
/// canonical transcript evidence until finalized.
public enum LiveTranscriptUpdateMode: String, Codable, Sendable {
    case rangeRevision
    /// Replaceable producer-owned suffix. Empty text explicitly clears it;
    /// a leading space preserves its joining boundary without overlap guesses.
    case tokenPreview
    /// Tokens whose replay ownership was resolved by the producer. Textual
    /// suffix/prefix matching must not delete an admitted spoken repetition.
    case tokenDelta
    /// The first owned token continues the preceding word (SentencePiece).
    case tokenContinuation
}

/// A segment of transcribed speech, attributed to a speaker and a channel.
/// The `speakerID` may be nil while diarization is still resolving; the
/// channel is always known at capture time.
public struct TranscriptSegment: Codable, Sendable, Identifiable {
    public let id: UUID
    public let meetingID: MeetingID
    public var speakerID: SpeakerID?
    public let channel: AudioChannel
    public var text: String
    /// BCP-47 language tag of the spoken text (e.g. "en", "es").
    public var language: String?
    public let startTime: TimeInterval
    public let endTime: TimeInterval
    public var confidence: Double?
    /// Whether this segment is a live partial (may still change) or final.
    public var isFinal: Bool
    /// Present only while transporting a range-revising live engine result.
    /// Storage adapters intentionally persist transcript facts, not this
    /// transient preview instruction.
    public var liveUpdateMode: LiveTranscriptUpdateMode?

    private enum CodingKeys: String, CodingKey {
        case id, meetingID, speakerID, channel, text, language
        case startTime, endTime, confidence, isFinal
    }

    public init(
        id: UUID = UUID(),
        meetingID: MeetingID,
        speakerID: SpeakerID? = nil,
        channel: AudioChannel,
        text: String,
        language: String? = nil,
        startTime: TimeInterval,
        endTime: TimeInterval,
        confidence: Double? = nil,
        isFinal: Bool = false,
        liveUpdateMode: LiveTranscriptUpdateMode? = nil
    ) {
        self.id = id
        self.meetingID = meetingID
        self.speakerID = speakerID
        self.channel = channel
        self.text = text
        self.language = language
        self.startTime = startTime
        self.endTime = endTime
        self.confidence = confidence
        self.isFinal = isFinal
        self.liveUpdateMode = liveUpdateMode
    }
}
