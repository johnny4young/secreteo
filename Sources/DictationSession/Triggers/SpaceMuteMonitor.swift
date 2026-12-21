import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Synchronization

/// Opt-in hands-free mute while holding Space alone.
enum SpaceMuteSetting {
    static let defaultsKey = "dictationHoldSpaceToMute"
    static let spaceKeyCode = Int64(kVK_Space)
    static let holdThreshold: Duration = .milliseconds(250)
    static let reconcileDispatchInterval: DispatchTimeInterval = .milliseconds(250)
    static let releaseUnmuteDispatchInterval: DispatchTimeInterval = .milliseconds(50)
    /// Marks events posted by `SpaceMuteMonitor` so its own tap passes them straight through.
    static let syntheticEventTag: Int64 = 0x5345_4352_5350_4D54
    static let blockingModifiers: CGEventFlags = [
        .maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn
    ]

    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: defaultsKey) }
    static func hasBlockingModifier(_ flags: UInt64) -> Bool { (flags & blockingModifiers.rawValue) != 0 }
    static func isSpacePhysicallyDown() -> Bool { CGEventSource.keyState(.hidSystemState, key: CGKeyCode(kVK_Space)) }
}

enum SpaceMuteEvent: Equatable, Sendable {
    case setAudioMuted(Bool), enterVisualMute, exitVisualMute
}

@MainActor
protocol SpaceMuteMonitoring: AnyObject {
    func endCapture(onDrained: @escaping @MainActor () -> Void)
    func invalidate()
}

extension SpaceMuteMonitoring {
    func endCapture() { endCapture(onDrained: {}) }
}

/// Pure state machine separating normal Space typing from a >= 250 ms mute hold.
struct SpaceMuteGesture: Sendable {
    enum State: Equatable, Sendable {
        case idle, pending, holdingMute, flushedUntilKeyUp, drainingUntilKeyUp
    }

    enum Input: Equatable, Sendable {
        case spaceDown(autorepeat: Bool), spaceUp, otherInput, holdThresholdElapsed
        case endCapture, keyReleasedByReconciliation, tapDisabled(spaceStillDown: Bool)
    }

    enum Disposition: Equatable, Sendable {
        case passThrough, consume, replaySpaceTap, flushDeferredSpaceThenCurrent
    }

    enum Transition: Equatable, Sendable {
        case setAudioMuted(Bool), enterVisualMute, exitMute(delayAudioUnmute: Bool)
    }

    struct StepResult: Equatable, Sendable {
        var disposition: Disposition
        var transitions: [Transition]

        init(disposition: Disposition = .passThrough, transitions: [Transition] = []) {
            self.disposition = disposition
            self.transitions = transitions
        }
    }

    private(set) var state: State = .idle
    private(set) var acceptsNewPresses = true

    init() {}

    var isIdle: Bool { state == .idle }
    var isFinishedDraining: Bool { !acceptsNewPresses && state == .idle }

    static func classify(
        type: CGEventType,
        keyCode: Int64,
        flags: UInt64,
        autorepeat: Bool
    ) -> Input? {
        switch type {
        case .keyDown:
            // A held Space keeps repeating after a modifier joins it; only a fresh press needs Space alone.
            if keyCode == SpaceMuteSetting.spaceKeyCode, autorepeat || !SpaceMuteSetting.hasBlockingModifier(flags) {
                return .spaceDown(autorepeat: autorepeat)
            }
            return .otherInput
        case .keyUp:
            return keyCode == SpaceMuteSetting.spaceKeyCode ? .spaceUp : nil
        case .flagsChanged:
            return SpaceMuteSetting.hasBlockingModifier(flags) ? .otherInput : nil
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            return .otherInput
        default:
            return nil
        }
    }

    mutating func step(_ input: Input) -> StepResult {
        switch state {
        case .idle:
            return stepIdle(input)
        case .pending:
            return stepPending(input)
        case .holdingMute:
            return stepHolding(input)
        case .flushedUntilKeyUp:
            return stepFlushed(input)
        case .drainingUntilKeyUp:
            return stepDraining(input)
        }
    }

    private mutating func stepIdle(_ input: Input) -> StepResult {
        switch input {
        case .spaceDown(autorepeat: false) where acceptsNewPresses:
            state = .pending
            return StepResult(disposition: .consume, transitions: [.setAudioMuted(true)])
        case .endCapture:
            acceptsNewPresses = false
            return StepResult()
        default:
            return StepResult()
        }
    }

