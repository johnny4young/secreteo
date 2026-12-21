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

extension EventTapThread {
    /// Consumes only the configured button's press and release.
    static func mousePTT(router: MouseButtonTapRouter) -> EventTapThread {
        EventTapThread(
            threadName: "com.johnny4young.secreteo.mouse-ptt",
            events: [.otherMouseDown, .otherMouseUp]
        ) { _, type, event in
            switch router.handleEvent(type: type, button: event.getIntegerValueField(.mouseEventButtonNumber)) {
            case .consume: Response(passThrough: false, reenableTap: false)
            case .reenableTap: Response(passThrough: true, reenableTap: true)
            case .passThrough: Response(passThrough: true, reenableTap: false)
            }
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
    private let handles: EventTapThread

    init?(
        button: Int,
        onPress: @escaping @MainActor @Sendable () -> Void,
        onRelease: @escaping @MainActor @Sendable () -> Void
    ) {
        guard MouseButtonSetting.isEligible(button) else { return nil }
        let router = MouseButtonTapRouter(button: Int64(button), onPress: onPress, onRelease: onRelease)
        let handles = EventTapThread.mousePTT(router: router)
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
