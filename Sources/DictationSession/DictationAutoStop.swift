import Foundation
import LocalModelStore
import DictationKit
import LiveSpeech

/// Off by default. Only a dictation started with a tap stops itself; a held
/// key or button already ends capture on release.
enum DictationAutoStop {
    static let defaultsKey = "dictationAutoStop"
    static let pauseKey = "dictationAutoStopPause"
    static let pauses: [TimeInterval] = [1.5, 2, 3]
    static let defaultPause: TimeInterval = 2

    static func isEnabled(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: defaultsKey)
    }

    static func pause(in defaults: UserDefaults) -> TimeInterval {
        let stored = defaults.double(forKey: pauseKey)
        return pauses.contains(stored) ? stored : defaultPause
    }

    /// Uses the speech gate's verified detector; a missing model means no auto-stop.
    static func silero(
        acquire: @escaping @Sendable () async throws -> AcquiredSpeechDetector,
        pause: TimeInterval, onPause: @escaping @Sendable () -> Void
    ) -> DictationPauseDetector {
        DictationPauseDetector(pause: pause, load: {
            let acquired = try await acquire()
            return { chunk in heard(in: try await acquired.detector.process(chunk)) }
        }, onPause: onPause)
    }

    /// Speech wins over a reset in the same batch; a batch with no frame says nothing unless it reset.
    static func heard(in batch: VoiceActivityBatch) -> DictationPauseDetector.Heard? {
        if DictationSpeechGate.heardSpeech(batch) { return .speech }
        if batch.didResetForDiscontinuity { return .reset }
        return batch.observations.isEmpty ? nil : .silence
    }
}
