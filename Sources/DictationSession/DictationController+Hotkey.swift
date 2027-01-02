import DictationKit
import Foundation

/// The one-shot shortcut: whether it started the active session, and the mode the capsule marks as forced.
struct OneShotTriggerState {
    var mode: DictationTextMode?
    var ownsSession = false
}

extension DictationController {
    /// No trigger outlives the session it started.
    func resetTriggerSessionState() {
        mouseOwnsSession = false
        oneShot = OneShotTriggerState()
        modifierTrigger.resetSessionState()
        pressedAtUptime = nil
        pressedSessionID = nil
    }

    /// The one-shot shortcut is going away. A held key loses its release, so its session ends;
    /// a hands-free one passes to the primary shortcut.
    func retireOneShotTrigger() {
        guard oneShot.ownsSession else { return }
        let isHeld = pressedSessionID != nil && pressedSessionID == activeSessionID
        oneShot.ownsSession = false
        pressedAtUptime = nil
        pressedSessionID = nil
        if isHeld, phase == .preparing || microphoneIsOpen { retireTriggerOwnedSession() }
    }

    /// Re-register the configured hotkey after either Settings value changes.
    func syncHotkey(services: AppServices) {
        if !services.defaults.bool(forKey: Self.defaultsKey), isActive, phase != .delivering {
            cancel()
        }
        shortcut.sync(
            defaults: services.defaults,
            mayArm: services.dictationTriggersMayArm,
            registrar: services.dictationShortcutRegistrar,
            onPress: { [weak self, weak services] in
                guard let self, let services else { return }
                self.handleHotkeyPress(
                    using: services.makeDictationSessionDependencies(),
                    atUptime: ProcessInfo.processInfo.systemUptime)
            },
            onRelease: { [weak self] in
                guard let self else { return }
                self.handleHotkeyRelease(atUptime: ProcessInfo.processInfo.systemUptime)
            })
    }

    /// The mouse button to arm, or nil when push-to-talk must stay disarmed.
    static func armableMouseButton(services: AppServices) -> Int? {
        guard services.dictationTriggersMayArm, services.defaults.bool(forKey: defaultsKey) else { return nil }
        let button = MouseButtonSetting.load(from: services.defaults)
        return MouseButtonSetting.isEligible(button) ? button : nil
    }

    /// Test convenience taking wall-clock dates; production callers use `atUptime:`.
    func handleHotkeyPress(using dependencies: DictationSessionDependencies, at now: Date) {
        handleHotkeyPress(using: dependencies, atUptime: now.timeIntervalSinceReferenceDate)
    }

    /// Test convenience taking wall-clock dates; production callers use `atUptime:`.
    func handleHotkeyRelease(at now: Date) {
        handleHotkeyRelease(atUptime: now.timeIntervalSinceReferenceDate)
    }

    func handleHotkeyPress(using dependencies: DictationSessionDependencies, atUptime uptime: TimeInterval) {
        guard !(isActive && oneShot.ownsSession) else { return }
        let wasActive = isActive
        toggle(using: dependencies)
        // Only a press that actually began this session can later finish it
        // on release. A second press remains the recovery for a lost key-up.
        if !wasActive, isActive {
            pressedAtUptime = uptime
            pressedSessionID = activeSessionID
        } else {
            pressedAtUptime = nil
            pressedSessionID = nil
        }
    }

    func handleHotkeyRelease(atUptime uptime: TimeInterval) {
        guard !oneShot.ownsSession else { return }
        releaseOwnedHotkey(atUptime: uptime)
    }

    /// Test convenience taking wall-clock dates; production callers use `atUptime:`.
    func handleSecondaryHotkeyPress(
        using dependencies: DictationSessionDependencies, mode: DictationTextMode, at now: Date
    ) {
        handleSecondaryHotkeyPress(using: dependencies, mode: mode, atUptime: now.timeIntervalSinceReferenceDate)
    }

    /// Test convenience taking wall-clock dates; production callers use `atUptime:`.
    func handleSecondaryHotkeyRelease(at now: Date) {
        handleSecondaryHotkeyRelease(atUptime: now.timeIntervalSinceReferenceDate)
    }

    func handleSecondaryHotkeyPress(
        using dependencies: DictationSessionDependencies, mode: DictationTextMode, atUptime uptime: TimeInterval
    ) {
        if !isActive {
            var overridden = dependencies
            overridden.textModeOverride = mode
            toggle(using: overridden)
            if isActive {
                pressedAtUptime = uptime
                pressedSessionID = activeSessionID
                oneShot.ownsSession = true
            }
            return
        }
        // Only the trigger that began this session may finish it via tap-to-toggle.
        guard oneShot.ownsSession, activeSessionID != nil else { return }
        pressedAtUptime = nil
        pressedSessionID = nil
        toggle(using: dependencies)
    }

    func handleSecondaryHotkeyRelease(atUptime uptime: TimeInterval) {
        guard oneShot.ownsSession else { return }
        releaseOwnedHotkey(atUptime: uptime)
    }

    private func releaseOwnedHotkey(atUptime uptime: TimeInterval) {
        let ownsSession = activeSessionID != nil && pressedSessionID == activeSessionID
        let heldLongEnough = pressedAtUptime.map { uptime - $0 > Self.holdThreshold } ?? false
        pressedAtUptime = nil
        pressedSessionID = nil
        guard ownsSession, isActive else { return }
        guard heldLongEnough else {
            syncSpaceMuteForActiveSession()
            return
        }
        finishAndInsert(isHeld: true)
    }
}
