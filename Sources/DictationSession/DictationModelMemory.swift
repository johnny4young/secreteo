import Foundation

/// These choices never select, download or replace a model, or take one from a running session.
enum DictationModelMemory: String, Equatable, Sendable {
    case lightweight
    case balanced
    case alwaysReady

    static let key = "modelMemoryProfile"
    /// Macs at or below 8 GiB default to Parakeet v3 instead of Parakeet Ultra.
    static let lightweightMemoryFloorBytes: UInt64 = 8 * 1_024 * 1_024 * 1_024
    /// Polish may run during live capture only on Macs with at least this much. A chosen limit, not a measured one.
    static let liveCapturePolishFloorBytes: UInt64 = 32 * 1_024 * 1_024 * 1_024
    static let defaultProfile: Self = .alwaysReady

    /// Memory pressure level that evicts an idle model for this profile.
    var evictionLevel: DictationMemoryPressure.Level {
        switch self {
        case .alwaysReady: .critical
        case .balanced, .lightweight: .warning
        }
    }

    /// Nil keeps the model resident across idle periods while this app owns dictation.
    /// A Mac at or above the profile's eviction pressure gets no idle grace.
    func idleLimit(underPressure level: DictationMemoryPressure.Level) -> Duration? {
        if level >= evictionLevel { return .zero }
        switch self {
        case .alwaysReady: return nil
        case .balanced: return .seconds(600)
        case .lightweight: return .seconds(60)
        }
    }

    static func current(in defaults: UserDefaults) -> Self {
        if let saved = defaults.string(forKey: key).flatMap(Self.init(rawValue:)) {
            if saved == .balanced, defaults.bool(forKey: DictationPrewarmPolicy.defaultsKey) {
                return .alwaysReady
            }
            return saved
        }
        // Honor a legacy prewarm choice saved without a profile.
        guard defaults.object(forKey: DictationPrewarmPolicy.defaultsKey) != nil else { return defaultProfile }
        return defaults.bool(forKey: DictationPrewarmPolicy.defaultsKey) ? .alwaysReady : .balanced
    }

    /// Read each time the warm model goes idle, so a changed profile or pressure applies to the next wait.
    @MainActor
    static func idleLimit(in defaults: UserDefaults, pressure: DictationMemoryPressure) -> Duration? {
        current(in: defaults).idleLimit(underPressure: pressure.level)
    }
}

/// The system's last word on memory, which `WarmModel` reads before the feature exists.
@MainActor
final class DictationMemoryPressure {
    enum Level: Int, Equatable, Comparable, Sendable {
        case normal = 0
        case warning = 1
        case critical = 2

        static func < (lhs: Self, rhs: Self) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    private struct Releaser {
        let threshold: @MainActor () -> Level
        let release: @MainActor () -> Bool
    }

    private struct PressureAction {
        let threshold: @MainActor () -> Level
        let action: @MainActor () -> Void
    }

    private struct EndAction {
        let always: @MainActor () -> Bool
        let action: @MainActor () -> Void
    }

    private(set) var level = Level.normal
    var isActive: Bool { level != .normal }
    private var releasers: [Releaser] = []
    private var pressureActions: [PressureAction] = []
    private var afterEnd: [EndAction] = []
    private var tookSomething = false

    /// Pressure at or above `threshold` gives an idle model back at once; a session in use keeps its copy.
    func releases<Model>(
        _ warm: WarmModel<Model>,
        at threshold: @escaping @MainActor () -> Level = { .warning }
    ) {
        releases(at: threshold) { [weak warm] in warm?.release() ?? false }
    }

    /// Pressure at or above `threshold` gives an idle model back, and its end restores nothing.
    func evicts<Model>(
        _ warm: WarmModel<Model>,
        at threshold: @escaping @MainActor () -> Level = { .warning }
    ) {
        onPressure(at: threshold) { [weak warm] in warm?.release() }
    }

    /// Runs on each report at or above `threshold`; returns whether it gave anything back.
    func releases(
        at threshold: @escaping @MainActor () -> Level = { .warning },
        _ release: @escaping @MainActor () -> Bool
    ) {
        releasers.append(Releaser(threshold: threshold, release: release))
    }

    /// Runs on pressure at or above `threshold` for caches that reload lazily.
    func onPressure(
        at threshold: @escaping @MainActor () -> Level = { .warning },
        _ action: @escaping @MainActor () -> Void
    ) {
        pressureActions.append(PressureAction(threshold: threshold, action: action))
    }

    /// Runs when pressure that gave something back ends, or any pressure while `always` holds.
    func whenItEnds(
        always: @escaping @MainActor () -> Bool = { false },
        _ action: @escaping @MainActor () -> Void
    ) {
        afterEnd.append(EndAction(always: always, action: action))
    }

    func changed(level next: Level) {
        let ended = self.level != .normal && next == .normal
        self.level = next
        if next != .normal {
            for entry in releasers where next >= entry.threshold() {
                if entry.release() { tookSomething = true }
            }
            for entry in pressureActions where next >= entry.threshold() {
                entry.action()
            }
        }
        guard ended else { return }
        let restores = tookSomething
        tookSomething = false
        for entry in afterEnd where restores || entry.always() { entry.action() }
    }
}

/// When dictation loads its model ahead of use: kept resident in Always Ready,
/// or compiled once at launch in Balanced and Lightweight.
enum DictationPrewarmPolicy {
    static let defaultsKey = "dictationPrewarm"

    struct Conditions: Equatable {
        var dictationEnabled: Bool
        var profile: DictationModelMemory
        var engine: LiveSpeechSelection
        var pressureLevel: DictationMemoryPressure.Level
        var lowPowerMode: Bool
        var temporaryStore: Bool
    }

    static func shouldWarm(_ conditions: Conditions) -> Bool {
        conditions.profile == .alwaysReady && shouldCompile(conditions)
    }

    /// Keeps the lightweight voice detector warm alongside Always Ready, including on Apple Speech.
    static func shouldWarmDetector(_ conditions: Conditions) -> Bool {
        conditions.profile == .alwaysReady && mayRunAhead(conditions)
    }

    /// Core ML keeps its compiled model per macOS build, so the first load after a macOS
    /// update takes seconds. Loading once at launch moves that wait off the first dictation.
    static func shouldCompile(_ conditions: Conditions) -> Bool {
        [.parakeet, .parakeetUltra].contains(conditions.engine) && mayRunAhead(conditions)
    }

    /// A local model may run beside the recognizer only on a Mac with room for both.
    static func mayPolishLive(_ conditions: Conditions, physicalMemory: UInt64) -> Bool {
        physicalMemory >= DictationModelMemory.liveCapturePolishFloorBytes
            && conditions.profile != .lightweight && mayRunAhead(conditions)
    }

    private static func mayRunAhead(_ conditions: Conditions) -> Bool {
        conditions.dictationEnabled && conditions.pressureLevel == .normal && !conditions.lowPowerMode
            && !conditions.temporaryStore
    }
}