    private mutating func stepPending(_ input: Input) -> StepResult {
        switch input {
        case .spaceDown(autorepeat: true), .holdThresholdElapsed:
            state = .holdingMute
            return StepResult(
                disposition: input == .holdThresholdElapsed ? .passThrough : .consume,
                transitions: [.enterVisualMute])
        case .spaceDown(autorepeat: false):
            return StepResult(disposition: .consume)
        case .spaceUp:
            state = .idle
            return StepResult(disposition: .replaySpaceTap, transitions: [.exitMute(delayAudioUnmute: false)])
        case .otherInput:
            state = .flushedUntilKeyUp
            return StepResult(
                disposition: .flushDeferredSpaceThenCurrent,
                transitions: [.exitMute(delayAudioUnmute: false)])
        case .endCapture:
            acceptsNewPresses = false
            state = .drainingUntilKeyUp
            return StepResult(disposition: .replaySpaceTap, transitions: [.exitMute(delayAudioUnmute: false)])
        case .keyReleasedByReconciliation:
            state = .idle
            return StepResult(disposition: .replaySpaceTap, transitions: [.exitMute(delayAudioUnmute: false)])
        case .tapDisabled(let spaceStillDown):
            state = spaceStillDown ? .flushedUntilKeyUp : .idle
            return StepResult(disposition: .replaySpaceTap, transitions: [.exitMute(delayAudioUnmute: false)])
        }
    }

    private mutating func stepHolding(_ input: Input) -> StepResult {
        switch input {
        case .spaceDown:
            return StepResult(disposition: .consume)
        case .spaceUp:
            state = .idle
            return StepResult(disposition: .consume, transitions: [.exitMute(delayAudioUnmute: true)])
        case .endCapture:
            acceptsNewPresses = false
            state = .drainingUntilKeyUp
            return StepResult(transitions: [.exitMute(delayAudioUnmute: false)])
        case .keyReleasedByReconciliation:
            state = .idle
            return StepResult(transitions: [.exitMute(delayAudioUnmute: false)])
        case .tapDisabled(let spaceStillDown):
            state = spaceStillDown ? .flushedUntilKeyUp : .idle
            return StepResult(transitions: [.exitMute(delayAudioUnmute: false)])
        case .otherInput, .holdThresholdElapsed:
            return StepResult()
        }
    }

    private mutating func stepFlushed(_ input: Input) -> StepResult {
        switch input {
        case .spaceDown:
            return StepResult(disposition: .consume)
        case .spaceUp:
            state = .idle
            return StepResult(disposition: .consume)
        case .endCapture:
            acceptsNewPresses = false
            state = .drainingUntilKeyUp
            return StepResult()
        case .keyReleasedByReconciliation:
            state = .idle
            return StepResult()
        case .tapDisabled(let spaceStillDown):
            if !spaceStillDown { state = .idle }
            return StepResult()
        case .otherInput, .holdThresholdElapsed:
            return StepResult()
        }
    }

    private mutating func stepDraining(_ input: Input) -> StepResult {
        switch input {
        case .spaceDown:
            return StepResult(disposition: .consume)
        case .spaceUp:
            state = .idle
            return StepResult(disposition: .consume)
        case .keyReleasedByReconciliation:
            state = .idle
            return StepResult()
        case .tapDisabled(let spaceStillDown):
            if !spaceStillDown { state = .idle }
            return StepResult()
        case .otherInput, .holdThresholdElapsed, .endCapture:
            return StepResult()
        }
    }
}

/// Immutable private copy of the original `Space` keyDown `CGEvent`, never mutated in place
/// (`copy()` is taken again before stamping and posting); `@unchecked Sendable` bridges `CGEvent`.
private struct RetainedSpaceEvent: @unchecked Sendable {
    let event: CGEvent

    init?(copying original: CGEvent?) {
        guard let copy = original?.copy() else { return nil }
        event = copy
    }

    func makeTapPair() -> [CGEvent] {
        guard let down = event.copy(), let up = event.copy() else { return [] }
        down.type = .keyDown
        down.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
        down.setIntegerValueField(.eventSourceUserData, value: SpaceMuteSetting.syntheticEventTag)
        up.type = .keyUp
        up.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
        up.setIntegerValueField(.eventSourceUserData, value: SpaceMuteSetting.syntheticEventTag)
        return [down, up]
    }
}

