import AppKit
import Carbon.HIToolbox
import Synchronization

/// A modifier held on its own as push-to-talk. Holding Fn is the default.
enum ModifierKeySetting: String, CaseIterable, Sendable {
    case off
    case function
    case rightOption
    case rightCommand

    static let defaultsKey = "dictationModifierKey"
    static let doubleTapDefaultsKey = "dictationModifierDoubleTap"
    static let doubleTapWindow: Duration = .milliseconds(300)
    static let standard = Self.function

    static func load(from defaults: UserDefaults = .standard) -> Self {
        stored(defaults.string(forKey: defaultsKey) ?? "")
    }

    static func doubleTapEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: doubleTapDefaultsKey)
    }

    static func resolved(in defaults: UserDefaults = .standard) -> (setting: Self, allowsDoubleTap: Bool) {
        let setting = load(from: defaults)
        return (setting, setting != .off && doubleTapEnabled(in: defaults))
    }

    /// A value this build does not know dictates with the standard key, wherever it is read.
    static func stored(_ rawValue: String) -> Self { Self(rawValue: rawValue) ?? standard }

    /// macOS's “Press 🌐 key to” choice; only “Do Nothing” (0) leaves the key to Secreteo alone.
    static func systemFnKeyIsFree(usage: Int?) -> Bool { usage == 0 }

    static func systemFnUsage() -> Int? {
        CFPreferencesCopyAppValue("AppleFnUsageType" as CFString, "com.apple.HIToolbox" as CFString) as? Int
    }

    var keyCode: Int64? {
        switch self {
        case .off: nil
        case .function: Int64(kVK_Function)
        case .rightOption: Int64(kVK_RightOption)
        case .rightCommand: Int64(kVK_RightCommand)
        }
    }

    /// Device-dependent bits keep the right-hand key apart from its left twin.
    var flag: UInt64 {
        switch self {
        case .off: 0
        case .function: CGEventFlags.maskSecondaryFn.rawValue
        case .rightOption: 0x40
        case .rightCommand: 0x10
        }
    }

    /// Another modifier already held means a shortcut, not dictation.
    func holdsOtherModifier(_ flags: UInt64) -> Bool {
        let own: CGEventFlags = switch self {
        case .off: []
        case .function: .maskSecondaryFn
        case .rightOption: .maskAlternate
        case .rightCommand: .maskCommand
        }
        let others = CGEventFlags([.maskCommand, .maskAlternate, .maskControl, .maskShift, .maskSecondaryFn])
            .subtracting(own)
        return flags & others.rawValue != 0
    }
}

/// Pure hold and tap logic. A press starts only after `startDelay` with nothing else
/// typed, so Fn+arrow or ⌥+letter shortcuts never open dictation.
struct ModifierKeyGesture {
    enum Input: Equatable {
        case down
        case up
        case otherKey
        case delayElapsed
        case reset
    }

    enum Output: Equatable {
        case scheduleStart
        case press
        case release
        case chord
        case tap
        case cancelTap
    }

    static let startDelay: DispatchTimeInterval = .milliseconds(200)

    /// Maps one tapped keyboard event to a gesture input.
    static func input(
        for type: CGEventType, keyCode: Int64, flags: UInt64, setting: ModifierKeySetting
    ) -> Input {
        guard type == .flagsChanged, keyCode == setting.keyCode else { return .otherKey }
        guard flags & setting.flag != 0 else { return .up }
        return setting.holdsOtherModifier(flags) ? .otherKey : .down
    }

    var allowsDoubleTap: Bool

    private enum State { case idle, pending, held, ignoredUntilUp }
    private var state = State.idle

    init(allowsDoubleTap: Bool = false) {
        self.allowsDoubleTap = allowsDoubleTap
    }

    var isIdle: Bool { state == .idle }

    mutating func handle(_ input: Input) -> Output? {
        switch (state, input) {
        case (.idle, .down):
            state = .pending
            return .scheduleStart
        case (.pending, .delayElapsed):
            state = .held
            return .press
        case (.pending, .otherKey):
            state = .ignoredUntilUp
            return allowsDoubleTap ? .cancelTap : nil
        case (.pending, .up):
            state = .idle
            return allowsDoubleTap ? .tap : nil
        case (.held, .otherKey):
            state = .ignoredUntilUp
            return .chord
        case (.held, .up), (.held, .reset):
            state = .idle
            return .release
        case (_, .up), (_, .reset):
            state = .idle
            return nil
        default:
            return nil
        }
    }
}

