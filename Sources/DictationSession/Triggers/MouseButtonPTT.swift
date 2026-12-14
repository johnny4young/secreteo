import AppKit
import Carbon.HIToolbox
import os

/// The configured push-to-talk mouse button as stored settings. Button
/// numbers follow `CGEvent`: 0 = left, 1 = right, 2 = middle, 3+ = extra
/// buttons. In vendor-facing labels those are Button 1, Button 2, Button 3,
/// and Button 4+. Middle click and additional buttons are eligible; left and
/// right can never become a PTT trigger.
struct MouseButtonSetting {
    static let buttonKey = "dictationMouseButton"
    /// Sentinel for "no mouse PTT configured" (also the left button's
    /// number, which is never eligible — the two can share safely).
    static let off = 0

    static func isEligible(_ button: Int) -> Bool { button >= 2 }

    static func load(from defaults: UserDefaults = .standard) -> Int {
        let stored = defaults.integer(forKey: buttonKey)
        return isEligible(stored) ? stored : off
    }

    static func save(_ button: Int, to defaults: UserDefaults = .standard) {
        defaults.set(isEligible(button) ? button : off, forKey: buttonKey)
    }

    /// Human ordinal: hardware button 2 reads "Button 3" like mouse vendors
    /// label it.
    static func label(for button: Int) -> String {
        L10n.format("Button %d", button + 1)
    }
}

/// Thread-safe event router run on the mouse-button tap's dedicated thread so
/// main-thread work never delays auxiliary clicks in other applications.
final class MouseButtonTapRouter: Sendable {
    enum EventDecision: Equatable, Sendable {
        case passThrough
        case consume
        case reenableTap
    }

    private struct State: Sendable {
        var hold = MousePTTHold()
        var invalidated = false
    }

    private let button: Int64
    private let onPress: @MainActor @Sendable () -> Void
    private let onRelease: @MainActor @Sendable () -> Void
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(
        button: Int64,
        onPress: @escaping @MainActor @Sendable () -> Void,
        onRelease: @escaping @MainActor @Sendable () -> Void
    ) {
        self.button = button
        self.onPress = onPress
        self.onRelease = onRelease
    }

    func invalidate() {
        let shouldRelease = state.withLock { current -> Bool in
            current.invalidated = true
            return current.hold.tapLost()
        }
        if shouldRelease {
            dispatchToMain(onRelease, allowAfterInvalidation: true)
        }
    }

    func handleEvent(type: CGEventType, button: Int64) -> EventDecision {
        // macOS disables a tap it considers slow; re-arm and release any stuck hold.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let (shouldReenable, shouldRelease): (Bool, Bool) = state.withLock { current in
                guard !current.invalidated else { return (false, false) }
                return (true, current.hold.tapLost())
            }
            if shouldRelease { dispatchToMain(onRelease, allowAfterInvalidation: true) }
            return shouldReenable ? .reenableTap : .passThrough
        }

        guard button == self.button else { return .passThrough }
        guard type == .otherMouseDown || type == .otherMouseUp else { return .passThrough }

        let result: (callback: @MainActor @Sendable () -> Void, isRelease: Bool)? = state.withLock { current in
            guard !current.invalidated else { return nil }
            if type == .otherMouseDown {
                current.hold.press()
                return (onPress, false)
            }
            current.hold.release()
            return (onRelease, true)
        }
        guard let result else { return .passThrough }
        dispatchToMain(result.callback, allowAfterInvalidation: result.isRelease)
        return .consume
    }

    private func dispatchToMain(
        _ callback: @escaping @MainActor @Sendable () -> Void,
        allowAfterInvalidation: Bool
    ) {
        // Holds the state, not the router, so a queued release outlives a router dropped right after invalidate().
        let state = self.state
        DispatchQueue.main.async {
            if !allowAfterInvalidation, state.withLock(\.invalidated) { return }
            MainActor.assumeIsolated { callback() }
        }
    }
}

/// Core Foundation handles handed once to the dedicated tap thread and stopped via
/// thread-safe `CGEvent.tapEnable` and `CFRunLoopStop`; released after `CFRunLoopRun` exits.
/// Unchecked because every mutable field is read and written only under `lock`.
final class MouseTapHandles: @unchecked Sendable {
    let router: MouseButtonTapRouter
    private let lock = NSLock()
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var runLoop: CFRunLoop?
    private var started = false
    private var stopped = false

    init(router: MouseButtonTapRouter) {
        self.router = router
    }

    /// C event-tap callback kept outside `@MainActor` so Swift 6 does not assert
    /// main-queue isolation when SkyLight invokes it on the background tap thread.
    static let eventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else { return Unmanaged.passUnretained(event) }
        let handles = Unmanaged<MouseTapHandles>.fromOpaque(userInfo).takeUnretainedValue()
        let button = event.getIntegerValueField(.mouseEventButtonNumber)
        switch handles.router.handleEvent(type: type, button: button) {
        case .consume:
            return nil
        case .reenableTap:
            handles.reenableTap()
            return Unmanaged.passUnretained(event)
        case .passThrough:
            return Unmanaged.passUnretained(event)
        }
    }

    func installAndStart() -> Bool {
        lock.lock()
        guard !started, !stopped else {
            lock.unlock()
            return false
        }
        started = true
        lock.unlock()

        let mask = (1 << CGEventType.otherMouseDown.rawValue)
            | (1 << CGEventType.otherMouseUp.rawValue)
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
        thread.name = "com.johnny4young.secreteo.mouse-ptt"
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

/// A session event tap that turns one spare mouse button into a
/// push-to-talk trigger anywhere on the system. The tap CONSUMES the
/// configured button's press/release (the target app never sees the click)
/// and passes every other button through untouched. Requires the same
/// Accessibility trust the paste path already asks for; `init` fails
/// without it and the caller stays keyboard-only.
@MainActor
final class MouseButtonPTT {
    private let router: MouseButtonTapRouter
    private let handles: MouseTapHandles

    init?(
        button: Int,
        onPress: @escaping @MainActor @Sendable () -> Void,
        onRelease: @escaping @MainActor @Sendable () -> Void
    ) {
        guard MouseButtonSetting.isEligible(button) else { return nil }
        let router = MouseButtonTapRouter(button: Int64(button), onPress: onPress, onRelease: onRelease)
        let handles = MouseTapHandles(router: router)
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