/// Thread-safe event-tap router for Hold Space to Mute.
final class SpaceMuteTapRouter: Sendable {
    struct Timing: Sendable {
        var holdThreshold: Duration = SpaceMuteSetting.holdThreshold
        var reconcileInterval: DispatchTimeInterval = SpaceMuteSetting.reconcileDispatchInterval
        var releaseUnmuteInterval: DispatchTimeInterval = SpaceMuteSetting.releaseUnmuteDispatchInterval
        var now: @Sendable () -> ContinuousClock.Instant = { .now }
        var isSpacePhysicallyDown: @Sendable () -> Bool = { SpaceMuteSetting.isSpacePhysicallyDown() }
    }

    struct EventPoster: Sendable {
        var postFromTap: @Sendable (CGEventTapProxy?, [CGEvent]) -> Void
        var postToSession: @Sendable ([CGEvent]) -> Void

        static let live = Self(
            postFromTap: { proxy, events in
                for item in events { item.tapPostEvent(proxy) }
            },
            postToSession: { events in
                for item in events { item.post(tap: .cgSessionEventTap) }
            })
    }

    struct TapOutcome: Sendable {
        var passThrough: Bool
        var reenableTap: Bool
    }

    private struct RouterState: Sendable {
        var gesture = SpaceMuteGesture()
        var retainedSpaceDown: RetainedSpaceEvent?
        var pendingDownInstant: ContinuousClock.Instant?
        var holdGeneration: UInt64 = 0
        var reconcileGeneration: UInt64 = 0
        var releaseUnmuteGeneration: UInt64 = 0
        var audioMuted = false
        var visuallyMuted = false
        var invalidated = false
    }

    private struct ScheduledWork: Sendable {
        var holdGeneration: UInt64?
        var reconcileGeneration: UInt64?
        var releaseUnmuteGeneration: UInt64?
        var tapEventsToPost: [RetainedSpaceEventPayload] = []
        var sessionEventsToPost: [RetainedSpaceEventPayload] = []
        var finishedDraining = false
        var reenableTap = false
        var passThrough = true
    }

    /// `@unchecked Sendable`: freshly copied `CGEvent` values handed out of the lock once for immediate posting.
    private struct RetainedSpaceEventPayload: @unchecked Sendable {
        let event: CGEvent
    }

    private let timing: Timing
    let holdInterval: DispatchTimeInterval
    private let poster: EventPoster
    private let timerQueue: DispatchQueue
    private let deliveryQueue: DispatchQueue
    private let onEvent: @Sendable (SpaceMuteEvent) -> Void
    private let onDrained: Mutex<[@Sendable () -> Void]>
    private let state = Mutex(RouterState())

    init(
        timing: Timing = Timing(),
        poster: EventPoster = .live,
        deliveryQueue: DispatchQueue = .main,
        onEvent: @escaping @Sendable (SpaceMuteEvent) -> Void,
        onDrained: (@Sendable () -> Void)? = nil
    ) {
        self.timing = timing
        holdInterval = Self.dispatchInterval(for: timing.holdThreshold)
        self.poster = poster
        timerQueue = DispatchQueue(label: "com.johnny4young.secreteo.space-mute-timer", qos: .userInteractive)
        self.deliveryQueue = deliveryQueue
        self.onEvent = onEvent
        self.onDrained = Mutex(onDrained.map { [$0] } ?? [])
    }

    static func dispatchInterval(for duration: Duration) -> DispatchTimeInterval {
        let (seconds, attoseconds) = duration.components
        let (scaled, overflow) = seconds.multipliedReportingOverflow(by: 1_000_000_000)
        guard !overflow, let nanoseconds = Int(exactly: scaled + attoseconds / 1_000_000_000) else { return .never }
        return .nanoseconds(nanoseconds)
    }

    func addOnDrained(_ handler: @escaping @Sendable () -> Void) {
        let alreadyDrained = state.withLock { $0.gesture.isFinishedDraining || $0.invalidated }
        if alreadyDrained {
            handler()
        } else {
            onDrained.withLock { $0.append(handler) }
        }
    }

