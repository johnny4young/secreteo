import SwiftUI

/// How long a surface takes to answer. The dictation panel keeps its own rules in `DictationCapsuleMotion`.
public enum SecreteoMotion: CaseIterable, Sendable {
    /// A press or a hover answering the pointer.
    case quick
    /// A control changing state, such as a selection moving.
    case standard
    /// Content entering or leaving.
    case gentle

    public var duration: TimeInterval {
        switch self {
        case .quick: 0.12
        case .standard: 0.2
        case .gentle: 0.32
        }
    }

    /// Nil under Reduce Motion, so the change lands at once.
    public func animation(reduceMotion: Bool) -> Animation? {
        guard !reduceMotion else { return nil }
        return switch self {
        case .quick: .easeOut(duration: duration)
        case .standard: .snappy(duration: duration)
        case .gentle: .smooth(duration: duration)
        }
    }
}