/// Thread-safe gesture router for the modifier event tap. Normal typing while
/// idle exits on a fast path without scheduling timers or touching the main actor.
final class ModifierKeyTapRouter: Sendable {
    struct Timing: Sendable {
        var startDelay: DispatchTimeInterval = ModifierKeyGesture.startDelay
        var doubleTapWindow: Duration = ModifierKeySetting.doubleTapWindow
        var now: @Sendable () -> ContinuousClock.Instant = { .now }
    }

    struct Callbacks: Sendable {
        var onPress: @Sendable (ContinuousClock.Instant) -> Void
        var onRelease: @Sendable (ContinuousClock.Instant) -> Void
        var onChord: @Sendable (ContinuousClock.Instant) -> Void
        var onTap: @Sendable (ContinuousClock.Instant) -> Void = { _ in }
        var onCancelTap: @Sendable () -> Void = {}
    }

    private struct State {
        var gesture: ModifierKeyGesture
        var pendingDownInstant: ContinuousClock.Instant?
        var recentTapDeadline: ContinuousClock.Instant?
        var delayGeneration: UInt64 = 0
        var invalidated = false
    }

    private let setting: ModifierKeySetting
    private let startDelay: DispatchTimeInterval
    private let startDelayDuration: Duration
    private let doubleTapWindow: Duration
    private let now: @Sendable () -> ContinuousClock.Instant
    private let timerQueue: DispatchQueue
    private let deliveryQueue: DispatchQueue
    private let state: Mutex<State>
    private let callbacks: Callbacks

    init(
        setting: ModifierKeySetting,
        allowsDoubleTap: Bool = false,
        timing: Timing = Timing(),
        deliveryQueue: DispatchQueue = .main,
        callbacks: Callbacks
    ) {
        self.setting = setting
        startDelay = timing.startDelay
        startDelayDuration = Self.duration(for: timing.startDelay)
        doubleTapWindow = timing.doubleTapWindow
        now = timing.now
        timerQueue = DispatchQueue(label: "com.johnny4young.secreteo.modifier-ptt-timer", qos: .userInteractive)
        self.deliveryQueue = deliveryQueue
        state = Mutex(State(gesture: ModifierKeyGesture(allowsDoubleTap: allowsDoubleTap)))
        self.callbacks = callbacks
    }

    convenience init(
        setting: ModifierKeySetting,
        startDelay: DispatchTimeInterval = ModifierKeyGesture.startDelay,
        deliveryQueue: DispatchQueue = .main,
        onPress: @escaping @Sendable () -> Void,
        onRelease: @escaping @Sendable () -> Void,
        onChord: @escaping @Sendable () -> Void
    ) {
        self.init(
            setting: setting,
            timing: Timing(startDelay: startDelay),
            deliveryQueue: deliveryQueue,
            callbacks: Callbacks(
                onPress: { _ in onPress() },
                onRelease: { _ in onRelease() },
                onChord: { _ in onChord() }))
    }

    private static func duration(for interval: DispatchTimeInterval) -> Duration {
        switch interval {
        case .seconds(let value): .seconds(value)
        case .milliseconds(let value): .milliseconds(value)
        case .microseconds(let value): .microseconds(value)
        case .nanoseconds(let value): .nanoseconds(value)
        case .never: .seconds(Int64.max)
        @unknown default: .milliseconds(200)
        }
    }