    func handleTapEvent(
        proxy: CGEventTapProxy?,
        type: CGEventType,
        event: CGEvent
    ) -> TapOutcome {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let spaceDown = timing.isSpacePhysicallyDown()
            let work = state.withLock { current -> ScheduledWork in
                guard !current.invalidated else {
                    return ScheduledWork(reenableTap: false, passThrough: true)
                }
                var scheduled = applyLocked(&current, input: .tapDisabled(spaceStillDown: spaceDown), incoming: nil)
                scheduled.reenableTap = true
                scheduled.passThrough = true
                return scheduled
            }
            performOutsideLock(work, proxy: proxy)
            return TapOutcome(passThrough: true, reenableTap: work.reenableTap)
        }

        if event.getIntegerValueField(.eventSourceUserData) == SpaceMuteSetting.syntheticEventTag {
            return TapOutcome(passThrough: true, reenableTap: false)
        }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags.rawValue
        let autorepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        guard let classified = SpaceMuteGesture.classify(
            type: type, keyCode: keyCode, flags: flags, autorepeat: autorepeat)
        else {
            return TapOutcome(passThrough: true, reenableTap: false)
        }

        let work = state.withLock { current -> ScheduledWork in
            guard !current.invalidated else { return ScheduledWork() }
            if current.gesture.isIdle, classified != .spaceDown(autorepeat: false) {
                return ScheduledWork()
            }
            return applyLocked(&current, input: classified, incoming: event)
        }
        performOutsideLock(work, proxy: proxy)
        return TapOutcome(passThrough: work.passThrough, reenableTap: false)
    }

    func endCapture() {
        let work = state.withLock { current -> ScheduledWork in
            guard !current.invalidated else { return ScheduledWork() }
            var scheduled = applyLocked(&current, input: .endCapture, incoming: nil)
            current.releaseUnmuteGeneration &+= 1
            current.audioMuted = false
            current.visuallyMuted = false
            scheduled.releaseUnmuteGeneration = nil
            return scheduled
        }
        performOutsideLock(work, proxy: nil)
    }

    func invalidate() {
        let drained = state.withLock { current -> Bool in
            guard !current.invalidated else { return false }
            current.invalidated = true
            current.retainedSpaceDown = nil
            current.pendingDownInstant = nil
            current.holdGeneration &+= 1
            current.reconcileGeneration &+= 1
            current.releaseUnmuteGeneration &+= 1
            return true
        }
        if drained { notifyDrained() }
    }

    private var isInvalidated: Bool {
        state.withLock { $0.invalidated }
    }

    private func applyLocked(
        _ current: inout RouterState,
        input: SpaceMuteGesture.Input,
        incoming: CGEvent?
    ) -> ScheduledWork {
        let wasIdle = current.gesture.isIdle
        let previousState = current.gesture.state
        let resolvedInput = normalizedInput(input, current: &current)
        let step = current.gesture.step(resolvedInput)
        var work = ScheduledWork()

        if previousState == .idle, current.gesture.state == .pending {
            current.retainedSpaceDown = RetainedSpaceEvent(copying: incoming)
            current.pendingDownInstant = timing.now()
            current.holdGeneration &+= 1
            work.holdGeneration = current.holdGeneration
        } else if current.gesture.state != .pending {
            current.pendingDownInstant = nil
            current.holdGeneration &+= 1
        }

        applyDisposition(
            step.disposition, resolvedInput: resolvedInput, incoming: incoming, current: &current, work: &work)
        if current.gesture.state != .pending { current.retainedSpaceDown = nil }
        applyTransitions(step.transitions, current: &current, work: &work)

        if wasIdle, !current.gesture.isIdle {
            current.reconcileGeneration &+= 1
            work.reconcileGeneration = current.reconcileGeneration
        } else if current.gesture.isIdle {
            current.reconcileGeneration &+= 1
        }
        work.finishedDraining = current.gesture.isFinishedDraining
        return work
    }

    private func applyDisposition(
        _ disposition: SpaceMuteGesture.Disposition,
        resolvedInput: SpaceMuteGesture.Input,
        incoming: CGEvent?,
        current: inout RouterState,
        work: inout ScheduledWork
    ) {
        switch disposition {
        case .passThrough:
            work.passThrough = true
        case .consume:
            work.passThrough = false
        case .replaySpaceTap:
            work.passThrough = false
            let pair = (current.retainedSpaceDown?.makeTapPair() ?? []).map(RetainedSpaceEventPayload.init(event:))
            current.retainedSpaceDown = nil
            // Without an incoming event there is no tap proxy to post from.
            if incoming == nil {
                work.sessionEventsToPost = pair
            } else {
                work.tapEventsToPost = pair
            }
        case .flushDeferredSpaceThenCurrent:
            work.passThrough = false
            var sequence = current.retainedSpaceDown?.makeTapPair() ?? []
            current.retainedSpaceDown = nil
            if let copy = incoming?.copy() {
                if copy.getIntegerValueField(.eventSourceUserData) == 0 {
                    copy.setIntegerValueField(.eventSourceUserData, value: SpaceMuteSetting.syntheticEventTag)
                }
                sequence.append(copy)
            }
            work.tapEventsToPost = sequence.map(RetainedSpaceEventPayload.init(event:))
        }
    }

    private func normalizedInput(
        _ input: SpaceMuteGesture.Input,
        current: inout RouterState
    ) -> SpaceMuteGesture.Input {
        if input == .spaceUp, current.gesture.state == .pending, let downAt = current.pendingDownInstant {
            if timing.now() - downAt >= timing.holdThreshold {
                // Held >= 250 ms before timerQueue acquired the lock: promote to hold first so release types no space.
                _ = current.gesture.step(.holdThresholdElapsed)
            }
        }
        return input
    }

    private func applyTransitions(
        _ transitions: [SpaceMuteGesture.Transition],
        current: inout RouterState,
        work: inout ScheduledWork
    ) {
        for transition in transitions {
            switch transition {
            case .setAudioMuted(let muted):
                current.releaseUnmuteGeneration &+= 1
                if current.audioMuted != muted {
                    current.audioMuted = muted
                    enqueue(.setAudioMuted(muted))
                }
            case .enterVisualMute:
                current.releaseUnmuteGeneration &+= 1
                if !current.audioMuted {
                    current.audioMuted = true
                    enqueue(.setAudioMuted(true))
                }
                if !current.visuallyMuted {
                    current.visuallyMuted = true
                    enqueue(.enterVisualMute)
                }
            case .exitMute(let delayAudioUnmute):
                if current.visuallyMuted {
                    current.visuallyMuted = false
                    enqueue(.exitVisualMute)
                }
                current.releaseUnmuteGeneration &+= 1
                if delayAudioUnmute, current.audioMuted {
                    work.releaseUnmuteGeneration = current.releaseUnmuteGeneration
                } else if current.audioMuted {
                    current.audioMuted = false
                    enqueue(.setAudioMuted(false))
                }
            }
        }
    }

    private func performOutsideLock(_ work: ScheduledWork, proxy: CGEventTapProxy?) {
        if !work.tapEventsToPost.isEmpty {
            poster.postFromTap(proxy, work.tapEventsToPost.map(\.event))
        }
        if !work.sessionEventsToPost.isEmpty {
            poster.postToSession(work.sessionEventsToPost.map(\.event))
        }
        if let holdGen = work.holdGeneration { scheduleHoldTimer(generation: holdGen) }
        if let reconcileGen = work.reconcileGeneration { scheduleReconcileTimer(generation: reconcileGen) }
        if let unmuteGen = work.releaseUnmuteGeneration { scheduleReleaseUnmute(generation: unmuteGen) }
        if work.finishedDraining { notifyDrained() }
    }

    private func enqueue(_ event: SpaceMuteEvent) {
        deliveryQueue.async { [weak self] in
            guard let self, !self.isInvalidated else { return }
            self.onEvent(event)
        }
    }

    private func notifyDrained() {
        let handlers = onDrained.withLock { stored -> [@Sendable () -> Void] in
            defer { stored.removeAll() }
            return stored
        }
        for handler in handlers { handler() }
    }

    private func scheduleHoldTimer(generation: UInt64) {
        timerQueue.asyncAfter(deadline: .now() + holdInterval) { [weak self] in
            guard let self else { return }
            let work = self.state.withLock { current -> ScheduledWork in
                guard !current.invalidated, current.holdGeneration == generation else { return ScheduledWork() }
                return self.applyLocked(&current, input: .holdThresholdElapsed, incoming: nil)
            }
            self.performOutsideLock(work, proxy: nil)
        }
    }

    private func scheduleReleaseUnmute(generation: UInt64) {
        timerQueue.asyncAfter(deadline: .now() + timing.releaseUnmuteInterval) { [weak self] in
            guard let self else { return }
            self.state.withLock { current in
                guard !current.invalidated,
                      current.releaseUnmuteGeneration == generation,
                      current.audioMuted
                else { return }
                current.audioMuted = false
                self.enqueue(.setAudioMuted(false))
            }
        }
    }

    private func scheduleReconcileTimer(generation: UInt64) {
        timerQueue.asyncAfter(deadline: .now() + timing.reconcileInterval) { [weak self] in
            self?.runReconcileTick(generation: generation)
        }
    }

    private func runReconcileTick(generation: UInt64) {
        let active = state.withLock { !$0.invalidated && !$0.gesture.isIdle && $0.reconcileGeneration == generation }
        guard active else { return }
        let spaceDown = timing.isSpacePhysicallyDown()
        if spaceDown {
            let stillActive = state.withLock {
                !$0.invalidated && !$0.gesture.isIdle && $0.reconcileGeneration == generation
            }
            if stillActive { scheduleReconcileTimer(generation: generation) }
            return
        }
        let work = state.withLock { current -> ScheduledWork in
            guard !current.invalidated,
                  !current.gesture.isIdle,
                  current.reconcileGeneration == generation
            else { return ScheduledWork() }
            return applyLocked(&current, input: .keyReleasedByReconciliation, incoming: nil)
        }
        performOutsideLock(work, proxy: nil)
    }
}

