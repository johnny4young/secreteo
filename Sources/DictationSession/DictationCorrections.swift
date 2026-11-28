import Foundation

/// Spoken corrections of the last insertion; off by default.
enum DictationCorrections {
    static let defaultsKey = "dictationCorrectionCommands"

    static func isEnabled(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: defaultsKey)
    }
}

/// Bounded multi-checkpoint post-paste edit observation to suggest learning manual corrections; off by default.
enum DictationEditLearning {
    static let defaultsKey = "dictationLearnFromEdits"
    /// Incremental wait intervals before each readback checkpoint (~4s, ~8s, ~13s total).
    static let observationDelays: [Duration] = [.seconds(4), .seconds(4), .seconds(5)]
    static var observationDelay: Duration { observationDelays[0] }
    /// A fix still being typed changes between two reads this far apart.
    static let settleDelay: Duration = .milliseconds(500)

    static func isEnabled(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: defaultsKey)
    }
}
