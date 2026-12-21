import Foundation

extension DictationController {
    /// Re-register the configured hotkey after either Settings value changes.
    func syncHotkey(services: AppServices) {
        if !UserDefaults.standard.bool(forKey: Self.defaultsKey), isActive, phase != .delivering {
            cancel()
        }
        shortcut.sync(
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

    /// Test convenience taking wall-clock dates; production callers use `atUptime:`.
    func handleHotkeyPress(using dependencies: DictationSessionDependencies, at now: Date) {
        handleHotkeyPress(using: dependencies, atUptime: now.timeIntervalSinceReferenceDate)
    }

    /// Test convenience taking wall-clock dates; production callers use `atUptime:`.
    func handleHotkeyRelease(at now: Date) {
        handleHotkeyRelease(atUptime: now.timeIntervalSinceReferenceDate)
    }

    func handleHotkeyPress(using dependencies: DictationSessionDependencies, atUptime uptime: TimeInterval) {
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