/// Dedicated background event-tap run loop kept alive only from hands-free listening start until drain completes.
/// `@unchecked Sendable`: Core Foundation handles are synchronized under `lock` and torn down on `CFRunLoop` exit.
final class SpaceMuteTapHandles: @unchecked Sendable {
    let router: SpaceMuteTapRouter
    private let lock = NSLock()
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var runLoop: CFRunLoop?
    private var started = false
    private var stopped = false

    init(router: SpaceMuteTapRouter) {
        self.router = router
    }

    static let eventTapCallback: CGEventTapCallBack = { proxy, type, event, userInfo in
        guard let userInfo else { return Unmanaged.passUnretained(event) }
        let handles = Unmanaged<SpaceMuteTapHandles>.fromOpaque(userInfo).takeUnretainedValue()
        let outcome = handles.router.handleTapEvent(proxy: proxy, type: type, event: event)
        if outcome.reenableTap { handles.reenableTap() }
        return outcome.passThrough ? Unmanaged.passUnretained(event) : nil
    }

    func installAndStart() -> Bool {
        lock.lock()
        guard !started, !stopped else {
            lock.unlock()
            return false
        }
        started = true
        lock.unlock()

        let events: [CGEventType] = [
            .keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown
        ]
        let mask = events.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: Self.eventTapCallback,
            userInfo: pointer)
        else { return false }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            return false
        }

        install(tap: tap, source: source)
        router.addOnDrained { [weak self] in self?.stop() }
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { self.runOnCurrentThread(ready: ready) }
        thread.name = "com.johnny4young.secreteo.space-mute"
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
            CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { ready.signal() }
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
            CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { CFRunLoopStop(loop) }
            CFRunLoopStop(loop)
            CFRunLoopWakeUp(loop)
        }
    }
}

/// Session-scoped Hold Space to Mute monitor for hands-free dictation.
@MainActor
final class SpaceMuteMonitor: SpaceMuteMonitoring {
    private let router: SpaceMuteTapRouter
    private let handles: SpaceMuteTapHandles

    init?(onEvent: @escaping @MainActor (SpaceMuteEvent) -> Void) {
        let router = SpaceMuteTapRouter(
            deliveryQueue: .main,
            onEvent: { event in MainActor.assumeIsolated { onEvent(event) } })
        let handles = SpaceMuteTapHandles(router: router)
        guard handles.installAndStart() else { return nil }
        self.router = router
        self.handles = handles
    }

    func endCapture(onDrained: @escaping @MainActor () -> Void) {
        router.addOnDrained {
            DispatchQueue.main.async { MainActor.assumeIsolated { onDrained() } }
        }
        router.endCapture()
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