    /// Returns true when the tap reported being disabled and must be re-enabled.
    @discardableResult
    func handleEvent(type: CGEventType, keyCode: Int64, flags: UInt64) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // Events may have been lost while disabled: end any active hold without
            // turning an interrupted pending press into a synthetic tap.
            apply(.reset)
            return true
        }
        let scheduleGeneration: UInt64? = state.withLock { current in
            guard !current.invalidated else { return nil }
            if current.gesture.isIdle, type == .keyDown || (type == .flagsChanged && keyCode != setting.keyCode) {
                cancelRecentTapIfNeeded(&current)
                return nil
            }
            let input = ModifierKeyGesture.input(for: type, keyCode: keyCode, flags: flags, setting: setting)
            return applyLocked(&current, input: input)
        }
        if let generation = scheduleGeneration { scheduleDelay(generation: generation) }
        return false
    }

    func invalidate() {
        state.withLock { current in
            current.invalidated = true
            current.pendingDownInstant = nil
            current.recentTapDeadline = nil
            current.delayGeneration &+= 1
        }
    }

    private var isInvalidated: Bool {
        state.withLock { $0.invalidated }
    }

    private func apply(_ input: ModifierKeyGesture.Input) {
        let scheduleGeneration: UInt64? = state.withLock { current in
            guard !current.invalidated else { return nil }
            return applyLocked(&current, input: input)
        }
        if let generation = scheduleGeneration { scheduleDelay(generation: generation) }
    }

    private func cancelRecentTapIfNeeded(_ current: inout State) {
        guard let deadline = current.recentTapDeadline else { return }
        current.recentTapDeadline = nil
        if now() <= deadline { enqueue(callbacks.onCancelTap) }
    }

    private func normalizedInput(
        _ input: ModifierKeyGesture.Input, current: inout State
    ) -> ModifierKeyGesture.Input {
        if input == .up, let downAt = current.pendingDownInstant {
            current.pendingDownInstant = nil
            // A hold whose timer callback has not acquired the lock yet is not a short tap.
            if now() - downAt >= startDelayDuration { return .reset }
            return .up
        }
        if input != .down { current.pendingDownInstant = nil }
        return input
    }

    /// Enqueues delivery while holding the state lock so cross-thread transitions
    /// (timer press vs tap release/chord) reach the receiver in strict FIFO order.
    private func applyLocked(_ current: inout State, input: ModifierKeyGesture.Input) -> UInt64? {
        let resolved = normalizedInput(input, current: &current)
        switch current.gesture.handle(resolved) {
        case .scheduleStart:
            current.pendingDownInstant = now()
            current.delayGeneration &+= 1
            return current.delayGeneration
        case .press:
            let instant = now()
            current.recentTapDeadline = nil
            enqueue { [callbacks] in callbacks.onPress(instant) }
            return nil
        case .release:
            let instant = now()
            current.recentTapDeadline = nil
            enqueue { [callbacks] in callbacks.onRelease(instant) }
            return nil
        case .chord:
            let instant = now()
            current.recentTapDeadline = nil
            enqueue { [callbacks] in callbacks.onChord(instant) }
            return nil
        case .tap:
            let instant = now()
            current.recentTapDeadline = instant + doubleTapWindow
            current.delayGeneration &+= 1
            enqueue { [callbacks] in callbacks.onTap(instant) }
            return nil
        case .cancelTap:
            current.recentTapDeadline = nil
            current.delayGeneration &+= 1
            enqueue(callbacks.onCancelTap)
            return nil
        case nil:
            if resolved == .otherKey || resolved == .reset { cancelRecentTapIfNeeded(&current) }
            if resolved != .delayElapsed, resolved != .down { current.delayGeneration &+= 1 }
            return nil
        }
    }

    private func enqueue(_ callback: @escaping @Sendable () -> Void) {
        deliveryQueue.async { [weak self] in
            guard let self, !self.isInvalidated else { return }
            callback()
        }
    }

    private func scheduleDelay(generation: UInt64) {
        timerQueue.asyncAfter(deadline: .now() + startDelay) { [weak self] in
            guard let self else { return }
            _ = self.state.withLock { current -> UInt64? in
                guard !current.invalidated, current.delayGeneration == generation else { return nil }
                return self.applyLocked(&current, input: .delayElapsed)
            }
        }
    }
}

/// Core Foundation handles handed once to the dedicated tap thread and stopped via
/// thread-safe `CGEvent.tapEnable` and `CFRunLoopStop`; released after `CFRunLoopRun` exits.
final class ModifierTapHandles: @unchecked Sendable {
    let router: ModifierKeyTapRouter
    private let lock = NSLock()
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var runLoop: CFRunLoop?
    private var started = false
    private var stopped = false

    init(router: ModifierKeyTapRouter) {
        self.router = router
    }

