import Foundation
import os
import SpeechCore

/// Bounded session-only 16 kHz PCM accumulator for the post-stop batch pass.
/// Never touches disk or logs; clears on take, overflow, cancel, or sleep.
final class DictationFinalAudioBuffer: Sendable {
    static let targetSampleRate = 16_000.0
    static let defaultMaximumSeconds = 45
    /// Quarter-second silence bridge retained per contiguous muted span so long holds cannot exhaust the 45 s cap.
    static let mutedBridgeSamples = 4_000

    private struct State: Sendable {
        var samples: [Float] = []
        var resampler = StreamingLinearResampler()
        var mutedSamplesInCurrentSpan = 0
        var overflowed = false
        var cleared = false
    }

    private let maximumSamples: Int
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(maximumSeconds: Int = defaultMaximumSeconds) {
        maximumSamples = max(0, maximumSeconds) * Int(Self.targetSampleRate)
    }

    func offer(_ chunk: AudioChunk) {
        guard !chunk.samples.isEmpty else { return }
        state.withLock { state in
            guard !state.overflowed, !state.cleared, maximumSamples > 0 else { return }
            let remaining = maximumSamples - state.samples.count
            guard remaining > 0 else {
                Self.drop(&state, overflowed: true)
                return
            }
            if chunk.isMuted {
                Self.offerMuted(chunk, remaining: remaining, state: &state)
                return
            }
            state.mutedSamplesInCurrentSpan = 0
            let sanitized = chunk.samples.allSatisfy(\.isFinite)
                ? chunk.samples
                : chunk.samples.map { $0.isFinite ? $0 : 0 }
            // Allow 1 extra sample so exact-cap checks see the overflow rather than a geometry throw.
            guard let resampled = try? state.resampler.resample(
                sanitized,
                from: chunk.sampleRate,
                to: Self.targetSampleRate,
                maximumOutputSamples: remaining + 1),
                state.samples.count + resampled.count <= maximumSamples
            else {
                Self.drop(&state, overflowed: true)
                return
            }
            state.samples.append(contentsOf: resampled)
        }
    }

    private static func offerMuted(_ chunk: AudioChunk, remaining: Int, state: inout State) {
        guard chunk.sampleRate.isFinite, chunk.sampleRate > 0 else {
            drop(&state, overflowed: true)
            return
        }
        state.resampler.reset()
        let availableBridge = mutedBridgeSamples - state.mutedSamplesInCurrentSpan
        guard availableBridge > 0 else { return }
        let scaled = (Double(chunk.samples.count) * targetSampleRate / chunk.sampleRate).rounded()
        guard scaled.isFinite, scaled >= 0 else {
            drop(&state, overflowed: true)
            return
        }
        let bridgeCount = min(availableBridge, Int(min(Double(mutedBridgeSamples), scaled)))
        guard bridgeCount <= remaining else {
            drop(&state, overflowed: true)
            return
        }
        if bridgeCount > 0 {
            state.samples.append(contentsOf: repeatElement(0, count: bridgeCount))
            state.mutedSamplesInCurrentSpan += bridgeCount
        }
    }

    func takeSamples() -> [Float]? {
        state.withLock { state in
            defer { Self.drop(&state, overflowed: state.overflowed, cleared: true) }
            guard !state.overflowed, !state.cleared, !state.samples.isEmpty else { return nil }
            return state.samples
        }
    }

    func clear() {
        state.withLock { state in
            Self.drop(&state, overflowed: state.overflowed, cleared: true)
        }
    }

    private static func drop(_ state: inout State, overflowed: Bool, cleared: Bool = false) {
        state.overflowed = overflowed
        if cleared { state.cleared = true }
        state.mutedSamplesInCurrentSpan = 0
        state.samples.removeAll(keepingCapacity: false)
        state.resampler.reset()
    }
}
