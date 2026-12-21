import Foundation
import SpeechCore

/// A source of audio. `MicrophoneSource` (AVAudioEngine) is the only implementation.
public protocol AudioCaptureSource: Sendable {
    var channel: AudioChannel { get }
    /// Starts capture. The stream finishes on `stop()` and throws on device errors.
    func start() async throws -> AsyncThrowingStream<AudioChunk, Error>
    func stop() async
    /// Mutes or unmutes capture locally; takes effect on the next buffer.
    func setMuted(_ value: Bool)
}

/// Optional producer-side authority. Legacy/external sources remain valid but
/// cannot claim known accepted/rejected counts. Notifications carry no PCM.
public protocol CaptureReportingSource: AudioCaptureSource {
    var captureReport: CaptureChannelReport { get }
    func setCaptureFailureHandler(_ handler: @escaping @Sendable () -> Void)
}