    /// C event-tap callback kept outside `@MainActor` so Swift 6 does not assert
    /// main-queue isolation when SkyLight invokes it on the background tap thread.
    static let eventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else { return Unmanaged.passUnretained(event) }
        let handles = Unmanaged<ModifierTapHandles>.fromOpaque(userInfo).takeUnretainedValue()
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags.rawValue
        if handles.router.handleEvent(type: type, keyCode: keyCode, flags: flags) {
            handles.reenableTap()
        }
        return Unmanaged.passUnretained(event)
    }

    func installAndStart() -> Bool {
        lock.lock()
        guard !started, !stopped else {
            lock.unlock()
            return false
        }
        started = true
        lock.unlock()

        let mask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)
        let handlesPointer = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: Self.eventTapCallback,
            userInfo: handlesPointer)
        else { return false }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            return false
        }

        install(tap: tap, source: source)
        let ready = DispatchSemaphore(value: 0)
        // The thread closure retains self until CFMachPortInvalidate finishes.
        let thread = Thread {
            self.runOnCurrentThread(ready: ready)
        }
        thread.name = "com.johnny4young.secreteo.modifier-ptt"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return true
    }

    private func install(tap: CFMachPort, source: CFRunLoopSource) {
        lock.lock()
        self.tap = tap
        self.source = source
        lock.unlock()
    }

    private func reenableTap() {
        lock.lock()
        if !stopped, let activeTap = tap {
            CGEvent.tapEnable(tap: activeTap, enable: true)
        }
        lock.unlock()
    }

    private func runOnCurrentThread(ready: DispatchSemaphore) {
        guard let runLoop = CFRunLoopGetCurrent() else {
            ready.signal()
            return
        }
        lock.lock()
        let activeTap = tap
        let activeSource = source
        let canStart = !stopped && activeTap != nil && activeSource != nil
        if canStart { self.runLoop = runLoop }
        lock.unlock()
        if canStart, let activeTap, let activeSource {
            CFRunLoopAddSource(runLoop, activeSource, .commonModes)
            CGEvent.tapEnable(tap: activeTap, enable: true)
            // Signal once CFRunLoopRun has entered its loop so stop() cannot miss it.
            CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) {
                ready.signal()
            }
            CFRunLoopRun()
            CFRunLoopRemoveSource(runLoop, activeSource, .commonModes)
        } else {
            ready.signal()
        }
        if let activeTap {
            CGEvent.tapEnable(tap: activeTap, enable: false)
            CFMachPortInvalidate(activeTap)
        }
        lock.lock()
        tap = nil
        source = nil
        self.runLoop = nil
        lock.unlock()
    }

    func stop() {
        lock.lock()
        guard !stopped else {
            lock.unlock()
            return
        }
        stopped = true
        let activeTap = tap
        let loop = runLoop
        runLoop = nil
        lock.unlock()
        if let activeTap { CGEvent.tapEnable(tap: activeTap, enable: false) }
        if let loop {
            CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) {
                CFRunLoopStop(loop)
            }
            CFRunLoopStop(loop)
            CFRunLoopWakeUp(loop)
        }
    }
}

/// Watches one modifier through a session event tap on a dedicated background
/// run loop so main-thread stalls never delay typing across macOS.
@MainActor
final class ModifierKeyPTT {
    struct Handlers {
        var onPress: @MainActor (ContinuousClock.Instant) -> Void
        var onRelease: @MainActor (ContinuousClock.Instant) -> Void
        var onChord: @MainActor (ContinuousClock.Instant) -> Void
        var onTap: @MainActor (ContinuousClock.Instant) -> Void = { _ in }
        var onCancelTap: @MainActor () -> Void = {}
    }

    private let router: ModifierKeyTapRouter
    private let handles: ModifierTapHandles

    init?(
        setting: ModifierKeySetting,
        allowsDoubleTap: Bool = false,
        handlers: Handlers
    ) {
        guard setting.keyCode != nil else { return nil }
        let router = ModifierKeyTapRouter(
            setting: setting,
            allowsDoubleTap: allowsDoubleTap,
            deliveryQueue: .main,
            callbacks: ModifierKeyTapRouter.Callbacks(
                onPress: { instant in MainActor.assumeIsolated { handlers.onPress(instant) } },
                onRelease: { instant in MainActor.assumeIsolated { handlers.onRelease(instant) } },
                onChord: { instant in MainActor.assumeIsolated { handlers.onChord(instant) } },
                onTap: { instant in MainActor.assumeIsolated { handlers.onTap(instant) } },
                onCancelTap: { MainActor.assumeIsolated { handlers.onCancelTap() } }))
        let handles = ModifierTapHandles(router: router)
        guard handles.installAndStart() else { return nil }
        self.router = router
        self.handles = handles
    }

    func invalidate() {
        router.invalidate()
        handles.stop()
    }

    deinit {
        router.invalidate()
        handles.stop()
    }
}
