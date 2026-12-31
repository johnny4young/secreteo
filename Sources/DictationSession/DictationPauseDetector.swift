import Foundation
import os
import DictationKit
import SpeechCore

/// Watches a copy of the admitted PCM for a pause after speech, off the
/// capture callback. It reports at most once and never early: a dropped chunk
/// or a detector failure turns it off for the session, and silence counts only
/// from `arm()`, once the speech model is ready.
final class DictationPauseDetector: Sendable {
    enum Heard: Sendable, Equatable {
        case speech
        case silence
        /// The detector lost its context across a gap or a rate change, so the silence before it proves nothing.
        case reset

        init(speech: Bool) { self = speech ? .speech : .silence }
    }

    /// Nil when the chunk completed no detector frame, so it is not evidence of silence.
    typealias Detector = @Sendable (AudioChunk) async throws -> Heard?

    static let capacity = DictationSpeechGate.capacity

    private struct ClockState: Sendable {
        var offered: TimeInterval = 0
        var armedAt: TimeInterval?
        var reported = false
        var heardSpeech = false
    }

    private let continuation: AsyncStream<AudioChunk>.Continuation
    private let dropped = OSAllocatedUnfairLock(initialState: false)
    /// Audio time offered so far, where the pause clock may start, and whether a pause already fired.
    private let clock = OSAllocatedUnfairLock(initialState: ClockState())
    private let analysis: Task<Void, Never>

    init(
        pause: TimeInterval,
        load: @escaping @Sendable () async throws -> Detector,
        onPause: @escaping @Sendable () -> Void
    ) {
        let (stream, continuation) = AsyncStream.makeStream(
            of: AudioChunk.self, bufferingPolicy: .bufferingNewest(Self.capacity))
        self.continuation = continuation
        let dropped = dropped
        let clock = clock
        analysis = Task {
            guard let detect = try? await load() else { return }
            var lastSpeechEnd: TimeInterval?
            do {
                for await chunk in stream {
                    try Task.checkCancellation()
                    guard !dropped.withLock({ $0 }), chunk.sampleRate > 0 else { return }
                    let end = chunk.timestamp + Double(chunk.samples.count) / chunk.sampleRate
                    // Device-change padding and locally muted holds carry zeroed samples on a continuous clock.
                    guard let heard = (chunk.isPadding || chunk.isMuted) ? .reset : try await detect(chunk) else {
                        continue
                    }
                    switch heard {
                    case .speech:
                        lastSpeechEnd = end
                        clock.withLock { $0.heardSpeech = true }
                    case .reset:
                        // The pause is counted again from here, and still only after speech.
                        if lastSpeechEnd != nil { lastSpeechEnd = end }
                    case .silence:
                        guard let lastSpeechEnd else { continue }
                        let shouldNotify = clock.withLock { state -> Bool in
                            guard !state.reported, let armedAt = state.armedAt,
                                  end - max(lastSpeechEnd, armedAt) >= pause
                            else { return false }
                            state.reported = true
                            return true
                        }
                        if shouldNotify { onPause() }
                    }
                }
            } catch {
                return
            }
        }
    }

    /// Called from the capture pump; never blocks it.
    func offer(_ chunk: AudioChunk) {
        if chunk.sampleRate > 0 {
            let end = chunk.timestamp + Double(chunk.samples.count) / chunk.sampleRate
            clock.withLock { $0.offered = max($0.offered, end) }
        }
        if case .dropped = continuation.yield(chunk) {
            dropped.withLock { $0 = true }
        }
    }

    /// Speech so far, ahead of the captions. False also when the detector could not run.
    var heardSpeech: Bool { clock.withLock { $0.heardSpeech } }

    var isArmed: Bool { clock.withLock { $0.armedAt != nil } }

    /// Starts the pause clock at the audio offered so far; earlier silence never counts.
    func arm() {
        clock.withLock { if $0.armedAt == nil { $0.armedAt = $0.offered } }
    }

    /// Restarts the pause clock from the audio offered so far when a pause was suppressed while muted.
    func rearm() {
        clock.withLock { state in
            guard state.armedAt != nil else { return }
            state.armedAt = state.offered
            state.reported = false
        }
    }

    func cancel() {
        continuation.finish()
        analysis.cancel()
    }
}

/// The session's analyses over the same copy of admitted PCM.
struct DictationSessionAnalysis: Sendable {
    var gate: DictationSpeechGate?
    var pause: DictationPauseDetector?
    var tail = DictationTrailingSilence()
    var finalAudio: DictationFinalAudioBuffer?

    func offer(_ chunk: AudioChunk) {
        gate?.offer(chunk)
        pause?.offer(chunk)
        tail.offer(chunk)
        finalAudio?.offer(chunk)
    }

    func cancel() {
        gate?.cancel()
        pause?.cancel()
        finalAudio?.clear()
    }
}
