import Foundation

/// Where an audio stream originates.
public enum AudioChannel: String, Codable, Sendable, CaseIterable {
    /// The local user's microphone.
    case microphone
    /// Remote participants, captured via a per-app Core Audio process tap (macOS).
    case system
    /// A room microphone in hybrid meetings (e.g. an iPhone via Continuity).
    case room
}

/// A chunk of PCM audio flowing through the capture pipeline.
public struct AudioChunk: Sendable {
    public let channel: AudioChannel
    public let samples: [Float]
    public let sampleRate: Double
    /// Seconds since the recording session started.
    public let timestamp: TimeInterval
    /// Silence that fills a capture gap, such as a device change, and not something the microphone heard.
    public let isPadding: Bool
    /// Silence produced while the microphone is locally muted for this session.
    public let isMuted: Bool

    public init(
        channel: AudioChannel,
        samples: [Float],
        sampleRate: Double,
        timestamp: TimeInterval,
        isPadding: Bool = false,
        isMuted: Bool = false
    ) {
        self.channel = channel
        self.samples = samples
        self.sampleRate = sampleRate
        self.timestamp = timestamp
        self.isPadding = isPadding
        self.isMuted = isMuted
    }

    public var duration: TimeInterval {
        guard sampleRate > 0 else { return 0 }
        return Double(samples.count) / sampleRate
    }
}
