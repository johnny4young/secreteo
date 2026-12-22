import Foundation
import DictationKit
import SpeechCore

/// Pure capture-edge policy. The minimum is measured from the moment the
/// first nonempty microphone buffer arrives, never from model preparation or panel
/// presentation, so a slow cold start cannot turn a tap into a valid capture.
struct DictationCapturePolicy {
    static let minimumCapture: TimeInterval = 0.75
    /// Push-to-talk holds already proved intent, so short replies ("Sí", "OK") are not dropped.
    static let minimumHoldCapture: TimeInterval = 0.25

    enum FinishDecision: Equatable {
        case cancel
        case stopAfterTail
    }

    static func finishDecision(
        captureStartedAt: Date?, now: Date, isHeld: Bool = false
    ) -> FinishDecision {
        let minimum = isHeld ? minimumHoldCapture : minimumCapture
        guard let captureStartedAt,
            now.timeIntervalSince(captureStartedAt) >= minimum
        else { return .cancel }
        return .stopAfterTail
    }
}

/// The relay also holds speech captured while the model loads. Its bound is
/// queued audio time; the chunk count is only a backstop.
enum DictationRelayPolicy {
    // Room for 30 s of 128-frame buffers at 48 kHz, so the time bound decides first.
    static let capacity = 16_384
    static let backlogLimit: TimeInterval = 30

    /// Tracks exact FIFO queued duration across mixed hardware buffer sizes (e.g. 4096 + 704 frames at 48 kHz).
    struct Backlog: Sendable {
        private var entries: [(frames: Int, sampleRate: Double)] = []
        private var head = 0
        private var fixedSampleRate: Double?
        private var queuedFrames = 0
        private var fallbackSeconds: TimeInterval = 0

        var queuedSeconds: TimeInterval {
            if let fixedSampleRate {
                return Double(queuedFrames) / fixedSampleRate
            }
            return fallbackSeconds
        }

        mutating func admit(
            _ result: AsyncStream<AudioChunk>.Continuation.YieldResult, chunk: AudioChunk
        ) -> Bool {
            guard case .enqueued(let remaining) = result else { return false }
            let queuedCount = max(1, capacity - remaining)
            let previouslyQueued = entries.count - head
            let retained = min(previouslyQueued, queuedCount - 1)
            let consumed = previouslyQueued - retained
            if consumed > 0 {
                for index in head..<(head + consumed) {
                    let removed = entries[index]
                    if fixedSampleRate != nil {
                        queuedFrames -= removed.frames
                    } else {
                        fallbackSeconds -= Double(removed.frames) / removed.sampleRate
                    }
                }
                head += consumed
                if head == entries.count {
                    entries.removeAll(keepingCapacity: true)
                    head = 0
                    fixedSampleRate = nil
                    queuedFrames = 0
                    fallbackSeconds = 0
                } else if head >= 1024, head * 2 >= entries.count {
                    entries.removeFirst(head)
                    head = 0
                }
            }
            let entry = (frames: chunk.samples.count, sampleRate: chunk.sampleRate)
            if entries.count == head {
                fixedSampleRate = chunk.sampleRate
                queuedFrames = entry.frames
                fallbackSeconds = 0
            } else if let rate = fixedSampleRate, rate == chunk.sampleRate {
                queuedFrames += entry.frames
            } else {
                if let rate = fixedSampleRate {
                    fallbackSeconds = Double(queuedFrames) / rate
                    fixedSampleRate = nil
                    queuedFrames = 0
                }
                fallbackSeconds += Double(entry.frames) / entry.sampleRate
            }
            entries.append(entry)
            return queuedSeconds <= backlogLimit
        }
    }

    static func admits(
        _ result: AsyncStream<AudioChunk>.Continuation.YieldResult, chunk: AudioChunk
    ) -> Bool {
        guard case .enqueued(let remaining) = result else { return false }
        let queued = Double(capacity - remaining) * Double(chunk.samples.count) / chunk.sampleRate
        return queued <= backlogLimit
    }

    /// Frames a refused yield cost the session. A finished relay means it already ended.
    static func lostFrames(
        _ result: AsyncStream<AudioChunk>.Continuation.YieldResult, chunk: AudioChunk
    ) -> Int? {
        switch result {
        case .dropped(let evicted): evicted.samples.count
        case .enqueued: chunk.samples.count
        case .terminated: nil
        @unknown default: nil
        }
    }
}

enum DictationSessionError: LocalizedError {
    case unexpectedCompletion

    var errorDescription: String? {
        L10n.text("The dictation session ended unexpectedly. Nothing was typed.")
    }
}
